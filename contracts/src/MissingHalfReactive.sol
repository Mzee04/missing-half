// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "@reactive/src/base/AbstractReactive.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {ChiSquare} from "./ChiSquare.sol";

/// @title Lasna-side sequential Sample-Ratio-Mismatch guard.
/// @notice Subscribes to `ExperimentOpened`, `Assignment` and `ExperimentFrozen` on the
///         origin chain. Counts each unique assignment once (by sequence number), tests
///         χ² only at geometric checkpoints N = minSamples · 2^j with alpha spending
///         α / 2^(j+1), and on a mismatch requests a destination callback that freezes
///         the experiment. The origin's `ExperimentFrozen` log confirms the freeze.
///
///         Lifecycle per experiment:
///           Monitoring ──mismatch──▶ FreezeRequested ──ExperimentFrozen──▶ FreezeConfirmed
///                                       │  ▲
///                                       └──┘ bounded retry: automatic after `retryCooldown`
///                                            further assignments (≤ MAX_FREEZE_ATTEMPTS),
///                                            or `retryFreeze()` by the owner.
/// @dev `react()` never reverts on malformed or irrelevant logs (a revert is still billed).
///      Experiments are keyed by keccak256(chainId, origin, experimentId), so re-pointing
///      `watch()` at a new origin can never collide with previously tracked IDs.
contract MissingHalfReactive is AbstractReactive {
    uint8 public constant MAX_ARMS = 8;
    uint8 public constant MAX_FREEZE_ATTEMPTS = 3;
    uint64 public constant CALLBACK_GAS_LIMIT_DEFAULT = 400_000;

    bytes32 public constant EXPERIMENT_OPENED_TOPIC =
        keccak256("ExperimentOpened(uint256,uint8,uint32,uint8,uint8,uint16[])");
    bytes32 public constant ASSIGNMENT_TOPIC = keccak256("Assignment(uint256,uint8,address,uint256)");
    bytes32 public constant EXPERIMENT_FROZEN_TOPIC = keccak256("ExperimentFrozen(uint256,uint256,uint64,uint8,uint8)");

    enum Status {
        None,
        Monitoring,
        FreezeRequested,
        FreezeConfirmed
    }

    enum IgnoreReason {
        MalformedOpened,
        InvalidOpened,
        DuplicateOpened,
        MalformedAssignment,
        DuplicateAssignment,
        UnknownExperiment
    }

    error NotOwner();
    error ZeroAddress();
    error AlreadyWatching();
    error NotWatching();
    error NotFreezeRequested();
    error NoDestination();

    event DestinationSet(address indexed destination);
    event Watching(uint256 indexed originChainId, address indexed origin);
    event Unwatched(address indexed origin);
    event ExperimentTracked(
        uint256 indexed experimentId,
        bytes32 indexed key,
        uint8 armCount,
        uint32 minSamples,
        uint8 sigLevel,
        uint8 fallbackArm
    );
    event LogIgnored(uint256 indexed experimentId, IgnoreReason reason);
    event CheckpointTested(
        uint256 indexed experimentId, uint8 checkpoint, uint64 total, uint256 chi2e6, uint256 thresholdE6, bool rejected
    );
    event CheckpointSkipped(uint256 indexed experimentId, uint8 checkpoint, uint64 total);
    event HorizonReached(uint256 indexed experimentId, uint64 total);
    event MissingHalfDetected(uint256 indexed experimentId, uint256 chi2e6, uint64 total, uint8 checkpoint);
    event FreezeRequested(
        uint256 indexed experimentId, uint8 attempt, uint256 destChainId, address indexed destination
    );
    event FreezeDeferred(uint256 indexed experimentId);
    event FreezeConfirmed(uint256 indexed experimentId, uint64 confirmedTotal, uint8 attempts);

    address public immutable owner;
    uint256 public immutable originChainId;
    uint256 public immutable destChainId;
    uint64 public callbackGasLimit;
    uint64 public retryCooldown;

    address public origin;
    address public destination;
    bool public watching;

    struct Tracked {
        Status status;
        uint8 armCount;
        uint8 sigLevel;
        uint8 fallbackArm;
        uint8 checkpointIndex;
        uint8 freezeAttempts;
        bool horizonReached;
        uint32 minSamples;
        uint64 total;
        uint64 nextCheckpoint;
        uint64 lastSequence;
        uint64 lastRequestTotal;
        uint64 detectedTotal;
        uint16[8] weightsBps;
        uint64[8] counts;
        uint256 experimentId;
        uint256 lastChi2e6;
        uint256 detectedChi2e6;
    }

    mapping(bytes32 => Tracked) internal _tracked;
    uint256 public trackedCount;
    uint256 public ignoredLogs;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(uint256 originChainId_, uint256 destChainId_, uint64 callbackGasLimit_, uint64 retryCooldown_) payable {
        owner = msg.sender;
        originChainId = originChainId_;
        destChainId = destChainId_;
        callbackGasLimit = callbackGasLimit_ == 0 ? CALLBACK_GAS_LIMIT_DEFAULT : callbackGasLimit_;
        retryCooldown = retryCooldown_ == 0 ? 10 : retryCooldown_;
    }

    // ── admin ────────────────────────────────────────────────────────────────

    /// @notice Bind (or re-bind, e.g. after re-pointing `watch`) the destination guard.
    function setDestination(address destination_) external onlyOwner {
        if (destination_ == address(0)) revert ZeroAddress();
        destination = destination_;
        emit DestinationSet(destination_);
    }

    /// @notice Subscribe to the origin's three experiment events. Call after funding.
    function watch(address origin_) external onlyOwner {
        if (origin_ == address(0)) revert ZeroAddress();
        if (watching) revert AlreadyWatching();
        origin = origin_;
        watching = true;
        _subscription(true, origin_, EXPERIMENT_OPENED_TOPIC);
        _subscription(true, origin_, ASSIGNMENT_TOPIC);
        _subscription(true, origin_, EXPERIMENT_FROZEN_TOPIC);
        emit Watching(originChainId, origin_);
    }

    function unwatch() external onlyOwner {
        if (!watching) revert NotWatching();
        address o = origin;
        _subscription(false, o, EXPERIMENT_OPENED_TOPIC);
        _subscription(false, o, ASSIGNMENT_TOPIC);
        _subscription(false, o, EXPERIMENT_FROZEN_TOPIC);
        watching = false;
        origin = address(0);
        emit Unwatched(o);
    }

    function setCallbackGasLimit(uint64 gasLimit_) external onlyOwner {
        callbackGasLimit = gasLimit_;
    }

    function setRetryCooldown(uint64 cooldown_) external onlyOwner {
        retryCooldown = cooldown_ == 0 ? 1 : cooldown_;
    }

    /// @notice Owner-driven reconciliation for an experiment stuck in FreezeRequested.
    function retryFreeze(uint256 experimentId) external onlyOwner {
        Tracked storage t = _tracked[experimentKey(originChainId, origin, experimentId)];
        if (t.status != Status.FreezeRequested) revert NotFreezeRequested();
        if (destination == address(0)) revert NoDestination();
        _requestFreeze(t);
    }

    /// @notice Cover outstanding Lasna system-contract debt so `react()` keeps running.
    function coverDebt() external {
        _coverDebt();
    }

    // ── views ────────────────────────────────────────────────────────────────

    function experimentKey(uint256 chainId, address origin_, uint256 experimentId) public pure returns (bytes32) {
        return keccak256(abi.encode(chainId, origin_, experimentId));
    }

    /// @notice Tracked state for `experimentId` on the currently watched origin.
    function getTracked(uint256 experimentId)
        external
        view
        returns (
            uint8 status,
            uint8 armCount,
            uint8 sigLevel,
            uint8 fallbackArm,
            uint32 minSamples,
            uint64 total,
            uint64 nextCheckpoint,
            uint8 checkpointIndex,
            uint8 freezeAttempts,
            uint256 lastChi2e6,
            uint16[] memory weightsBps,
            uint64[] memory counts
        )
    {
        return getTrackedByKey(experimentKey(originChainId, origin, experimentId));
    }

    function getTrackedByKey(bytes32 key)
        public
        view
        returns (
            uint8 status,
            uint8 armCount,
            uint8 sigLevel,
            uint8 fallbackArm,
            uint32 minSamples,
            uint64 total,
            uint64 nextCheckpoint,
            uint8 checkpointIndex,
            uint8 freezeAttempts,
            uint256 lastChi2e6,
            uint16[] memory weightsBps,
            uint64[] memory counts
        )
    {
        Tracked storage t = _tracked[key];
        status = uint8(t.status);
        armCount = t.armCount;
        sigLevel = t.sigLevel;
        fallbackArm = t.fallbackArm;
        minSamples = t.minSamples;
        total = t.total;
        nextCheckpoint = t.nextCheckpoint;
        checkpointIndex = t.checkpointIndex;
        freezeAttempts = t.freezeAttempts;
        lastChi2e6 = t.lastChi2e6;
        weightsBps = new uint16[](t.armCount);
        counts = new uint64[](t.armCount);
        for (uint8 i; i < t.armCount; ++i) {
            weightsBps[i] = t.weightsBps[i];
            counts[i] = t.counts[i];
        }
    }

    function statusOf(uint256 experimentId) external view returns (Status) {
        return _tracked[experimentKey(originChainId, origin, experimentId)].status;
    }

    // ── react ────────────────────────────────────────────────────────────────

    /// @inheritdoc IReactive
    function react(IReactive.LogRecord calldata log_) external onlySystem {
        if (log_.chainId != originChainId) return;
        address o = origin;
        if (o == address(0) || log_.contractAddress != o) return;

        bytes32 key = experimentKey(originChainId, o, log_.topic1);
        if (log_.topic0 == uint256(EXPERIMENT_OPENED_TOPIC)) {
            _onOpened(key, log_);
        } else if (log_.topic0 == uint256(ASSIGNMENT_TOPIC)) {
            _onAssignment(key, log_);
        } else if (log_.topic0 == uint256(EXPERIMENT_FROZEN_TOPIC)) {
            _onFrozen(key, log_.topic1);
        }
    }

    function _ignore(uint256 experimentId, IgnoreReason reason) internal {
        unchecked {
            ++ignoredLogs;
        }
        emit LogIgnored(experimentId, reason);
    }

    function _word(bytes calldata d, uint256 i) internal pure returns (uint256) {
        return uint256(bytes32(d[i * 32:i * 32 + 32]));
    }

    /// @dev Manually validates the ABI layout instead of `abi.decode`, so short, oversized
    ///      or dirty-bit data is ignored rather than reverting.
    function _onOpened(bytes32 key, IReactive.LogRecord calldata log_) internal {
        uint256 experimentId = log_.topic1;
        Tracked storage t = _tracked[key];
        if (t.status != Status.None) return _ignore(experimentId, IgnoreReason.DuplicateOpened);

        bytes calldata d = log_.data;
        // 5 head words + array length word
        if (d.length < 192) return _ignore(experimentId, IgnoreReason.MalformedOpened);
        uint256 armCount = _word(d, 0);
        uint256 minSamples = _word(d, 1);
        uint256 sigLevel = _word(d, 2);
        uint256 fallbackArm = _word(d, 3);
        uint256 offset = _word(d, 4);
        if (offset != 160) return _ignore(experimentId, IgnoreReason.MalformedOpened);
        uint256 len = _word(d, 5);
        if (len < 2 || len > MAX_ARMS || d.length != 192 + 32 * len) {
            return _ignore(experimentId, IgnoreReason.MalformedOpened);
        }
        if (armCount != len || minSamples == 0 || minSamples > type(uint32).max || sigLevel > 2 || fallbackArm >= len) {
            return _ignore(experimentId, IgnoreReason.InvalidOpened);
        }

        uint16[8] memory w;
        uint256 sum;
        for (uint256 i; i < len; ++i) {
            uint256 wi = _word(d, 6 + i);
            if (wi == 0 || wi > ChiSquare.BPS_DENOM) return _ignore(experimentId, IgnoreReason.InvalidOpened);
            w[i] = uint16(wi);
            sum += wi;
        }
        if (sum != ChiSquare.BPS_DENOM) return _ignore(experimentId, IgnoreReason.InvalidOpened);

        t.status = Status.Monitoring;
        t.experimentId = experimentId;
        t.armCount = uint8(len);
        t.minSamples = uint32(minSamples);
        t.sigLevel = uint8(sigLevel);
        t.fallbackArm = uint8(fallbackArm);
        t.nextCheckpoint = uint64(minSamples);
        t.weightsBps = w;
        unchecked {
            ++trackedCount;
        }
        emit ExperimentTracked(experimentId, key, uint8(len), uint32(minSamples), uint8(sigLevel), uint8(fallbackArm));
    }

    function _onAssignment(bytes32 key, IReactive.LogRecord calldata log_) internal {
        uint256 experimentId = log_.topic1;
        Tracked storage t = _tracked[key];
        if (t.status == Status.None) return _ignore(experimentId, IgnoreReason.UnknownExperiment);
        if (log_.topic2 >= t.armCount || log_.data.length < 32) {
            return _ignore(experimentId, IgnoreReason.MalformedAssignment);
        }
        uint256 seq = _word(log_.data, 0);
        if (seq > type(uint64).max) return _ignore(experimentId, IgnoreReason.MalformedAssignment);
        if (seq <= t.lastSequence) return _ignore(experimentId, IgnoreReason.DuplicateAssignment);
        t.lastSequence = uint64(seq);
        if (t.status == Status.FreezeConfirmed) return;

        uint256 arm = log_.topic2;
        unchecked {
            t.counts[arm] += 1;
            t.total += 1;
        }

        if (t.status == Status.FreezeRequested) {
            // Traffic still flowing means the freeze has not landed: bounded auto-retry.
            if (t.freezeAttempts < MAX_FREEZE_ATTEMPTS && t.total - t.lastRequestTotal >= retryCooldown) {
                _requestFreeze(t);
            }
            return;
        }

        if (!t.horizonReached && t.total == t.nextCheckpoint) _checkpoint(t);
    }

    function _checkpoint(Tracked storage t) internal {
        uint8 j = t.checkpointIndex;
        uint8 k = t.armCount;
        uint16[] memory weights = new uint16[](k);
        uint64[] memory counts = new uint64[](k);
        for (uint8 i; i < k; ++i) {
            weights[i] = t.weightsBps[i];
            counts[i] = t.counts[i];
        }

        if (!ChiSquare.expectedCountsOk(t.total, weights)) {
            // α_j is still considered spent — conservative.
            emit CheckpointSkipped(t.experimentId, j, t.total);
        } else {
            uint256 chi2e6 = ChiSquare.statisticE6(counts, weights);
            uint256 thr = ChiSquare.spendingThresholdE6(k - 1, t.sigLevel, j);
            bool rejected = ChiSquare.rejectsAtCheckpoint(chi2e6, k, t.sigLevel, j);
            t.lastChi2e6 = chi2e6;
            emit CheckpointTested(t.experimentId, j, t.total, chi2e6, thr, rejected);
            if (rejected) {
                t.status = Status.FreezeRequested;
                t.detectedChi2e6 = chi2e6;
                t.detectedTotal = t.total;
                emit MissingHalfDetected(t.experimentId, chi2e6, t.total, j);
                _requestFreeze(t);
                return;
            }
        }

        if (j + 1 >= ChiSquare.MAX_CHECKPOINTS) {
            t.horizonReached = true;
            emit HorizonReached(t.experimentId, t.total);
        } else {
            t.checkpointIndex = j + 1;
            t.nextCheckpoint = t.nextCheckpoint * 2;
        }
    }

    function _requestFreeze(Tracked storage t) internal {
        t.lastRequestTotal = t.total;
        address dest = destination;
        if (dest == address(0)) {
            emit FreezeDeferred(t.experimentId);
            return;
        }
        unchecked {
            t.freezeAttempts += 1;
        }
        // First argument is a placeholder the network overwrites with this contract's address.
        bytes memory payload = abi.encodeWithSignature(
            "freezeExperiment(address,uint256,uint256,uint64,uint8,uint8)",
            address(0),
            t.experimentId,
            t.detectedChi2e6,
            t.detectedTotal,
            t.fallbackArm,
            t.sigLevel
        );
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: destChainId, recipient: dest, gasLimit: callbackGasLimit, payload: payload
            })
        );
        emit FreezeRequested(t.experimentId, t.freezeAttempts, destChainId, dest);
    }

    function _onFrozen(bytes32 key, uint256 experimentId) internal {
        Tracked storage t = _tracked[key];
        if (t.status == Status.None) return _ignore(experimentId, IgnoreReason.UnknownExperiment);
        if (t.status == Status.FreezeConfirmed) return;
        t.status = Status.FreezeConfirmed;
        emit FreezeConfirmed(experimentId, t.total, t.freezeAttempts);
    }

    function _subscription(bool on, address origin_, bytes32 topic0) internal {
        if (on) {
            SYSTEM.subscribe(originChainId, origin_, uint256(topic0), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        } else {
            SYSTEM.unsubscribe(
                originChainId, origin_, uint256(topic0), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
            );
        }
    }
}

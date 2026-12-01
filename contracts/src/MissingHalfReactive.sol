// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "@reactive/src/base/AbstractReactive.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {ChiSquare} from "./ChiSquare.sol";

/// @title Lasna-side Sample-Ratio-Mismatch / A/B experiment guard.
/// @notice Subscribes to `ExperimentOpened` and `Assignment` logs on an origin
///         chain, maintains running cohort counts, computes a fixed-point Pearson
///         χ² statistic inside `react()`, and autonomously requests a destination
///         callback the instant a "missing half" (or any SRM past the configured
///         p-value) is detected — no bots, no cron, no keepers.
/// @dev `react()` is written never to revert: a revert is still billed by the
///      network and can stall the subscription. Constructor does NOT call
///      `SYSTEM.subscribe` (Foundry broadcast simulation has no system contract);
///      the owner calls `watch()` after funding.
contract MissingHalfReactive is AbstractReactive {
    uint8 public constant MAX_ARMS = 8;
    uint64 public constant CALLBACK_GAS_LIMIT_DEFAULT = 400_000;

    bytes32 public constant EXPERIMENT_OPENED_TOPIC =
        keccak256("ExperimentOpened(uint256,uint8,uint32,uint8,uint8,uint16[])");
    bytes32 public constant ASSIGNMENT_TOPIC = keccak256("Assignment(uint256,uint8,address)");

    error NotOwner();
    error ZeroAddress();
    error AlreadyWatching();
    error NotWatching();
    error DestinationAlreadySet();

    event DestinationSet(address indexed destination);
    event Watching(uint256 indexed originChainId, address indexed origin);
    event ExperimentTracked(
        uint256 indexed experimentId, uint8 armCount, uint32 minSamples, uint8 sigLevel, uint8 fallbackArm
    );
    event StatisticUpdated(uint256 indexed experimentId, uint256 chi2e6, uint64 total, bool rejected);
    event MissingHalfDetected(uint256 indexed experimentId, uint256 chi2e6, uint64 total, uint8 sigLevel);
    event FreezeRequested(uint256 indexed experimentId, uint256 destChainId, address indexed destination);

    address public immutable owner;
    uint256 public immutable originChainId;
    uint256 public immutable destChainId;
    uint64 public callbackGasLimit;

    address public origin;
    address public destination;
    bool public watching;

    struct Tracked {
        bool exists;
        bool frozen;
        uint8 armCount;
        uint8 sigLevel;
        uint8 fallbackArm;
        uint32 minSamples;
        uint16[8] weightsBps;
        uint64[8] counts;
        uint64 total;
        uint256 lastChi2e6;
    }

    mapping(uint256 => Tracked) internal _tracked;
    uint256 public trackedCount;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(uint256 originChainId_, uint256 destChainId_, uint64 callbackGasLimit_) payable {
        owner = msg.sender;
        originChainId = originChainId_;
        destChainId = destChainId_;
        callbackGasLimit = callbackGasLimit_ == 0 ? CALLBACK_GAS_LIMIT_DEFAULT : callbackGasLimit_;
    }

    /// @notice Bind the destination-chain `ExperimentGuardCallback`. One-shot.
    function setDestination(address destination_) external onlyOwner {
        if (destination_ == address(0)) revert ZeroAddress();
        if (destination != address(0)) revert DestinationAlreadySet();
        destination = destination_;
        emit DestinationSet(destination_);
    }

    /// @notice Subscribe to origin-chain experiment logs. Call after the contract
    ///         is funded; do not put this in the constructor (Lasna broadcast
    ///         simulation would fail without the live SYSTEM contract).
    function watch(address origin_) external onlyOwner {
        if (origin_ == address(0)) revert ZeroAddress();
        if (watching) revert AlreadyWatching();
        origin = origin_;
        watching = true;

        SYSTEM.subscribe(
            originChainId, origin_, uint256(EXPERIMENT_OPENED_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            originChainId, origin_, uint256(ASSIGNMENT_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        emit Watching(originChainId, origin_);
    }

    function unwatch() external onlyOwner {
        if (!watching) revert NotWatching();
        SYSTEM.unsubscribe(
            originChainId, origin, uint256(EXPERIMENT_OPENED_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        SYSTEM.unsubscribe(
            originChainId, origin, uint256(ASSIGNMENT_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        watching = false;
    }

    function setCallbackGasLimit(uint64 gasLimit_) external onlyOwner {
        callbackGasLimit = gasLimit_;
    }

    /// @notice Cover outstanding Lasna system-contract debt so `react()` keeps running.
    function coverDebt() external {
        _coverDebt();
    }

    /// @inheritdoc IReactive
    /// @dev Intentionally does not revert on malformed or irrelevant logs.
    function react(IReactive.LogRecord calldata log_) external onlySystem {
        if (log_.chainId != originChainId) return;
        if (origin != address(0) && log_.contractAddress != origin) return;

        if (log_.topic0 == uint256(EXPERIMENT_OPENED_TOPIC)) {
            _onOpened(log_);
            return;
        }
        if (log_.topic0 == uint256(ASSIGNMENT_TOPIC)) {
            _onAssignment(log_);
        }
    }

    function getTracked(uint256 experimentId)
        external
        view
        returns (
            bool exists,
            bool frozen,
            uint8 armCount,
            uint8 sigLevel,
            uint8 fallbackArm,
            uint32 minSamples,
            uint256 lastChi2e6,
            uint64 total,
            uint16[] memory weightsBps,
            uint64[] memory counts
        )
    {
        Tracked storage t = _tracked[experimentId];
        exists = t.exists;
        frozen = t.frozen;
        armCount = t.armCount;
        sigLevel = t.sigLevel;
        fallbackArm = t.fallbackArm;
        minSamples = t.minSamples;
        lastChi2e6 = t.lastChi2e6;
        total = t.total;
        weightsBps = new uint16[](t.armCount);
        counts = new uint64[](t.armCount);
        for (uint8 i; i < t.armCount; ++i) {
            weightsBps[i] = t.weightsBps[i];
            counts[i] = t.counts[i];
        }
    }

    function _onOpened(IReactive.LogRecord calldata log_) internal {
        uint256 experimentId = log_.topic1;
        if (_tracked[experimentId].exists) return;

        // ExperimentOpened(uint256 indexed experimentId, uint8 armCount, uint32 minSamples,
        //                  uint8 sigLevel, uint8 fallbackArm, uint16[] weightsBps)
        // data encodes the five non-indexed fields (array is a dynamic tail).
        (uint8 armCount, uint32 minSamples, uint8 sigLevel, uint8 fallbackArm, uint16[] memory weightsBps) =
            abi.decode(log_.data, (uint8, uint32, uint8, uint8, uint16[]));

        if (armCount < 2 || armCount > MAX_ARMS || weightsBps.length != armCount || sigLevel > 2) return;

        uint256 sum;
        for (uint256 i; i < armCount; ++i) {
            sum += weightsBps[i];
        }
        if (sum != ChiSquare.BPS_DENOM) return;

        Tracked storage t = _tracked[experimentId];
        t.exists = true;
        t.armCount = armCount;
        t.minSamples = minSamples;
        t.sigLevel = sigLevel;
        t.fallbackArm = fallbackArm;
        for (uint8 i; i < armCount; ++i) {
            t.weightsBps[i] = weightsBps[i];
        }
        ++trackedCount;
        emit ExperimentTracked(experimentId, armCount, minSamples, sigLevel, fallbackArm);
    }

    function _onAssignment(IReactive.LogRecord calldata log_) internal {
        uint256 experimentId = log_.topic1;
        uint8 arm = uint8(uint256(log_.topic2));
        Tracked storage t = _tracked[experimentId];
        if (!t.exists || t.frozen) return;
        if (arm >= t.armCount) return;

        unchecked {
            t.counts[arm] += 1;
            t.total += 1;
        }

        if (t.total < t.minSamples) {
            emit StatisticUpdated(experimentId, 0, t.total, false);
            return;
        }

        uint16[] memory weights = new uint16[](t.armCount);
        uint64[] memory counts = new uint64[](t.armCount);
        for (uint8 i; i < t.armCount; ++i) {
            weights[i] = t.weightsBps[i];
            counts[i] = t.counts[i];
        }

        if (!ChiSquare.expectedCountsOk(t.total, weights)) {
            emit StatisticUpdated(experimentId, 0, t.total, false);
            return;
        }

        uint256 chi2e6 = ChiSquare.statisticE6(counts, weights);
        t.lastChi2e6 = chi2e6;
        bool rejected = ChiSquare.rejects(chi2e6, t.armCount, t.sigLevel);
        emit StatisticUpdated(experimentId, chi2e6, t.total, rejected);

        if (!rejected) return;
        if (destination == address(0)) return;

        t.frozen = true;
        emit MissingHalfDetected(experimentId, chi2e6, t.total, t.sigLevel);
        _requestFreeze(experimentId, chi2e6, t.total, t.fallbackArm, t.sigLevel);
    }

    function _requestFreeze(uint256 experimentId, uint256 chi2e6, uint64 total, uint8 fallbackArm, uint8 sigLevel)
        internal
    {
        // First payload argument is an address placeholder overwritten by the
        // network with this reactive contract's address for callback auth.
        bytes memory payload = abi.encodeWithSignature(
            "freezeExperiment(address,uint256,uint256,uint64,uint8,uint8)",
            address(0),
            experimentId,
            chi2e6,
            total,
            fallbackArm,
            sigLevel
        );
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: destChainId, recipient: destination, gasLimit: callbackGasLimit, payload: payload
            })
        );
        emit FreezeRequested(experimentId, destChainId, destination);
    }
}

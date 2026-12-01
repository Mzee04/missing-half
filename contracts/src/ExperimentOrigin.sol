// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title Origin-chain experiment registry and assignment emitter.
/// @notice Protocols register an A/B (or k-arm) split and emit `Assignment` events
///         as subjects are bucketed. A Reactive contract on Lasna watches these
///         logs, runs an on-chain χ² / SRM test, and callbacks the destination
///         guard to freeze a broken experiment.
/// @dev Origin and destination may be the same chain (e.g. Base Sepolia) — this
///      is valid on Reactive Omni and makes a clean freeze demo.
contract ExperimentOrigin {
    uint8 public constant MAX_ARMS = 8;
    uint16 public constant BPS_DENOM = 10_000;

    error NotOwner();
    error NotGuard();
    error InvalidArms();
    error WeightSumNotDenom();
    error UnknownExperiment();
    error ExperimentIsFrozen();
    error ArmOutOfRange();
    error GuardAlreadySet();
    error ZeroAddress();

    event GuardSet(address indexed guard);
    event ExperimentOpened(
        uint256 indexed experimentId,
        uint8 armCount,
        uint32 minSamples,
        uint8 sigLevel,
        uint8 fallbackArm,
        uint16[] weightsBps
    );
    event Assignment(uint256 indexed experimentId, uint8 indexed arm, address indexed subject);
    event ExperimentFrozen(
        uint256 indexed experimentId, uint256 chi2e6, uint64 total, uint8 fallbackArm, uint8 sigLevel
    );

    address public immutable owner;
    address public guard;

    struct Experiment {
        bool exists;
        bool frozen;
        uint8 armCount;
        uint8 sigLevel; // 0 = p<0.05, 1 = p<0.01, 2 = p<0.001
        uint8 fallbackArm;
        uint32 minSamples;
        uint16[8] weightsBps;
        uint64[8] counts;
        uint64 total;
        uint256 frozenChi2e6;
    }

    uint256 public nextExperimentId = 1;
    mapping(uint256 => Experiment) internal _experiments;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyGuard() {
        if (msg.sender != guard) revert NotGuard();
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    /// @notice Bind the destination-chain guard that is allowed to freeze experiments.
    ///         Called once after `ExperimentGuardCallback` is deployed (it needs the
    ///         reactive address baked in, so the guard cannot exist first).
    function setGuard(address guard_) external onlyOwner {
        if (guard_ == address(0)) revert ZeroAddress();
        if (guard != address(0)) revert GuardAlreadySet();
        guard = guard_;
        emit GuardSet(guard_);
    }

    /// @notice Register a new k-arm experiment. Weights are basis points and must sum to 10_000.
    /// @param weightsBps Planned traffic / fee / routing weights.
    /// @param minSamples Minimum total assignments before an SRM verdict may fire.
    /// @param sigLevel 0 => p<0.05, 1 => p<0.01, 2 => p<0.001.
    /// @param fallbackArm Safe default arm used once the experiment is frozen.
    function openExperiment(uint16[] calldata weightsBps, uint32 minSamples, uint8 sigLevel, uint8 fallbackArm)
        external
        onlyOwner
        returns (uint256 experimentId)
    {
        uint256 k = weightsBps.length;
        if (k < 2 || k > MAX_ARMS) revert InvalidArms();
        if (sigLevel > 2) revert InvalidArms();
        if (fallbackArm >= k) revert ArmOutOfRange();

        uint256 sum;
        for (uint256 i; i < k; ++i) {
            sum += weightsBps[i];
        }
        if (sum != BPS_DENOM) revert WeightSumNotDenom();

        experimentId = nextExperimentId++;
        Experiment storage e = _experiments[experimentId];
        e.exists = true;
        e.armCount = uint8(k);
        e.sigLevel = sigLevel;
        e.fallbackArm = fallbackArm;
        e.minSamples = minSamples;
        for (uint256 i; i < k; ++i) {
            e.weightsBps[i] = weightsBps[i];
        }

        emit ExperimentOpened(experimentId, uint8(k), minSamples, sigLevel, fallbackArm, weightsBps);
    }

    /// @notice Bucket a subject into an arm and emit the Assignment log the reactive
    ///         contract subscribes to. Reverts if the experiment has been frozen so
    ///         no further skewed traffic can be assigned on the origin.
    function assign(uint256 experimentId, uint8 arm, address subject) external {
        Experiment storage e = _experiments[experimentId];
        if (!e.exists) revert UnknownExperiment();
        if (e.frozen) revert ExperimentIsFrozen();
        if (arm >= e.armCount) revert ArmOutOfRange();
        if (subject == address(0)) revert ZeroAddress();

        unchecked {
            e.counts[arm] += 1;
            e.total += 1;
        }
        emit Assignment(experimentId, arm, subject);
    }

    /// @notice Deterministic, weight-preserving assignment (for demos / tests).
    ///         Uses keccak(experiment, subject) modulo 10_000 against the CDF of weights.
    function assignWeighted(uint256 experimentId, address subject) external returns (uint8 arm) {
        Experiment storage e = _experiments[experimentId];
        if (!e.exists) revert UnknownExperiment();
        if (e.frozen) revert ExperimentIsFrozen();
        if (subject == address(0)) revert ZeroAddress();

        uint256 roll = uint256(keccak256(abi.encodePacked(experimentId, subject))) % BPS_DENOM;
        uint256 acc = 0;
        uint8 k = e.armCount;
        arm = uint8(k - 1);
        for (uint8 i; i < k; ++i) {
            acc += e.weightsBps[i];
            if (roll < acc) {
                arm = i;
                break;
            }
        }
        unchecked {
            e.counts[arm] += 1;
            e.total += 1;
        }
        emit Assignment(experimentId, arm, subject);
    }

    /// @notice Called exclusively by `ExperimentGuardCallback` after the reactive
    ///         network posts a freeze callback. Idempotent.
    function applyFreeze(uint256 experimentId, uint256 chi2e6, uint64 total, uint8 fallbackArm, uint8 sigLevel)
        external
        onlyGuard
    {
        Experiment storage e = _experiments[experimentId];
        if (!e.exists) revert UnknownExperiment();
        if (e.frozen) return;
        e.frozen = true;
        e.frozenChi2e6 = chi2e6;
        e.fallbackArm = fallbackArm;
        // total / sigLevel are recorded in the event for explorers; local counts may lag
        // the reactive contract's view by a callback hop.
        emit ExperimentFrozen(experimentId, chi2e6, total, fallbackArm, sigLevel);
    }

    function getExperiment(uint256 experimentId)
        external
        view
        returns (
            bool exists,
            bool frozen,
            uint8 armCount,
            uint8 sigLevel,
            uint8 fallbackArm,
            uint32 minSamples,
            uint256 frozenChi2e6,
            uint64 total,
            uint16[] memory weightsBps,
            uint64[] memory counts
        )
    {
        Experiment storage e = _experiments[experimentId];
        exists = e.exists;
        frozen = e.frozen;
        armCount = e.armCount;
        sigLevel = e.sigLevel;
        fallbackArm = e.fallbackArm;
        minSamples = e.minSamples;
        frozenChi2e6 = e.frozenChi2e6;
        total = e.total;
        weightsBps = new uint16[](e.armCount);
        counts = new uint64[](e.armCount);
        for (uint8 i; i < e.armCount; ++i) {
            weightsBps[i] = e.weightsBps[i];
            counts[i] = e.counts[i];
        }
    }

    function isFrozen(uint256 experimentId) external view returns (bool) {
        return _experiments[experimentId].frozen;
    }

    function fallbackOf(uint256 experimentId) external view returns (uint8) {
        return _experiments[experimentId].fallbackArm;
    }
}

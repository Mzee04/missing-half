// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title Origin-chain experiment registry and assignment emitter.
/// @notice Protocols register a k-arm split; authorized reporters emit one
///         `Assignment` per unique subject. A Reactive contract on Lasna watches
///         these logs, runs a sequential χ² / SRM test, and callbacks the
///         destination guard to freeze a broken experiment.
/// @dev `counts` / `total` are kept on-chain only so dashboards and judges can read
///      the origin-side truth over RPC; the freeze decision is made by the reactive
///      contract from the event stream, not from these counters.
contract ExperimentOrigin {
    uint8 public constant MAX_ARMS = 8;
    uint16 public constant BPS_DENOM = 10_000;

    error NotOwner();
    error NotGuard();
    error NotReporter();
    error InvalidArms();
    error InvalidSigLevel();
    error InvalidMinSamples();
    error ZeroWeight();
    error WeightSumNotDenom();
    error UnknownExperiment();
    error ExperimentIsFrozen();
    error ArmOutOfRange();
    error GuardAlreadySet();
    error ZeroAddress();
    error DuplicateSubject(uint256 experimentId, address subject);
    error LengthMismatch();

    event GuardSet(address indexed guard);
    event ReporterSet(address indexed reporter, bool allowed);
    event ExperimentOpened(
        uint256 indexed experimentId,
        uint8 armCount,
        uint32 minSamples,
        uint8 sigLevel,
        uint8 fallbackArm,
        uint16[] weightsBps
    );
    /// @param sequence 1-based, strictly increasing per experiment — lets the reactive
    ///        contract drop duplicate deliveries of the same log.
    event Assignment(uint256 indexed experimentId, uint8 indexed arm, address indexed subject, uint256 sequence);
    event ExperimentFrozen(
        uint256 indexed experimentId, uint256 chi2e6, uint64 total, uint8 fallbackArm, uint8 sigLevel
    );

    address public immutable owner;
    address public guard;
    mapping(address => bool) public reporters;

    struct Experiment {
        bool exists;
        bool frozen;
        uint8 armCount;
        uint8 sigLevel; // 0 = p<0.05, 1 = p<0.01, 2 = p<0.001 (family-wise, sequential)
        uint8 fallbackArm;
        uint32 minSamples;
        uint64 total;
        uint64 frozenTotal;
        uint16[8] weightsBps;
        uint64[8] counts;
        uint256 frozenChi2e6;
    }

    uint256 public nextExperimentId = 1;
    mapping(uint256 => Experiment) internal _experiments;
    mapping(uint256 => mapping(address => bool)) public assigned;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyGuard() {
        if (msg.sender != guard) revert NotGuard();
        _;
    }

    modifier onlyReporter() {
        if (msg.sender != owner && !reporters[msg.sender]) revert NotReporter();
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    /// @notice Bind the destination guard allowed to freeze experiments. One-shot.
    function setGuard(address guard_) external onlyOwner {
        if (guard_ == address(0)) revert ZeroAddress();
        if (guard != address(0)) revert GuardAlreadySet();
        guard = guard_;
        emit GuardSet(guard_);
    }

    /// @notice Authorize or revoke an assignment reporter (e.g. the protocol's router).
    function setReporter(address reporter, bool allowed) external onlyOwner {
        if (reporter == address(0)) revert ZeroAddress();
        reporters[reporter] = allowed;
        emit ReporterSet(reporter, allowed);
    }

    /// @notice Register a new k-arm experiment. Every weight must be non-zero and sum to 10_000.
    function openExperiment(uint16[] calldata weightsBps, uint32 minSamples, uint8 sigLevel, uint8 fallbackArm_)
        external
        onlyOwner
        returns (uint256 experimentId)
    {
        uint256 k = weightsBps.length;
        if (k < 2 || k > MAX_ARMS) revert InvalidArms();
        if (sigLevel > 2) revert InvalidSigLevel();
        if (minSamples == 0) revert InvalidMinSamples();
        if (fallbackArm_ >= k) revert ArmOutOfRange();

        uint256 sum;
        for (uint256 i; i < k; ++i) {
            if (weightsBps[i] == 0) revert ZeroWeight();
            sum += weightsBps[i];
        }
        if (sum != BPS_DENOM) revert WeightSumNotDenom();

        experimentId = nextExperimentId++;
        Experiment storage e = _experiments[experimentId];
        e.exists = true;
        e.armCount = uint8(k);
        e.sigLevel = sigLevel;
        e.fallbackArm = fallbackArm_;
        e.minSamples = minSamples;
        for (uint256 i; i < k; ++i) {
            e.weightsBps[i] = weightsBps[i];
        }
        emit ExperimentOpened(experimentId, uint8(k), minSamples, sigLevel, fallbackArm_, weightsBps);
    }

    /// @notice Record one subject's arm. Reporter-only; each subject counts once per experiment.
    function assign(uint256 experimentId, uint8 arm, address subject) external onlyReporter {
        _assign(experimentId, arm, subject);
    }

    /// @notice Record many subjects in one transaction (one `Assignment` log each).
    function assignBatch(uint256 experimentId, uint8[] calldata arms, address[] calldata subjects)
        external
        onlyReporter
    {
        if (arms.length != subjects.length) revert LengthMismatch();
        for (uint256 i; i < arms.length; ++i) {
            _assign(experimentId, arms[i], subjects[i]);
        }
    }

    /// @notice Deterministic weight-preserving bucketing helper (reporter-only).
    function assignWeighted(uint256 experimentId, address subject) external onlyReporter returns (uint8 arm) {
        Experiment storage e = _experiments[experimentId];
        if (!e.exists) revert UnknownExperiment();
        uint256 roll = uint256(keccak256(abi.encodePacked(experimentId, subject))) % BPS_DENOM;
        uint256 acc = 0;
        uint8 k = e.armCount;
        arm = k - 1;
        for (uint8 i; i < k; ++i) {
            acc += e.weightsBps[i];
            if (roll < acc) {
                arm = i;
                break;
            }
        }
        _assign(experimentId, arm, subject);
    }

    function _assign(uint256 experimentId, uint8 arm, address subject) internal {
        Experiment storage e = _experiments[experimentId];
        if (!e.exists) revert UnknownExperiment();
        if (e.frozen) revert ExperimentIsFrozen();
        if (arm >= e.armCount) revert ArmOutOfRange();
        if (subject == address(0)) revert ZeroAddress();
        if (assigned[experimentId][subject]) revert DuplicateSubject(experimentId, subject);
        assigned[experimentId][subject] = true;

        uint64 seq;
        unchecked {
            e.counts[arm] += 1;
            seq = ++e.total;
        }
        emit Assignment(experimentId, arm, subject, seq);
    }

    /// @notice Called only by `ExperimentGuardCallback`. If already frozen, the original
    ///         `ExperimentFrozen` is re-emitted so a retried callback still produces a
    ///         confirmation log for the reactive contract (FreezeRequested → FreezeConfirmed).
    function applyFreeze(uint256 experimentId, uint256 chi2e6, uint64 total, uint8 fallbackArm_, uint8 sigLevel)
        external
        onlyGuard
    {
        Experiment storage e = _experiments[experimentId];
        if (!e.exists) revert UnknownExperiment();
        if (!e.frozen) {
            e.frozen = true;
            e.frozenChi2e6 = chi2e6;
            e.frozenTotal = total;
            e.fallbackArm = fallbackArm_;
        }
        emit ExperimentFrozen(experimentId, e.frozenChi2e6, e.frozenTotal, e.fallbackArm, sigLevel);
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

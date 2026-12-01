// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ExperimentGuardCallback} from "./ExperimentGuardCallback.sol";

/// @title Concrete consumer: a fee-tier A/B router (e.g. 30 bps control vs 10 bps treatment).
/// @notice Every quote asks the guard which arm may be served. While the experiment is
///         healthy the caller's assigned arm is honored; once Missing Half has frozen
///         the experiment the router serves the safe fallback tier automatically —
///         no revert, no admin action, no keeper.
contract FeeExperimentRouter {
    uint16 public constant MAX_FEE_BPS = 10_000;

    error NotOwner();
    error ZeroAddress();
    error InvalidTiers();
    error NotConfigured(uint256 experimentId);
    error ArmOutOfRange(uint8 arm);

    event FeeTiersConfigured(uint256 indexed experimentId, uint16[] feeBps);
    event Routed(
        uint256 indexed experimentId,
        address indexed caller,
        uint8 preferredArm,
        uint8 servedArm,
        uint16 feeBps,
        bool fallbackActive
    );

    address public immutable owner;
    ExperimentGuardCallback public immutable guard;
    mapping(uint256 => uint16[]) internal _tiers;

    constructor(address guard_) {
        if (guard_ == address(0)) revert ZeroAddress();
        owner = msg.sender;
        guard = ExperimentGuardCallback(payable(guard_));
    }

    /// @notice Set the fee (bps) served by each arm of an experiment.
    function configure(uint256 experimentId, uint16[] calldata feeBps) external {
        if (msg.sender != owner) revert NotOwner();
        if (feeBps.length < 2 || feeBps.length > 8) revert InvalidTiers();
        for (uint256 i; i < feeBps.length; ++i) {
            if (feeBps[i] > MAX_FEE_BPS) revert InvalidTiers();
        }
        _tiers[experimentId] = feeBps;
        emit FeeTiersConfigured(experimentId, feeBps);
    }

    function tiersOf(uint256 experimentId) external view returns (uint16[] memory) {
        return _tiers[experimentId];
    }

    /// @notice Fee the caller would be charged for `preferredArm` right now.
    function quoteFee(uint256 experimentId, uint8 preferredArm)
        public
        view
        returns (uint16 feeBps, uint8 servedArm, bool fallbackActive)
    {
        uint16[] storage tiers = _tiers[experimentId];
        if (tiers.length == 0) revert NotConfigured(experimentId);
        if (preferredArm >= tiers.length) revert ArmOutOfRange(preferredArm);
        (servedArm, fallbackActive) = guard.route(experimentId, preferredArm);
        if (servedArm >= tiers.length) revert ArmOutOfRange(servedArm);
        feeBps = tiers[servedArm];
    }

    /// @notice Route a request and emit an auditable `Routed` record.
    function executeRoute(uint256 experimentId, uint8 preferredArm) external returns (uint16 feeBps) {
        (uint16 fee, uint8 served, bool fb) = quoteFee(experimentId, preferredArm);
        emit Routed(experimentId, msg.sender, preferredArm, served, fee, fb);
        return fee;
    }
}

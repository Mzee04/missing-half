// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {ExperimentOrigin} from "./ExperimentOrigin.sol";

/// @title Destination-chain callback receiver that freezes a broken experiment.
/// @notice Inherits Reactive Omni `AbstractCallback`. The callback proxy (service
///         provider) AND the authorized reactive contract must both check out —
///         this is the current Omni auth pattern (not the legacy `rvmIdOnly`).
contract ExperimentGuardCallback is AbstractCallback {
    error ZeroAddress();

    event ExperimentFrozen(
        uint256 indexed experimentId, uint256 chi2e6, uint64 total, uint8 fallbackArm, uint8 sigLevel
    );
    event FallbackArmed(uint256 indexed experimentId, uint8 fallbackArm);

    ExperimentOrigin public immutable origin;

    struct FreezeRecord {
        bool frozen;
        uint8 fallbackArm;
        uint8 sigLevel;
        uint64 total;
        uint256 chi2e6;
        uint256 frozenAt;
    }

    mapping(uint256 => FreezeRecord) public freezes;

    /// @param callbackProxy_ Official destination-chain callback proxy
    ///        (Base Sepolia: 0x476F44b11F5C942c58f4c8E3d0300E5710743585).
    /// @param callbackSender_ Address of `MissingHalfReactive` on Lasna.
    /// @param origin_ Experiment origin on this destination chain (may be the same
    ///        deployment the assignments came from).
    constructor(IPayable callbackProxy_, address callbackSender_, address origin_)
        AbstractCallback(callbackProxy_, callbackSender_)
        payable
    {
        if (origin_ == address(0)) revert ZeroAddress();
        origin = ExperimentOrigin(origin_);
    }

    /// @notice Cover outstanding callback-proxy debt so future callbacks keep landing.
    function coverDebt() external {
        _coverDebt();
    }

    /// @notice Reactive callback entry point. The network overwrites the first
    ///         `address` argument with the calling reactive contract's address.
    function freezeExperiment(
        address reactive_,
        uint256 experimentId,
        uint256 chi2e6,
        uint64 total,
        uint8 fallbackArm,
        uint8 sigLevel
    ) external onlyServiceProvider onlyCallbackSender(reactive_) {
        FreezeRecord storage rec = freezes[experimentId];
        if (rec.frozen) return; // idempotent — one-shot freeze

        rec.frozen = true;
        rec.fallbackArm = fallbackArm;
        rec.sigLevel = sigLevel;
        rec.total = total;
        rec.chi2e6 = chi2e6;
        rec.frozenAt = block.timestamp;

        emit ExperimentFrozen(experimentId, chi2e6, total, fallbackArm, sigLevel);
        emit FallbackArmed(experimentId, fallbackArm);

        origin.applyFreeze(experimentId, chi2e6, total, fallbackArm, sigLevel);
    }

    /// @notice Safe routing helper: if the experiment is frozen, always return the
    ///         fallback arm; otherwise return the caller's preferred arm.
    function route(uint256 experimentId, uint8 preferredArm) external view returns (uint8 arm, bool frozen) {
        FreezeRecord storage rec = freezes[experimentId];
        if (rec.frozen) return (rec.fallbackArm, true);
        return (preferredArm, false);
    }

    function isFrozen(uint256 experimentId) external view returns (bool) {
        return freezes[experimentId].frozen;
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {ExperimentOrigin} from "./ExperimentOrigin.sol";

/// @title Destination-chain callback receiver that freezes a broken experiment.
/// @notice Inherits Reactive Omni `AbstractCallback`; every callback must come from
///         the callback proxy (`onlyServiceProvider`) AND carry the authorized reactive
///         contract as its injected first argument (`onlyCallbackSender`).
/// @dev `freezeExperiment` is idempotent. A retried callback for an already-frozen
///      experiment changes no state but asks the origin to re-emit `ExperimentFrozen`,
///      so the reactive contract can still move FreezeRequested → FreezeConfirmed.
contract ExperimentGuardCallback is AbstractCallback {
    error ZeroAddress();

    event ExperimentFrozen(
        uint256 indexed experimentId, uint256 chi2e6, uint64 total, uint8 fallbackArm, uint8 sigLevel
    );
    event FallbackArmed(uint256 indexed experimentId, uint8 fallbackArm);
    event FreezeReaffirmed(uint256 indexed experimentId);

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

    constructor(IPayable callbackProxy_, address callbackSender_, address origin_)
        payable
        AbstractCallback(callbackProxy_, callbackSender_)
    {
        if (origin_ == address(0)) revert ZeroAddress();
        origin = ExperimentOrigin(origin_);
    }

    /// @notice Cover outstanding callback-proxy debt so future callbacks keep landing.
    function coverDebt() external {
        _coverDebt();
    }

    /// @notice Reactive callback entry point. The network overwrites `reactive_` with the
    ///         calling reactive contract's address.
    function freezeExperiment(
        address reactive_,
        uint256 experimentId,
        uint256 chi2e6,
        uint64 total,
        uint8 fallbackArm,
        uint8 sigLevel
    ) external onlyServiceProvider onlyCallbackSender(reactive_) {
        FreezeRecord storage rec = freezes[experimentId];
        if (rec.frozen) {
            emit FreezeReaffirmed(experimentId);
            origin.applyFreeze(experimentId, rec.chi2e6, rec.total, rec.fallbackArm, rec.sigLevel);
            return;
        }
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

    /// @notice Safe routing: frozen experiments always serve the fallback arm.
    function route(uint256 experimentId, uint8 preferredArm) external view returns (uint8 arm, bool frozen) {
        FreezeRecord storage rec = freezes[experimentId];
        if (rec.frozen) return (rec.fallbackArm, true);
        return (preferredArm, false);
    }

    function isFrozen(uint256 experimentId) external view returns (bool) {
        return freezes[experimentId].frozen;
    }
}

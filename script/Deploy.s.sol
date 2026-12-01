// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console} from "forge-std/Script.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {ExperimentOrigin} from "../contracts/src/ExperimentOrigin.sol";
import {MissingHalfReactive} from "../contracts/src/MissingHalfReactive.sol";
import {ExperimentGuardCallback} from "../contracts/src/ExperimentGuardCallback.sol";

/// @notice Step 1 — broadcast on the origin / destination chain (Base Sepolia).
contract DeployOrigin is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(pk);
        ExperimentOrigin origin = new ExperimentOrigin();
        console.log("ExperimentOrigin", address(origin));
        vm.stopBroadcast();
    }
}

/// @notice Step 2 — broadcast on Reactive Lasna. Fund the contract with lREACT.
contract DeployReactive is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        uint256 originChainId = vm.envUint("ORIGIN_CHAIN_ID");
        uint256 destChainId = vm.envUint("DEST_CHAIN_ID");
        uint256 fund = vm.envOr("REACT_FUND_WEI", uint256(0.1 ether));
        uint64 gasLimit = uint64(vm.envOr("CALLBACK_GAS_LIMIT", uint256(400_000)));

        vm.startBroadcast(pk);
        MissingHalfReactive reactive = new MissingHalfReactive{value: fund}(originChainId, destChainId, gasLimit);
        console.log("MissingHalfReactive", address(reactive));
        vm.stopBroadcast();
    }
}

/// @notice Step 3 — broadcast on Base Sepolia. Deploys the guard and wires the origin.
contract DeployGuardAndWire is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address originAddr = vm.envAddress("ORIGIN_ADDRESS");
        address reactiveAddr = vm.envAddress("REACTIVE_ADDRESS");
        address proxy = vm.envAddress("CALLBACK_PROXY");
        uint256 fund = vm.envOr("DEST_FUND_WEI", uint256(0.02 ether));

        vm.startBroadcast(pk);
        ExperimentGuardCallback guard = new ExperimentGuardCallback{value: fund}(
            IPayable(payable(proxy)), reactiveAddr, originAddr
        );
        ExperimentOrigin(originAddr).setGuard(address(guard));
        console.log("ExperimentGuardCallback", address(guard));
        vm.stopBroadcast();
    }
}

/// @notice Step 4 — broadcast on Lasna. Binds the destination and opens the subscription.
/// @dev `watch()` calls SYSTEM.subscribe and must be sent as a live Lasna transaction
///      (do not rely on constructor subscribe — Foundry simulation has no SYSTEM code).
contract WatchAndSetDestination is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        MissingHalfReactive reactive = MissingHalfReactive(payable(vm.envAddress("REACTIVE_ADDRESS")));
        address originAddr = vm.envAddress("ORIGIN_ADDRESS");
        address guardAddr = vm.envAddress("GUARD_ADDRESS");

        vm.startBroadcast(pk);
        reactive.setDestination(guardAddr);
        reactive.watch(originAddr);
        vm.stopBroadcast();
        console.log("watching", originAddr);
        console.log("destination", guardAddr);
    }
}

/// @notice Step 5 — broadcast on Base Sepolia. Opens a 50/50 p<0.001 demo experiment.
contract OpenDemoExperiment is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        ExperimentOrigin origin = ExperimentOrigin(vm.envAddress("ORIGIN_ADDRESS"));
        uint32 minSamples = uint32(vm.envOr("MIN_SAMPLES", uint256(100)));
        uint8 sigLevel = uint8(vm.envOr("SIG_LEVEL", uint256(2)));

        uint16[] memory weights = new uint16[](2);
        weights[0] = 5_000;
        weights[1] = 5_000;

        vm.startBroadcast(pk);
        uint256 id = origin.openExperiment(weights, minSamples, sigLevel, 0);
        console.log("experimentId", id);
        vm.stopBroadcast();
    }
}

/// @notice Optional helper — stream a burst of assignments for a live demo.
contract AssignBurst is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        ExperimentOrigin origin = ExperimentOrigin(vm.envAddress("ORIGIN_ADDRESS"));
        uint256 experimentId = vm.envUint("EXPERIMENT_ID");
        uint256 count = vm.envOr("ASSIGN_COUNT", uint256(10));
        uint256 armMode = vm.envOr("ARM_MODE", uint256(2)); // 0, 1, or 2 = alternate

        vm.startBroadcast(pk);
        for (uint256 i; i < count; ++i) {
            uint8 arm = armMode == 2 ? uint8(i % 2) : uint8(armMode);
            origin.assign(experimentId, arm, address(uint160(uint256(keccak256(abi.encode(block.timestamp, i))))));
        }
        vm.stopBroadcast();
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console} from "forge-std/Script.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {ExperimentOrigin} from "../contracts/src/ExperimentOrigin.sol";
import {MissingHalfReactive} from "../contracts/src/MissingHalfReactive.sol";
import {ExperimentGuardCallback} from "../contracts/src/ExperimentGuardCallback.sol";
import {FeeExperimentRouter} from "../contracts/src/FeeExperimentRouter.sol";

/// @dev Every entry point pins its chain so a mainnet broadcast is impossible.
abstract contract TestnetOnly is Script {
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant LASNA = 5318007;

    function _onlyBaseSepolia() internal view {
        require(block.chainid == BASE_SEPOLIA, "Missing Half: Base Sepolia (84532) only");
    }

    function _onlyLasna() internal view {
        require(block.chainid == LASNA, "Missing Half: Reactive Lasna (5318007) only");
    }
}

/// @notice Step 1 — Base Sepolia: origin registry.
contract DeployOrigin is TestnetOnly {
    function run() external {
        _onlyBaseSepolia();
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        ExperimentOrigin origin = new ExperimentOrigin();
        vm.stopBroadcast();
        console.log("ExperimentOrigin", address(origin));
    }
}

/// @notice Step 2 — Lasna: reactive contract, funded with lREACT.
contract DeployReactive is TestnetOnly {
    function run() external {
        _onlyLasna();
        uint256 fund = vm.envOr("REACT_FUND_WEI", uint256(1 ether));
        uint64 gasLimit = uint64(vm.envOr("CALLBACK_GAS_LIMIT", uint256(400_000)));
        uint64 cooldown = uint64(vm.envOr("RETRY_COOLDOWN", uint256(10)));
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        MissingHalfReactive reactive =
            new MissingHalfReactive{value: fund}(BASE_SEPOLIA, BASE_SEPOLIA, gasLimit, cooldown);
        vm.stopBroadcast();
        console.log("MissingHalfReactive", address(reactive));
    }
}

/// @notice Step 3 — Base Sepolia: guard (bakes in the reactive address), origin wiring, router.
contract DeployGuardRouterAndWire is TestnetOnly {
    function run() external {
        _onlyBaseSepolia();
        address originAddr = vm.envAddress("ORIGIN_ADDRESS");
        address reactiveAddr = vm.envAddress("REACTIVE_ADDRESS");
        address proxy = vm.envAddress("CALLBACK_PROXY");
        uint256 fund = vm.envOr("DEST_FUND_WEI", uint256(0.02 ether));

        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        ExperimentGuardCallback guard =
            new ExperimentGuardCallback{value: fund}(IPayable(payable(proxy)), reactiveAddr, originAddr);
        ExperimentOrigin(originAddr).setGuard(address(guard));
        FeeExperimentRouter router = new FeeExperimentRouter(address(guard));
        vm.stopBroadcast();
        console.log("ExperimentGuardCallback", address(guard));
        console.log("FeeExperimentRouter", address(router));
    }
}

/// @notice Step 4 — Lasna: bind destination and subscribe to the origin.
contract WatchAndSetDestination is TestnetOnly {
    function run() external {
        _onlyLasna();
        MissingHalfReactive reactive = MissingHalfReactive(payable(vm.envAddress("REACTIVE_ADDRESS")));
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        reactive.setDestination(vm.envAddress("GUARD_ADDRESS"));
        reactive.watch(vm.envAddress("ORIGIN_ADDRESS"));
        vm.stopBroadcast();
    }
}

/// @notice Step 5 — Base Sepolia: open the demo experiments and fee tiers (30 bps / 10 bps).
contract OpenDemoExperiments is TestnetOnly {
    function run() external {
        _onlyBaseSepolia();
        ExperimentOrigin origin = ExperimentOrigin(vm.envAddress("ORIGIN_ADDRESS"));
        FeeExperimentRouter router = FeeExperimentRouter(vm.envAddress("ROUTER_ADDRESS"));
        uint32 minSamples = uint32(vm.envOr("MIN_SAMPLES", uint256(20)));
        uint8 sigLevel = uint8(vm.envOr("SIG_LEVEL", uint256(2)));
        uint256 count = vm.envOr("EXPERIMENT_COUNT", uint256(2));

        uint16[] memory weights = new uint16[](2);
        weights[0] = 5_000;
        weights[1] = 5_000;
        uint16[] memory fees = new uint16[](2);
        fees[0] = 30; // control / safe fallback
        fees[1] = 10; // treatment

        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        for (uint256 i; i < count; ++i) {
            uint256 id = origin.openExperiment(weights, minSamples, sigLevel, 0);
            router.configure(id, fees);
            console.log("experimentId", id);
        }
        vm.stopBroadcast();
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";

/// @dev Etched onto the official SYSTEM address `0x8888…8888` in Foundry tests.
contract MockSystem {
    struct Sub {
        uint256 chainId;
        address contract_;
        uint256 t0;
        uint256 t1;
        uint256 t2;
        uint256 t3;
    }

    Sub[] public subscriptions;
    ISystemContract.CallbackConfiguration_V_1_0 public lastCallback;
    uint256 public callbackCount;
    mapping(address => uint256) public debtOf;

    function subscribe(uint256 chainId_, address contract_, uint256 t0, uint256 t1, uint256 t2, uint256 t3) external {
        subscriptions.push(Sub(chainId_, contract_, t0, t1, t2, t3));
    }

    uint256 public unsubscribeCount;

    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {
        ++unsubscribeCount;
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 calldata config_) external {
        lastCallback = config_;
        ++callbackCount;
    }

    function requestCallback(ISystemContract.CallbackVersion, bytes calldata) external {}

    function debt(address contract_) external view returns (uint256) {
        return debtOf[contract_];
    }

    function setDebt(address contract_, uint256 amount) external {
        debtOf[contract_] = amount;
    }

    function subscriptionCount() external view returns (uint256) {
        return subscriptions.length;
    }

    function getLastCallback() external view returns (ISystemContract.CallbackConfiguration_V_1_0 memory) {
        return lastCallback;
    }

    receive() external payable {}
}

/// @dev Etched onto a destination callback-proxy address so `coverDebt()` can pay it.
contract MockCallbackProxy {
    mapping(address => uint256) public debtOf;

    function debt(address contract_) external view returns (uint256) {
        return debtOf[contract_];
    }

    function setDebt(address contract_, uint256 amount) external {
        debtOf[contract_] = amount;
    }

    receive() external payable {}
}

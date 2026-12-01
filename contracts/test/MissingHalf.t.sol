// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {AbstractPayer} from "@reactive/src/base/AbstractPayer.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {ExperimentOrigin} from "../src/ExperimentOrigin.sol";
import {MissingHalfReactive} from "../src/MissingHalfReactive.sol";
import {ExperimentGuardCallback} from "../src/ExperimentGuardCallback.sol";
import {MockSystem, MockCallbackProxy} from "./MockSystem.sol";

contract MissingHalfTest is Test {
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    address internal constant BASE_SEPOLIA_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;

    uint256 internal constant ORIGIN_CHAIN = 84532; // Base Sepolia
    uint256 internal constant DEST_CHAIN = 84532;

    MockSystem internal sys;
    ExperimentOrigin internal origin;
    MissingHalfReactive internal reactive;
    ExperimentGuardCallback internal guard;

    address internal owner = address(this);
    address internal alice = address(0xA11CE);
    address internal attacker = address(0xBAD);

    function setUp() public {
        MockSystem deployed = new MockSystem();
        vm.etch(SYSTEM_ADDR, address(deployed).code);
        sys = MockSystem(payable(SYSTEM_ADDR));

        MockCallbackProxy proxy = new MockCallbackProxy();
        vm.etch(BASE_SEPOLIA_PROXY, address(proxy).code);

        origin = new ExperimentOrigin();
        reactive = new MissingHalfReactive{value: 1 ether}(ORIGIN_CHAIN, DEST_CHAIN, 400_000);
        guard = new ExperimentGuardCallback{value: 0.1 ether}(
            IPayable(payable(BASE_SEPOLIA_PROXY)), address(reactive), address(origin)
        );
        origin.setGuard(address(guard));
        reactive.setDestination(address(guard));
        reactive.watch(address(origin));
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    function _open(uint16 w0, uint16 w1, uint32 minSamples, uint8 sigLevel, uint8 fallbackArm)
        internal
        returns (uint256 id)
    {
        uint16[] memory w = new uint16[](2);
        w[0] = w0;
        w[1] = w1;
        id = origin.openExperiment(w, minSamples, sigLevel, fallbackArm);
        _feedOpened(id);
    }

    function _feedOpened(uint256 id) internal {
        (
            ,
            ,
            uint8 armCount,
            uint8 sigLevel,
            uint8 fallbackArm,
            uint32 minSamples,
            ,
            ,
            uint16[] memory weightsBps,
        ) = origin.getExperiment(id);

        IReactive.LogRecord memory log;
        log.chainId = ORIGIN_CHAIN;
        log.contractAddress = address(origin);
        log.topic0 = uint256(reactive.EXPERIMENT_OPENED_TOPIC());
        log.topic1 = id;
        log.data = abi.encode(armCount, minSamples, sigLevel, fallbackArm, weightsBps);

        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
    }

    function _feedAssign(uint256 id, uint8 arm, address subject) internal {
        // Also record on the origin so end-state can be asserted either side.
        origin.assign(id, arm, subject);

        IReactive.LogRecord memory log;
        log.chainId = ORIGIN_CHAIN;
        log.contractAddress = address(origin);
        log.topic0 = uint256(reactive.ASSIGNMENT_TOPIC());
        log.topic1 = id;
        log.topic2 = arm;
        log.topic3 = uint256(uint160(subject));

        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
    }

    function _feedAssignOnlyReactive(uint256 id, uint8 arm, address subject) internal {
        IReactive.LogRecord memory log;
        log.chainId = ORIGIN_CHAIN;
        log.contractAddress = address(origin);
        log.topic0 = uint256(reactive.ASSIGNMENT_TOPIC());
        log.topic1 = id;
        log.topic2 = arm;
        log.topic3 = uint256(uint160(subject));
        vm.prank(SYSTEM_ADDR);
        reactive.react(log);
    }

    function _deliverCallback() internal {
        ISystemContract.CallbackConfiguration_V_1_0 memory cfg = sys.getLastCallback();
        assertEq(cfg.chainId, DEST_CHAIN);
        assertEq(cfg.recipient, address(guard));
        bytes memory payload = cfg.payload;
        address r = address(reactive);
        assembly {
            mstore(add(payload, 36), r)
        }
        vm.prank(BASE_SEPOLIA_PROXY);
        (bool ok, bytes memory err) = address(guard).call(payload);
        if (!ok) {
            assembly {
                revert(add(err, 32), mload(err))
            }
        }
    }

    function _subject(uint256 i) internal pure returns (address) {
        return address(uint160(0x10000 + i));
    }

    // ── subscription / wiring ────────────────────────────────────────────────

    function test_WatchSubscribesToBothTopics() public view {
        assertEq(sys.subscriptionCount(), 2);
        assertTrue(reactive.watching());
        assertEq(reactive.origin(), address(origin));
    }

    // ── balanced streams: no false positive ──────────────────────────────────

    function test_Balanced50_50_NoFalsePositive() public {
        uint256 id = _open(5_000, 5_000, 100, 2, 0);
        for (uint256 i; i < 100; ++i) {
            _feedAssign(id, uint8(i % 2), _subject(i));
        }
        (bool exists, bool frozen,, , , , uint256 chi2e6, uint64 total,,) = reactive.getTracked(id);
        assertTrue(exists);
        assertEq(total, 100);
        assertEq(chi2e6, 0);
        assertFalse(frozen);
        assertEq(sys.callbackCount(), 0);
        assertFalse(origin.isFrozen(id));
        assertFalse(guard.isFrozen(id));
    }

    function test_Balanced70_30_NoFalsePositive() public {
        uint256 id = _open(7_000, 3_000, 100, 2, 0);
        // 70 of arm 0, 30 of arm 1
        for (uint256 i; i < 70; ++i) {
            _feedAssign(id, 0, _subject(i));
        }
        for (uint256 i; i < 30; ++i) {
            _feedAssign(id, 1, _subject(1000 + i));
        }
        (, bool frozen,, , , , uint256 chi2e6, uint64 total,,) = reactive.getTracked(id);
        assertEq(total, 100);
        assertEq(chi2e6, 0);
        assertFalse(frozen);
        assertEq(sys.callbackCount(), 0);
    }

    // ── sudden missing-half drop ─────────────────────────────────────────────

    function test_MissingHalfDrop_FiresCallbackAndFreezes() public {
        uint256 id = _open(5_000, 5_000, 100, 2, 0);

        // Healthy 50/50 warmup
        for (uint256 i; i < 100; ++i) {
            _feedAssign(id, uint8(i % 2), _subject(i));
        }
        assertEq(sys.callbackCount(), 0);

        // Arm 1 goes silent. Crossing is at k=39 extra arm-0 assignments
        // (n0=89, n1=50, N=139, χ² ≈ 10.942 > 10.828).
        for (uint256 i; i < 38; ++i) {
            _feedAssign(id, 0, _subject(10_000 + i));
        }
        (, bool frozenBefore,, , , , uint256 chiBefore,,,) = reactive.getTracked(id);
        assertFalse(frozenBefore);
        assertEq(chiBefore, 10_463_768);
        assertEq(sys.callbackCount(), 0);

        _feedAssign(id, 0, _subject(10_038));

        (, bool frozen,, , , , uint256 chi2e6, uint64 total,,) = reactive.getTracked(id);
        assertTrue(frozen);
        assertEq(total, 139);
        assertEq(chi2e6, 10_942_446);
        assertEq(sys.callbackCount(), 1);

        _deliverCallback();

        assertTrue(guard.isFrozen(id));
        assertTrue(origin.isFrozen(id));
        (uint8 routed, bool routeFrozen) = guard.route(id, 1);
        assertTrue(routeFrozen);
        assertEq(routed, 0); // fallback arm

        // Further origin assignments are refused.
        vm.expectRevert(ExperimentOrigin.ExperimentIsFrozen.selector);
        origin.assign(id, 0, _subject(99_999));
    }

    function test_CallbackIsOneShot() public {
        uint256 id = _open(5_000, 5_000, 100, 2, 0);
        for (uint256 i; i < 100; ++i) {
            _feedAssign(id, 0, _subject(i)); // all arm 0 — χ² = 100 at N=100
        }
        assertEq(sys.callbackCount(), 1);

        // Subsequent assignments are ignored by the reactive contract once frozen
        // (and the origin will also reject after the callback is delivered, but
        // we feed the reactive side only here to simulate in-flight logs).
        _feedAssignOnlyReactive(id, 0, _subject(200));
        assertEq(sys.callbackCount(), 1);
    }

    // ── minimum-sample guard ─────────────────────────────────────────────────

    function test_MinSamplesGuard_NoEarlyTrigger() public {
        uint256 id = _open(5_000, 5_000, 100, 2, 0);
        // 99 assignments all into arm 0 — would be an enormous χ², but N < minSamples.
        for (uint256 i; i < 99; ++i) {
            _feedAssign(id, 0, _subject(i));
        }
        (, bool frozen,, , , , uint256 chi2e6, uint64 total,,) = reactive.getTracked(id);
        assertEq(total, 99);
        assertEq(chi2e6, 0); // statistic is not even computed yet
        assertFalse(frozen);
        assertEq(sys.callbackCount(), 0);

        _feedAssign(id, 0, _subject(99));
        (, frozen,, , , , chi2e6, total,,) = reactive.getTracked(id);
        assertEq(total, 100);
        assertEq(chi2e6, 100_000_000);
        assertTrue(frozen);
        assertEq(sys.callbackCount(), 1);
    }

    // ── unauthorized callback sender ─────────────────────────────────────────

    function test_UnauthorizedSenderRejected_NotProxy() public {
        uint256 id = _open(5_000, 5_000, 10, 2, 0);
        vm.prank(attacker);
        vm.expectRevert(
            abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, attacker, BASE_SEPOLIA_PROXY)
        );
        guard.freezeExperiment(address(reactive), id, 1, 10, 0, 2);
    }

    function test_UnauthorizedSenderRejected_WrongReactive() public {
        uint256 id = _open(5_000, 5_000, 10, 2, 0);
        vm.prank(BASE_SEPOLIA_PROXY);
        vm.expectRevert(
            abi.encodeWithSelector(AbstractCallback.CallbackNotAuthorized.selector, attacker, address(reactive))
        );
        guard.freezeExperiment(attacker, id, 1, 10, 0, 2);
    }

    function test_ReactRejectsNonSystemCaller() public {
        IReactive.LogRecord memory log;
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, attacker, SYSTEM_ADDR));
        reactive.react(log);
    }

    // ── multi-experiment isolation ───────────────────────────────────────────

    function test_MultiExperimentIsolation() public {
        uint256 broken = _open(5_000, 5_000, 100, 2, 0);
        uint256 healthy = _open(5_000, 5_000, 100, 2, 0);

        for (uint256 i; i < 100; ++i) {
            _feedAssign(broken, 0, _subject(i));
            _feedAssign(healthy, uint8(i % 2), _subject(50_000 + i));
        }

        (, bool frozenBroken,,,,,,,,) = reactive.getTracked(broken);
        (, bool frozenHealthy,, , , , uint256 chiHealthy, uint64 totalHealthy,,) = reactive.getTracked(healthy);
        assertTrue(frozenBroken);
        assertFalse(frozenHealthy);
        assertEq(chiHealthy, 0);
        assertEq(totalHealthy, 100);
        assertEq(sys.callbackCount(), 1);

        _deliverCallback();
        assertTrue(origin.isFrozen(broken));
        assertFalse(origin.isFrozen(healthy));

        // Healthy experiment still accepts assignments.
        origin.assign(healthy, 0, _subject(99_000));
        vm.expectRevert(ExperimentOrigin.ExperimentIsFrozen.selector);
        origin.assign(broken, 0, _subject(99_001));
    }

    // ── 70/30 observed as 50/50 rejects ──────────────────────────────────────

    function test_SeventyThirty_ObservedAsFiftyFifty_Rejects() public {
        uint256 id = _open(7_000, 3_000, 100, 2, 0);
        for (uint256 i; i < 100; ++i) {
            _feedAssign(id, uint8(i % 2), _subject(i));
        }
        (, bool frozen,, , , , uint256 chi2e6,,,) = reactive.getTracked(id);
        assertEq(chi2e6, 19_047_619);
        assertTrue(frozen);
    }

    // ── fuzz ─────────────────────────────────────────────────────────────────

    function testFuzz_BalancedPairsNeverTrigger(uint8 pairsRaw) public {
        uint256 pairs = bound(pairsRaw, 50, 200); // N = 2*pairs >= minSamples=100
        uint256 id = _open(5_000, 5_000, 100, 2, 0);
        for (uint256 i; i < pairs; ++i) {
            _feedAssign(id, 0, _subject(i));
            _feedAssign(id, 1, _subject(10_000 + i));
        }
        (, bool frozen,, , , , uint256 chi2e6, uint64 total,,) = reactive.getTracked(id);
        assertEq(total, uint64(pairs * 2));
        assertEq(chi2e6, 0);
        assertFalse(frozen);
        assertEq(sys.callbackCount(), 0);
    }

    function testFuzz_AllInOneArmFreezesAfterMinSamples(uint8 minRaw) public {
        // E_i >= 5 for a 50/50 split requires N >= 10; keep minSamples above that.
        uint32 minSamples = uint32(bound(minRaw, 20, 120));
        uint256 id = _open(5_000, 5_000, minSamples, 2, 0);
        for (uint256 i; i < minSamples; ++i) {
            _feedAssign(id, 0, _subject(i));
        }
        (, bool frozen,, , , , uint256 chi2e6, uint64 total,,) = reactive.getTracked(id);
        assertTrue(frozen);
        assertEq(total, uint64(minSamples));
        assertTrue(chi2e6 >= 10_828_000);
        assertEq(sys.callbackCount(), 1);
    }

    function testFuzz_BelowMinSamplesNeverFreezes(uint8 nRaw, uint8 armRaw) public {
        uint256 n = bound(nRaw, 1, 99);
        uint8 arm = uint8(bound(armRaw, 0, 1));
        uint256 id = _open(5_000, 5_000, 100, 2, 0);
        for (uint256 i; i < n; ++i) {
            _feedAssign(id, arm, _subject(i));
        }
        (, bool frozen,, , , , uint256 chi2e6, uint64 total,,) = reactive.getTracked(id);
        assertEq(total, uint64(n));
        assertEq(chi2e6, 0);
        assertFalse(frozen);
        assertEq(sys.callbackCount(), 0);
    }
}

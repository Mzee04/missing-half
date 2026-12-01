// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, Vm} from "forge-std/Test.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {AbstractPayer} from "@reactive/src/base/AbstractPayer.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {ExperimentOrigin} from "../src/ExperimentOrigin.sol";
import {MissingHalfReactive} from "../src/MissingHalfReactive.sol";
import {ExperimentGuardCallback} from "../src/ExperimentGuardCallback.sol";
import {FeeExperimentRouter} from "../src/FeeExperimentRouter.sol";
import {MockSystem, MockCallbackProxy} from "./MockSystem.sol";
import {
    DeployOrigin,
    DeployReactive,
    DeployGuardRouterAndWire,
    WatchAndSetDestination,
    OpenDemoExperiments
} from "../../script/Deploy.s.sol";

contract MissingHalfTest is Test {
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    address internal constant BASE_SEPOLIA_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    uint256 internal constant ORIGIN_CHAIN = 84532;
    uint256 internal constant DEST_CHAIN = 84532;

    uint8 internal constant S_NONE = 0;
    uint8 internal constant S_MONITORING = 1;
    uint8 internal constant S_REQUESTED = 2;
    uint8 internal constant S_CONFIRMED = 3;

    MockSystem internal sys;
    ExperimentOrigin internal origin;
    MissingHalfReactive internal reactive;
    ExperimentGuardCallback internal guard;
    FeeExperimentRouter internal router;

    address internal alice = address(0xA11CE);
    address internal attacker = address(0xBAD);
    uint256 internal nextSubject = 1;

    function setUp() public {
        MockSystem deployed = new MockSystem();
        vm.etch(SYSTEM_ADDR, address(deployed).code);
        sys = MockSystem(payable(SYSTEM_ADDR));
        MockCallbackProxy proxy = new MockCallbackProxy();
        vm.etch(BASE_SEPOLIA_PROXY, address(proxy).code);

        origin = new ExperimentOrigin();
        reactive = new MissingHalfReactive{value: 1 ether}(ORIGIN_CHAIN, DEST_CHAIN, 400_000, 10);
        guard = new ExperimentGuardCallback{value: 0.1 ether}(
            IPayable(payable(BASE_SEPOLIA_PROXY)), address(reactive), address(origin)
        );
        router = new FeeExperimentRouter(address(guard));
        origin.setGuard(address(guard));
        reactive.setDestination(address(guard));
        reactive.watch(address(origin));
        vm.recordLogs();
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    /// @dev Forward every origin-chain log recorded since the last relay into `react()`,
    ///      exactly as the Reactive Network would (the reactive filters by emitter itself).
    function _relay() internal {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(reactive)) continue;
            _react(_toRecord(logs[i]));
        }
    }

    function _toRecord(Vm.Log memory l) internal pure returns (IReactive.LogRecord memory r) {
        r.chainId = ORIGIN_CHAIN;
        r.contractAddress = l.emitter;
        if (l.topics.length > 0) r.topic0 = uint256(l.topics[0]);
        if (l.topics.length > 1) r.topic1 = uint256(l.topics[1]);
        if (l.topics.length > 2) r.topic2 = uint256(l.topics[2]);
        if (l.topics.length > 3) r.topic3 = uint256(l.topics[3]);
        r.data = l.data;
    }

    /// @dev First log emitted by `emitter` since the last read (skips reactive-side events).
    function _firstLogFrom(address emitter) internal returns (IReactive.LogRecord memory) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == emitter) return _toRecord(logs[i]);
        }
        revert("no log from emitter");
    }

    function _react(IReactive.LogRecord memory r) internal {
        vm.prank(SYSTEM_ADDR);
        reactive.react(r);
    }

    function _weights(uint256 k) internal pure returns (uint16[] memory w) {
        w = new uint16[](k);
        uint256 each = 10_000 / k;
        for (uint256 i; i < k; ++i) {
            w[i] = uint16(each);
        }
        w[0] += uint16(10_000 - each * k);
    }

    function _open(uint16[] memory w, uint32 minSamples, uint8 sig, uint8 fb) internal returns (uint256 id) {
        id = origin.openExperiment(w, minSamples, sig, fb);
        _relay();
    }

    function _open2(uint32 minSamples, uint8 sig) internal returns (uint256) {
        return _open(_weights(2), minSamples, sig, 0);
    }

    function _send(uint256 id, uint8 arm, uint256 n) internal {
        uint8[] memory arms = new uint8[](n);
        address[] memory subs = new address[](n);
        for (uint256 i; i < n; ++i) {
            arms[i] = arm;
            subs[i] = address(uint160(0x10000 + nextSubject++));
        }
        origin.assignBatch(id, arms, subs);
        _relay();
    }

    function _roundRobin(uint256 id, uint8 k, uint256 rounds) internal {
        for (uint256 r; r < rounds; ++r) {
            for (uint8 a; a < k; ++a) {
                _send(id, a, 1);
            }
        }
    }

    function _status(uint256 id) internal view returns (uint8 s) {
        (s,,,,,,,,,,,) = reactive.getTracked(id);
    }

    function _total(uint256 id) internal view returns (uint64 t) {
        (,,,,, t,,,,,,) = reactive.getTracked(id);
    }

    function _attempts(uint256 id) internal view returns (uint8 a) {
        (,,,,,,,, a,,,) = reactive.getTracked(id);
    }

    function _patched() internal view returns (bytes memory payload) {
        ISystemContract.CallbackConfiguration_V_1_0 memory cfg = sys.getLastCallback();
        assertEq(cfg.chainId, DEST_CHAIN);
        assertEq(cfg.recipient, address(guard));
        payload = cfg.payload;
        address r = address(reactive);
        assembly {
            mstore(add(payload, 36), r)
        }
    }

    /// @dev Network delivery of the last callback + relay of the origin confirmation log.
    function _deliverCallback() internal {
        bytes memory payload = _patched();
        vm.prank(BASE_SEPOLIA_PROXY);
        (bool ok, bytes memory err) = address(guard).call(payload);
        if (!ok) {
            assembly {
                revert(add(err, 32), mload(err))
            }
        }
        _relay();
    }

    /// @dev 4 balanced + 16 into arm 0 → 18/2 at N=20 → χ² = 12.8 → freeze at checkpoint 0 (p<0.001).
    function _demoSkew(uint256 id) internal {
        _send(id, 0, 2);
        _send(id, 1, 2);
        _send(id, 0, 16);
    }

    // ── wiring ───────────────────────────────────────────────────────────────

    function test_WatchSubscribesToThreeTopics() public view {
        assertEq(sys.subscriptionCount(), 3);
        assertTrue(reactive.watching());
        assertEq(reactive.origin(), address(origin));
        assertEq(reactive.destination(), address(guard));
    }

    function test_ReactRejectsNonSystemCaller() public {
        IReactive.LogRecord memory r;
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, attacker, SYSTEM_ADDR));
        reactive.react(r);
    }

    function test_AdminFunctionsOwnerOnly() public {
        vm.startPrank(attacker);
        vm.expectRevert(MissingHalfReactive.NotOwner.selector);
        reactive.setDestination(attacker);
        vm.expectRevert(MissingHalfReactive.NotOwner.selector);
        reactive.retryFreeze(1);
        vm.expectRevert(MissingHalfReactive.NotOwner.selector);
        reactive.unwatch();
        vm.expectRevert(ExperimentOrigin.NotOwner.selector);
        origin.setReporter(attacker, true);
        vm.expectRevert(ExperimentOrigin.NotOwner.selector);
        origin.openExperiment(_weights(2), 20, 2, 0);
        vm.expectRevert(FeeExperimentRouter.NotOwner.selector);
        router.configure(1, new uint16[](2));
        vm.stopPrank();
    }

    function test_DeployScriptsRefuseNonTestnet() public {
        vm.chainId(1);
        DeployOrigin d1 = new DeployOrigin();
        vm.expectRevert(bytes("Missing Half: Base Sepolia (84532) only"));
        d1.run();
        DeployReactive d2 = new DeployReactive();
        vm.expectRevert(bytes("Missing Half: Reactive Lasna (5318007) only"));
        d2.run();
        DeployGuardRouterAndWire d3 = new DeployGuardRouterAndWire();
        vm.expectRevert(bytes("Missing Half: Base Sepolia (84532) only"));
        d3.run();
        WatchAndSetDestination d4 = new WatchAndSetDestination();
        vm.expectRevert(bytes("Missing Half: Reactive Lasna (5318007) only"));
        d4.run();
        OpenDemoExperiments d5 = new OpenDemoExperiments();
        vm.expectRevert(bytes("Missing Half: Base Sepolia (84532) only"));
        d5.run();
        // Lasna-only scripts also refuse Base Sepolia, and vice versa.
        vm.chainId(84532);
        vm.expectRevert(bytes("Missing Half: Reactive Lasna (5318007) only"));
        d2.run();
        vm.chainId(5318007);
        vm.expectRevert(bytes("Missing Half: Base Sepolia (84532) only"));
        d1.run();
    }

    // ── 1. reporter authorization ────────────────────────────────────────────

    function test_UnauthorizedReporterCannotInject() public {
        uint256 id = _open2(20, 2);
        vm.startPrank(attacker);
        vm.expectRevert(ExperimentOrigin.NotReporter.selector);
        origin.assign(id, 0, attacker);
        vm.expectRevert(ExperimentOrigin.NotReporter.selector);
        origin.assignBatch(id, new uint8[](1), new address[](1));
        vm.expectRevert(ExperimentOrigin.NotReporter.selector);
        origin.assignWeighted(id, attacker);
        vm.stopPrank();

        origin.setReporter(alice, true);
        vm.prank(alice);
        origin.assign(id, 1, address(0x1234));
        origin.setReporter(alice, false);
        vm.prank(alice);
        vm.expectRevert(ExperimentOrigin.NotReporter.selector);
        origin.assign(id, 1, address(0x5678));
        _relay();
        assertEq(_total(id), 1);
    }

    // ── 2. duplicate subject ─────────────────────────────────────────────────

    function test_DuplicateSubjectRejected() public {
        uint256 id = _open2(20, 2);
        uint256 id2 = _open2(20, 2);
        origin.assign(id, 0, alice);
        vm.expectRevert(abi.encodeWithSelector(ExperimentOrigin.DuplicateSubject.selector, id, alice));
        origin.assign(id, 1, alice);
        // Same subject may join a different experiment.
        origin.assign(id2, 1, alice);
        // Duplicate inside one batch is rejected atomically.
        uint8[] memory arms = new uint8[](2);
        address[] memory subs = new address[](2);
        subs[0] = address(0x77);
        subs[1] = address(0x77);
        vm.expectRevert(abi.encodeWithSelector(ExperimentOrigin.DuplicateSubject.selector, id, address(0x77)));
        origin.assignBatch(id, arms, subs);
        assertTrue(origin.assigned(id, alice));
    }

    function test_AssignmentSequenceMonotonic() public {
        uint256 id = _open2(20, 2);
        vm.recordLogs();
        origin.assign(id, 0, address(0x1));
        origin.assign(id, 1, address(0x2));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(abi.decode(logs[0].data, (uint256)), 1);
        assertEq(abi.decode(logs[1].data, (uint256)), 2);
        vm.recordLogs();
    }

    // ── 3. failed callback recovery ──────────────────────────────────────────

    function test_FailedCallback_RetryThenConfirmed() public {
        uint256 id = _open2(20, 2);
        _demoSkew(id);
        assertEq(_status(id), S_REQUESTED);
        assertEq(_attempts(id), 1);
        assertEq(sys.callbackCount(), 1);

        // Delivery fails on the destination (e.g. wrong sender / out of gas): nothing frozen.
        bytes memory bad = sys.getLastCallback().payload; // unpatched: sender = address(0)
        vm.prank(BASE_SEPOLIA_PROXY);
        (bool ok,) = address(guard).call(bad);
        assertFalse(ok);
        assertFalse(origin.isFrozen(id));

        // Traffic keeps flowing → bounded auto-retry after `retryCooldown` (10) assignments.
        _send(id, 0, 9);
        assertEq(sys.callbackCount(), 1);
        _send(id, 0, 1);
        assertEq(sys.callbackCount(), 2);
        assertEq(_attempts(id), 2);

        // Owner reconciliation.
        reactive.retryFreeze(id);
        assertEq(_attempts(id), 3);
        // Cap: no further auto-retries.
        _send(id, 1, 25);
        assertEq(sys.callbackCount(), 3);
        assertEq(_status(id), S_REQUESTED);

        _deliverCallback();
        assertTrue(origin.isFrozen(id));
        assertTrue(guard.isFrozen(id));
        assertEq(_status(id), S_CONFIRMED);
        // The frozen payload is the original detection, not the later traffic.
        (, uint8 fb,, uint64 total, uint256 chi,) = guard.freezes(id);
        assertEq(fb, 0);
        assertEq(total, 20);
        assertEq(chi, 12_800_000);
    }

    function test_DuplicateCallback_IsIdempotentAndReconfirms() public {
        uint256 id = _open2(20, 2);
        _demoSkew(id);
        bytes memory payload = _patched();
        _deliverCallback();
        assertEq(_status(id), S_CONFIRMED);

        vm.expectEmit(true, false, false, false, address(guard));
        emit ExperimentGuardCallback.FreezeReaffirmed(id);
        vm.prank(BASE_SEPOLIA_PROXY);
        (bool ok,) = address(guard).call(payload);
        assertTrue(ok);
        _relay();
        assertEq(_status(id), S_CONFIRMED);
        assertEq(sys.callbackCount(), 1);
    }

    function test_RetryFreeze_OnlyWhenRequested() public {
        uint256 id = _open2(20, 2);
        vm.expectRevert(MissingHalfReactive.NotFreezeRequested.selector);
        reactive.retryFreeze(id);
    }

    function test_FreezeDeferredWithoutDestination_ThenRetry() public {
        MissingHalfReactive r2 = new MissingHalfReactive{value: 1 ether}(ORIGIN_CHAIN, DEST_CHAIN, 0, 0);
        ExperimentOrigin o2 = new ExperimentOrigin();
        r2.watch(address(o2));
        uint256 id = o2.openExperiment(_weights(2), 20, 2, 0);
        uint8[] memory arms = new uint8[](20);
        address[] memory subs = new address[](20);
        for (uint256 i; i < 20; ++i) {
            arms[i] = i < 18 ? 0 : 1;
            subs[i] = address(uint160(0x9000 + i));
        }
        o2.assignBatch(id, arms, subs);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(o2)) continue;
            vm.prank(SYSTEM_ADDR);
            r2.react(_toRecord(logs[i]));
        }
        assertEq(uint8(r2.statusOf(id)), S_REQUESTED);
        uint256 before = sys.callbackCount();
        vm.expectRevert(MissingHalfReactive.NoDestination.selector);
        r2.retryFreeze(id);
        r2.setDestination(address(guard));
        r2.retryFreeze(id);
        assertEq(sys.callbackCount(), before + 1);
        assertEq(r2.callbackGasLimit(), 400_000);
        assertEq(r2.retryCooldown(), 10);
    }

    // ── 4. healthy streams (reactive path) ───────────────────────────────────

    function test_HealthyBalanced_StaysMonitoringAcrossCheckpoints() public {
        uint256 id = _open2(20, 2);
        _roundRobin(id, 2, 80); // N = 160 → checkpoints 20, 40, 80, 160
        assertEq(_status(id), S_MONITORING);
        (,,,,, uint64 total, uint64 nextCp, uint8 j,,,,) = reactive.getTracked(id);
        assertEq(total, 160);
        assertEq(j, 4);
        assertEq(nextCp, 320);
        assertEq(sys.callbackCount(), 0);
    }

    function test_CheckpointsOnly_NoPeekingBetween() public {
        uint256 id = _open2(20, 2);
        _send(id, 0, 10);
        _send(id, 1, 10); // N=20 balanced → passes j=0
        _send(id, 0, 19); // N=39: wildly skewed, but no checkpoint
        assertEq(_status(id), S_MONITORING);
        _send(id, 0, 1); // N=40: 30/10 → χ²=10 < 13.41 → still healthy at p<0.001
        assertEq(_status(id), S_MONITORING);
        _send(id, 0, 40); // N=80: 70/10 → χ²=45 → reject
        assertEq(_status(id), S_REQUESTED);
    }

    function test_ExpectedCountGuard_SkipsCheckpoint() public {
        uint16[] memory w = new uint16[](2);
        w[0] = 9_000;
        w[1] = 1_000;
        uint256 id = _open(w, 20, 2, 0);
        _send(id, 0, 20); // E_1 = 2 < 5 → skipped (α_0 still spent)
        (,,,,,, uint64 nextCp, uint8 j,,,,) = reactive.getTracked(id);
        assertEq(j, 1);
        assertEq(nextCp, 40);
        assertEq(_status(id), S_MONITORING);
    }

    function testFuzz_BalancedPairsNeverTrigger(uint8 pairsRaw) public {
        uint256 pairs = bound(pairsRaw, 1, 120);
        uint256 id = _open2(20, 2);
        _roundRobin(id, 2, pairs);
        assertEq(_status(id), S_MONITORING);
    }

    function testFuzz_SkewBeforeMinSamplesNeverFreezes(uint8 nRaw) public {
        uint256 n = bound(nRaw, 1, 19);
        uint256 id = _open2(20, 2);
        _send(id, 0, n);
        assertEq(_status(id), S_MONITORING);
    }

    // ── 5. zero-weight arms ──────────────────────────────────────────────────

    function test_ZeroWeightRejected_Origin() public {
        uint16[] memory w = new uint16[](3);
        w[0] = 5_000;
        w[1] = 5_000;
        vm.expectRevert(ExperimentOrigin.ZeroWeight.selector);
        origin.openExperiment(w, 20, 2, 0);
    }

    function test_InvalidParamsRejected_Origin() public {
        vm.expectRevert(ExperimentOrigin.InvalidSigLevel.selector);
        origin.openExperiment(_weights(2), 20, 3, 0);
        vm.expectRevert(ExperimentOrigin.ArmOutOfRange.selector);
        origin.openExperiment(_weights(2), 20, 2, 2);
        vm.expectRevert(ExperimentOrigin.InvalidMinSamples.selector);
        origin.openExperiment(_weights(2), 0, 2, 0);
        vm.expectRevert(ExperimentOrigin.InvalidArms.selector);
        origin.openExperiment(_weights(1), 20, 2, 0);
        vm.expectRevert(ExperimentOrigin.InvalidArms.selector);
        origin.openExperiment(new uint16[](9), 20, 2, 0);
        uint16[] memory bad = new uint16[](2);
        bad[0] = 5_000;
        bad[1] = 4_000;
        vm.expectRevert(ExperimentOrigin.WeightSumNotDenom.selector);
        origin.openExperiment(bad, 20, 2, 0);
    }

    function _openedLog(uint256 id, uint256 k, uint256 minS, uint256 sig, uint256 fb, uint16[] memory w)
        internal
        view
        returns (IReactive.LogRecord memory r)
    {
        r.chainId = ORIGIN_CHAIN;
        r.contractAddress = address(origin);
        r.topic0 = uint256(reactive.EXPERIMENT_OPENED_TOPIC());
        r.topic1 = id;
        r.data = abi.encode(k, minS, sig, fb, w);
    }

    function test_ZeroWeightRejected_Reactive() public {
        uint16[] memory w = new uint16[](3);
        w[0] = 5_000;
        w[1] = 5_000;
        _react(_openedLog(99, 3, 20, 2, 0, w));
        assertEq(_status(99), S_NONE);
        assertEq(reactive.ignoredLogs(), 1);
    }

    function test_InvalidFallbackRejected_Reactive() public {
        _react(_openedLog(98, 2, 20, 2, 2, _weights(2)));
        assertEq(_status(98), S_NONE);
        _react(_openedLog(97, 3, 20, 2, 0, _weights(2))); // armCount ≠ len
        assertEq(_status(97), S_NONE);
        _react(_openedLog(96, 2, 0, 2, 0, _weights(2))); // minSamples 0
        assertEq(_status(96), S_NONE);
        _react(_openedLog(95, 2, 20, 3, 0, _weights(2))); // sig 3
        assertEq(_status(95), S_NONE);
        assertEq(reactive.ignoredLogs(), 4);
    }

    // ── 6. duplicate delivery ────────────────────────────────────────────────

    function test_DuplicateEventDeliveryIgnored() public {
        uint256 id = _open2(20, 2);
        origin.assign(id, 0, address(0x1));
        IReactive.LogRecord memory r = _firstLogFrom(address(origin));
        _react(r);
        _react(r);
        _react(r);
        assertEq(_total(id), 1);
        assertEq(reactive.ignoredLogs(), 2);

        // Duplicate ExperimentOpened is also ignored (state not reset).
        IReactive.LogRecord memory op = _openedLog(id, 2, 20, 2, 0, _weights(2));
        _react(op);
        assertEq(_total(id), 1);
        assertEq(reactive.ignoredLogs(), 3);
    }

    function test_StaleOutOfOrderSequenceIgnored() public {
        uint256 id = _open2(20, 2);
        IReactive.LogRecord memory r;
        r.chainId = ORIGIN_CHAIN;
        r.contractAddress = address(origin);
        r.topic0 = uint256(reactive.ASSIGNMENT_TOPIC());
        r.topic1 = id;
        r.data = abi.encode(uint256(5));
        _react(r);
        r.data = abi.encode(uint256(3));
        _react(r);
        assertEq(_total(id), 1);
    }

    // ── 7. malformed data ────────────────────────────────────────────────────

    function test_MalformedData_DoesNotRevert() public {
        uint256 id = _open2(20, 2);
        IReactive.LogRecord memory r;
        r.chainId = ORIGIN_CHAIN;
        r.contractAddress = address(origin);

        r.topic0 = uint256(reactive.EXPERIMENT_OPENED_TOPIC());
        r.topic1 = 500;
        r.data = hex"deadbeef";
        _react(r); // short
        r.data = abi.encode(uint256(2), uint256(20), uint256(2), uint256(0), uint256(999), uint256(2), 5000, 5000);
        _react(r); // bad offset
        r.data = abi.encode(uint256(2), uint256(20), uint256(2), uint256(0), uint256(160), type(uint256).max);
        _react(r); // absurd length
        r.data = abi.encode(uint256(2), uint256(20), uint256(2), uint256(0), uint256(160), uint256(2), 5000);
        _react(r); // truncated array
        assertEq(_status(500), S_NONE);

        r.topic0 = uint256(reactive.ASSIGNMENT_TOPIC());
        r.topic1 = id;
        r.topic2 = 256; // the old uint8 wrap bug: must not count as arm 0
        r.data = abi.encode(uint256(1));
        _react(r);
        r.topic2 = 2; // arm ≥ armCount
        _react(r);
        r.topic2 = 0;
        r.data = "";
        _react(r); // no sequence
        r.data = abi.encode(type(uint256).max);
        _react(r); // sequence overflow
        assertEq(_total(id), 0);

        r.topic0 = uint256(keccak256("Unknown()"));
        _react(r); // unknown topic: silently ignored
        r.topic0 = uint256(reactive.ASSIGNMENT_TOPIC());
        r.topic1 = 12345; // unknown experiment
        r.data = abi.encode(uint256(1));
        _react(r);
        assertEq(reactive.ignoredLogs(), 9);
    }

    function testFuzz_ReactNeverReverts(uint8 topicSel, uint256 t1, uint256 t2, bytes calldata data) public {
        _open2(20, 2);
        IReactive.LogRecord memory r;
        r.chainId = ORIGIN_CHAIN;
        r.contractAddress = address(origin);
        r.topic0 = topicSel % 3 == 0
            ? uint256(reactive.EXPERIMENT_OPENED_TOPIC())
            : topicSel % 3 == 1 ? uint256(reactive.ASSIGNMENT_TOPIC()) : uint256(reactive.EXPERIMENT_FROZEN_TOPIC());
        r.topic1 = t1 % 4;
        r.topic2 = t2;
        r.data = data;
        _react(r);
    }

    function test_WrongChainOrEmitterIgnored() public {
        uint256 id = _open2(20, 2);
        origin.assign(id, 0, address(0x1));
        IReactive.LogRecord memory r = _firstLogFrom(address(origin));
        r.chainId = 1;
        _react(r);
        r.chainId = ORIGIN_CHAIN;
        r.contractAddress = attacker;
        _react(r);
        assertEq(_total(id), 0);
        r.contractAddress = address(origin);
        _react(r);
        assertEq(_total(id), 1); // sanity: the genuine record does count
    }

    // ── 8. watch / unwatch isolation ─────────────────────────────────────────

    function test_WatchUnwatch_OriginIsolation() public {
        uint256 idA = _open2(20, 2);
        _send(idA, 0, 7);
        bytes32 keyA = reactive.experimentKey(ORIGIN_CHAIN, address(origin), idA);

        reactive.unwatch();
        assertEq(sys.unsubscribeCount(), 3);
        assertEq(reactive.origin(), address(0));
        assertFalse(reactive.watching());

        ExperimentOrigin originB = new ExperimentOrigin();
        reactive.watch(address(originB));
        assertEq(sys.subscriptionCount(), 6);

        // Old origin's logs are ignored now.
        _send(idA, 0, 3);
        (,,,,, uint64 totalA,,,,,,) = reactive.getTrackedByKey(keyA);
        assertEq(totalA, 7);

        // New origin reuses experimentId 1 — namespaced, no collision.
        uint256 idB = originB.openExperiment(_weights(2), 20, 2, 0);
        assertEq(idB, idA);
        _relay();
        assertEq(_status(idB), S_MONITORING);
        assertEq(_total(idB), 0);
        bytes32 keyB = reactive.experimentKey(ORIGIN_CHAIN, address(originB), idB);
        assertTrue(keyA != keyB);
        (,,,,, totalA,,,,,,) = reactive.getTrackedByKey(keyA);
        assertEq(totalA, 7);
        assertEq(reactive.trackedCount(), 2);
    }

    function test_WatchTwiceReverts() public {
        vm.expectRevert(MissingHalfReactive.AlreadyWatching.selector);
        reactive.watch(address(origin));
        reactive.unwatch();
        vm.expectRevert(MissingHalfReactive.NotWatching.selector);
        reactive.unwatch();
    }

    // ── 9. end-to-end, 2..8 arms ─────────────────────────────────────────────

    function test_EndToEnd_TwoArm_DemoFreeze() public {
        uint256 id = _open2(20, 2);
        _demoSkew(id);
        assertEq(_status(id), S_REQUESTED);
        ISystemContract.CallbackConfiguration_V_1_0 memory cfg = sys.getLastCallback();
        assertEq(cfg.gasLimit, 400_000);
        _deliverCallback();
        assertTrue(origin.isFrozen(id));
        assertEq(_status(id), S_CONFIRMED);
        vm.expectRevert(ExperimentOrigin.ExperimentIsFrozen.selector);
        origin.assign(id, 0, address(0xFEED));
        (uint8 arm, bool frozen) = guard.route(id, 1);
        assertEq(arm, 0);
        assertTrue(frozen);
    }

    function _e2eArms(uint8 k) internal {
        uint16[] memory w = _weights(k);
        uint32 minS = uint32(20) * k;
        uint256 id = _open(w, minS, 2, k - 1);
        uint256 healthy = _open(w, minS, 2, 0);

        _roundRobin(healthy, k, 20); // N = 20k, exact fit → checkpoint 0 passes
        assertEq(_status(healthy), S_MONITORING);

        _send(id, 0, minS);
        assertEq(_status(id), S_REQUESTED);
        _deliverCallback();
        assertEq(_status(id), S_CONFIRMED);
        assertTrue(origin.isFrozen(id));
        assertFalse(origin.isFrozen(healthy));
        (uint8 arm, bool frozen) = guard.route(id, 0);
        assertEq(arm, k - 1);
        assertTrue(frozen);
    }

    function test_EndToEnd_3Arms() public {
        _e2eArms(3);
    }

    function test_EndToEnd_4Arms() public {
        _e2eArms(4);
    }

    function test_EndToEnd_5Arms() public {
        _e2eArms(5);
    }

    function test_EndToEnd_6Arms() public {
        _e2eArms(6);
    }

    function test_EndToEnd_7Arms() public {
        _e2eArms(7);
    }

    function test_EndToEnd_8Arms() public {
        _e2eArms(8);
    }

    function test_MultiExperimentIsolation() public {
        uint256 a = _open2(20, 2);
        uint256 b = _open2(20, 2);
        _demoSkew(a);
        _roundRobin(b, 2, 10);
        _deliverCallback();
        assertTrue(origin.isFrozen(a));
        assertFalse(origin.isFrozen(b));
        assertEq(_status(b), S_MONITORING);
    }

    function test_SeventyThirty_ObservedAsFiftyFifty_Rejects() public {
        uint16[] memory w = new uint16[](2);
        w[0] = 7_000;
        w[1] = 3_000;
        uint256 id = _open(w, 100, 2, 0);
        _roundRobin(id, 2, 50);
        assertEq(_status(id), S_REQUESTED);
    }

    // ── 10. consumer router ──────────────────────────────────────────────────

    function test_Router_FallbackBeforeVsAfterFreeze() public {
        uint256 id = _open2(20, 2);
        uint16[] memory fees = new uint16[](2);
        fees[0] = 30;
        fees[1] = 10;
        router.configure(id, fees);

        (uint16 fee, uint8 served, bool fb) = router.quoteFee(id, 1);
        assertEq(fee, 10);
        assertEq(served, 1);
        assertFalse(fb);

        vm.expectEmit(true, true, false, true, address(router));
        emit FeeExperimentRouter.Routed(id, alice, 1, 1, 10, false);
        vm.prank(alice);
        assertEq(router.executeRoute(id, 1), 10);

        _demoSkew(id);
        // Freeze requested but not yet landed: still serving treatment.
        (fee,,) = router.quoteFee(id, 1);
        assertEq(fee, 10);
        _deliverCallback();

        (fee, served, fb) = router.quoteFee(id, 1);
        assertEq(fee, 30);
        assertEq(served, 0);
        assertTrue(fb);
        vm.expectEmit(true, true, false, true, address(router));
        emit FeeExperimentRouter.Routed(id, alice, 1, 0, 30, true);
        vm.prank(alice);
        assertEq(router.executeRoute(id, 1), 30); // no revert after freeze
        (fee,,) = router.quoteFee(id, 0);
        assertEq(fee, 30);
    }

    function test_Router_Validation() public {
        vm.expectRevert(abi.encodeWithSelector(FeeExperimentRouter.NotConfigured.selector, 7));
        router.quoteFee(7, 0);
        uint16[] memory fees = new uint16[](2);
        fees[0] = 30;
        fees[1] = 10;
        router.configure(7, fees);
        vm.expectRevert(abi.encodeWithSelector(FeeExperimentRouter.ArmOutOfRange.selector, 2));
        router.quoteFee(7, 2);
        vm.expectRevert(FeeExperimentRouter.InvalidTiers.selector);
        router.configure(8, new uint16[](1));
        fees[0] = 10_001;
        vm.expectRevert(FeeExperimentRouter.InvalidTiers.selector);
        router.configure(8, fees);
        assertEq(router.tiersOf(7).length, 2);
    }

    // ── 11. callback funds / debt ────────────────────────────────────────────

    function test_GuardDebt_InsufficientThenRecovered() public {
        ExperimentGuardCallback poor =
            new ExperimentGuardCallback(IPayable(payable(BASE_SEPOLIA_PROXY)), address(reactive), address(origin));
        MockCallbackProxy(payable(BASE_SEPOLIA_PROXY)).setDebt(address(poor), 0.05 ether);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.InsufficientFunds.selector, 0.05 ether, 0));
        poor.coverDebt();

        vm.deal(address(this), 1 ether);
        (bool ok,) = address(poor).call{value: 0.06 ether}("");
        assertTrue(ok);
        uint256 before = BASE_SEPOLIA_PROXY.balance;
        poor.coverDebt();
        assertEq(BASE_SEPOLIA_PROXY.balance - before, 0.05 ether);
        assertEq(address(poor).balance, 0.01 ether);
    }

    function test_ReactiveDebt_InsufficientThenRecovered() public {
        MissingHalfReactive poor = new MissingHalfReactive(ORIGIN_CHAIN, DEST_CHAIN, 0, 0);
        sys.setDebt(address(poor), 0.2 ether);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.InsufficientFunds.selector, 0.2 ether, 0));
        poor.coverDebt();
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(poor).call{value: 0.5 ether}("");
        assertTrue(ok);
        poor.coverDebt();
        assertEq(address(poor).balance, 0.3 ether);
    }

    function test_Callback_UnauthorizedSenders() public {
        uint256 id = _open2(20, 2);
        _demoSkew(id);
        bytes memory payload = _patched();
        vm.prank(attacker);
        (bool ok,) = address(guard).call(payload);
        assertFalse(ok);
        address wrong = attacker;
        assembly {
            mstore(add(payload, 36), wrong)
        }
        vm.prank(BASE_SEPOLIA_PROXY);
        (ok,) = address(guard).call(payload);
        assertFalse(ok);
        assertFalse(guard.isFrozen(id));
        vm.expectRevert(ExperimentOrigin.NotGuard.selector);
        origin.applyFreeze(id, 0, 0, 0, 0);
    }

    // ── 12. gas sanity on the hot path ───────────────────────────────────────

    function test_Gas_ReactHotPath() public {
        uint256 id = _open(_weights(8), 160, 2, 0);
        origin.assign(id, 0, address(0x1));
        IReactive.LogRecord memory r = _firstLogFrom(address(origin));
        vm.prank(SYSTEM_ADDR);
        uint256 g = gasleft();
        reactive.react(r);
        uint256 plain = g - gasleft();
        assertLt(plain, 120_000, "non-checkpoint assignment too expensive");

        // Checkpoint evaluation for 8 arms (χ² + packed lookup + event) stays well bounded.
        _roundRobin(id, 8, 19);
        for (uint8 a = 1; a < 7; ++a) {
            _send(id, a, 1);
        }
        origin.assign(id, 7, address(uint160(0xC0FFEE)));
        r = _firstLogFrom(address(origin));
        vm.prank(SYSTEM_ADDR);
        g = gasleft();
        reactive.react(r);
        uint256 cp = g - gasleft();
        assertEq(_total(id), 160);
        (,,,,,,, uint8 j,,,,) = reactive.getTracked(id);
        assertEq(j, 1); // checkpoint 0 was evaluated by the measured call
        assertEq(_status(id), S_MONITORING);
        emit log_named_uint("react gas, plain assignment", plain);
        emit log_named_uint("react gas, 8-arm checkpoint", cp);
        assertLt(cp, 200_000, "checkpoint evaluation too expensive");
    }
}

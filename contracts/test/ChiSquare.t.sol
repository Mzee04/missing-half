// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, console} from "forge-std/Test.sol";
import {ChiSquare} from "../src/ChiSquare.sol";

contract ChiSquareHarness {
    function statisticE6(uint64[] memory counts, uint16[] memory weightsBps) external pure returns (uint256) {
        return ChiSquare.statisticE6(counts, weightsBps);
    }

    function rejects(uint256 chi2e6, uint8 armCount, uint8 sigLevel) external pure returns (bool) {
        return ChiSquare.rejects(chi2e6, armCount, sigLevel);
    }

    function rejectsAtCheckpoint(uint256 chi2e6, uint8 armCount, uint8 sigLevel, uint8 j) external pure returns (bool) {
        return ChiSquare.rejectsAtCheckpoint(chi2e6, armCount, sigLevel, j);
    }

    function expectedCountsOk(uint256 n, uint16[] memory weightsBps) external pure returns (bool) {
        return ChiSquare.expectedCountsOk(n, weightsBps);
    }

    function criticalE6(uint8 df, uint8 sig) external pure returns (uint256) {
        return ChiSquare.criticalE6(df, sig);
    }

    function spendingThresholdE6(uint8 df, uint8 sig, uint8 j) external pure returns (uint256) {
        return ChiSquare.spendingThresholdE6(df, sig, j);
    }

    function gasCritical(uint8 df, uint8 sig) external view returns (uint256 used) {
        uint256 g = gasleft();
        uint256 v = ChiSquare.criticalE6(df, sig);
        used = g - gasleft();
        require(v > 0);
    }

    function gasSpending(uint8 df, uint8 sig, uint8 j) external view returns (uint256 used) {
        uint256 g = gasleft();
        uint256 v = ChiSquare.spendingThresholdE6(df, sig, j);
        used = g - gasleft();
        require(v > 0);
    }
}

contract ChiSquareTest is Test {
    ChiSquareHarness internal h;

    function setUp() public {
        h = new ChiSquareHarness();
    }

    function _two(uint64 a, uint64 b) internal pure returns (uint64[] memory c) {
        c = new uint64[](2);
        c[0] = a;
        c[1] = b;
    }

    function _w(uint16 a, uint16 b) internal pure returns (uint16[] memory w) {
        w = new uint16[](2);
        w[0] = a;
        w[1] = b;
    }

    // ── constant lookups (review item 12) ────────────────────────────────────

    function test_CriticalValues_Df1() public view {
        assertEq(h.criticalE6(1, 0), 3_841_459);
        assertEq(h.criticalE6(1, 1), 6_634_897);
        assertEq(h.criticalE6(1, 2), 10_827_567);
    }

    function test_CriticalValues_MultiDf_AndOutOfRange() public view {
        assertEq(h.criticalE6(2, 2), 13_815_511);
        assertEq(h.criticalE6(7, 2), 24_321_887);
        assertEq(h.criticalE6(0, 0), type(uint256).max);
        assertEq(h.criticalE6(8, 0), type(uint256).max);
        assertEq(h.criticalE6(1, 3), type(uint256).max);
    }

    function test_SpendingThresholds_SpotValues() public view {
        // α_j = 0.001 / 2^(j+1), df = 1
        assertEq(h.spendingThresholdE6(1, 2, 0), 12_115_666);
        assertEq(h.spendingThresholdE6(1, 2, 1), 13_412_148);
        assertEq(h.spendingThresholdE6(1, 0, 0), 5_023_887);
        assertEq(h.spendingThresholdE6(7, 2, 15), 49_878_716);
        assertEq(h.spendingThresholdE6(1, 2, 16), type(uint256).max);
        assertEq(h.spendingThresholdE6(0, 2, 0), type(uint256).max);
        assertEq(h.spendingThresholdE6(8, 2, 0), type(uint256).max);
    }

    function test_SpendingThresholds_StrictlyIncreasingAndAboveNominal() public view {
        for (uint8 sig; sig < 3; ++sig) {
            for (uint8 df = 1; df <= 7; ++df) {
                uint256 prev = h.criticalE6(df, sig);
                for (uint8 j; j < 16; ++j) {
                    uint256 v = h.spendingThresholdE6(df, sig, j);
                    assertGt(v, prev);
                    prev = v;
                }
            }
        }
    }

    /// @dev Solidity tables == generator JSON consumed by the frontend (all 336 + 21 entries).
    function test_Parity_WithFrontendJson() public view {
        string memory json = vm.readFile("web/src/lib/spendingThresholds.json");
        string[3] memory keys = [".p05", ".p01", ".p001"];
        string[3] memory crit = [".critical.p05", ".critical.p01", ".critical.p001"];
        for (uint8 sig; sig < 3; ++sig) {
            uint256[] memory flat = vm.parseJsonUintArray(json, keys[sig]);
            assertEq(flat.length, 112);
            for (uint8 df = 1; df <= 7; ++df) {
                for (uint8 j; j < 16; ++j) {
                    assertEq(h.spendingThresholdE6(df, sig, j), flat[uint256(df - 1) * 16 + j]);
                }
            }
            uint256[] memory c = vm.parseJsonUintArray(json, crit[sig]);
            for (uint8 df = 1; df <= 7; ++df) {
                assertEq(h.criticalE6(df, sig), c[df - 1]);
            }
        }
    }

    function test_Gas_ConstantLookupsAreCheap() public view {
        uint256 worstCrit;
        uint256 worstSpend;
        for (uint8 sig; sig < 3; ++sig) {
            for (uint8 df = 1; df <= 7; ++df) {
                uint256 c = h.gasCritical(df, sig);
                if (c > worstCrit) worstCrit = c;
                uint256 s = h.gasSpending(df, sig, 15);
                if (s > worstSpend) worstSpend = s;
            }
        }
        // No per-call memory table: branch chain + one packed-constant word load.
        assertLt(worstCrit, 600);
        assertLt(worstSpend, 3_000);
    }

    // ── statistic ────────────────────────────────────────────────────────────

    function test_Balanced_50_50_IsZero() public view {
        assertEq(h.statisticE6(_two(50, 50), _w(5_000, 5_000)), 0);
        assertEq(h.statisticE6(_two(500, 500), _w(5_000, 5_000)), 0);
    }

    function test_Balanced_70_30_IsZero() public view {
        assertEq(h.statisticE6(_two(70, 30), _w(7_000, 3_000)), 0);
    }

    function test_FiftyFifty_70_30_N100_Is16() public view {
        assertEq(h.statisticE6(_two(70, 30), _w(5_000, 5_000)), 16_000_000);
        assertTrue(h.rejects(16_000_000, 2, 2));
    }

    function test_FiftyFifty_60_40_N100_Is4() public view {
        uint256 chi = h.statisticE6(_two(60, 40), _w(5_000, 5_000));
        assertEq(chi, 4_000_000);
        assertTrue(h.rejects(chi, 2, 0));
        assertFalse(h.rejects(chi, 2, 1));
        // Sequential: 4.0 is below the j=0 spending threshold 5.024 at α=0.05.
        assertFalse(h.rejectsAtCheckpoint(chi, 2, 0, 0));
    }

    function test_SeventyThirty_Observed_50_50_N100() public view {
        uint256 chi = h.statisticE6(_two(50, 50), _w(7_000, 3_000));
        assertEq(chi, 19_047_619);
        assertTrue(h.rejectsAtCheckpoint(chi, 2, 2, 0));
    }

    function test_AllTrafficToOneArm_N100() public view {
        assertEq(h.statisticE6(_two(100, 0), _w(5_000, 5_000)), 100_000_000);
    }

    function test_ParityVectors_UsedByFrontend() public view {
        assertEq(h.statisticE6(_two(88, 50), _w(5_000, 5_000)), 10_463_768);
        assertEq(h.statisticE6(_two(89, 50), _w(5_000, 5_000)), 10_942_446);
        assertEq(h.statisticE6(_two(18, 2), _w(5_000, 5_000)), 12_800_000);
    }

    function test_DemoVector_18_2_FreezesAtCheckpoint0() public view {
        uint256 chi = h.statisticE6(_two(18, 2), _w(5_000, 5_000));
        assertTrue(h.rejectsAtCheckpoint(chi, 2, 2, 0)); // 12.8 ≥ 12.115666 + slack
        assertFalse(h.rejectsAtCheckpoint(chi, 2, 2, 1)); // would not pass j=1 (13.41)
    }

    function test_RoundingSlack_BoundaryIsConservative() public view {
        uint256 thr = h.spendingThresholdE6(1, 2, 0);
        assertFalse(h.rejectsAtCheckpoint(thr, 2, 2, 0));
        assertFalse(h.rejectsAtCheckpoint(thr + 1, 2, 2, 0));
        assertTrue(h.rejectsAtCheckpoint(thr + 2, 2, 2, 0));
    }

    function test_ThreeArm_Skew_RejectsDf2() public view {
        uint64[] memory c = new uint64[](3);
        uint16[] memory w = new uint16[](3);
        c[0] = 100;
        w[0] = 5_000;
        w[1] = 3_000;
        w[2] = 2_000;
        uint256 chi = h.statisticE6(c, w);
        assertEq(chi, 100_000_000);
        assertTrue(h.rejectsAtCheckpoint(chi, 3, 2, 0));
    }

    function test_ExpectedCountsGuard() public view {
        assertFalse(h.expectedCountsOk(9, _w(5_000, 5_000)));
        assertTrue(h.expectedCountsOk(10, _w(5_000, 5_000)));
        assertFalse(h.expectedCountsOk(16, _w(7_000, 3_000)));
        assertTrue(h.expectedCountsOk(17, _w(7_000, 3_000)));
    }

    function test_RevertInvalidArmCount() public {
        uint64[] memory c = new uint64[](1);
        uint16[] memory w = new uint16[](1);
        c[0] = 1;
        w[0] = 10_000;
        vm.expectRevert(ChiSquare.InvalidArmCount.selector);
        h.statisticE6(c, w);
    }

    function test_RevertWeightSum() public {
        vm.expectRevert(ChiSquare.WeightSumNotDenom.selector);
        h.statisticE6(_two(1, 1), _w(5_000, 4_000));
    }

    function test_RevertZeroWeight() public {
        vm.expectRevert(ChiSquare.ZeroWeight.selector);
        h.statisticE6(_two(1, 1), _w(10_000, 0));
    }

    function test_RevertZeroTotal() public {
        vm.expectRevert(ChiSquare.ZeroTotal.selector);
        h.statisticE6(_two(0, 0), _w(5_000, 5_000));
    }

    function testFuzz_PerfectFitIsZero(uint16 kRaw, uint16 w0Raw) public view {
        uint256 k = bound(kRaw, 1, 100);
        uint16 w0 = uint16(bound(w0Raw, 1, 9_999));
        uint16 w1 = 10_000 - w0;
        assertEq(h.statisticE6(_two(uint64(uint256(w0) * k), uint64(uint256(w1) * k)), _w(w0, w1)), 0);
    }

    // ── seeded Monte Carlo (review item 4) ───────────────────────────────────

    function _popcount(uint256 x) internal pure returns (uint256) {
        unchecked {
            x = x - ((x >> 1) & 0x5555555555555555555555555555555555555555555555555555555555555555);
            x = (x & 0x3333333333333333333333333333333333333333333333333333333333333333)
                + ((x >> 2) & 0x3333333333333333333333333333333333333333333333333333333333333333);
            x = (x + (x >> 4)) & 0x0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f;
            x = (x + (x >> 8)) & 0x00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff;
            return (x * 0x0001000100010001000100010001000100010001000100010001000100010001) >> 240;
        }
    }

    /// @dev `bits` fair coin flips from the seeded stream; returns number of heads (arm 0).
    ///      Each call draws fresh keccak words (`look` is part of the preimage), so no bit is reused.
    function _flips(bytes32 seed, uint256 stream, uint256 look, uint256 bits) internal pure returns (uint256 heads) {
        uint256 word;
        while (bits > 0) {
            uint256 x = uint256(keccak256(abi.encode(seed, stream, look, word)));
            uint256 take = bits >= 256 ? 256 : bits;
            if (take < 256) x &= (uint256(1) << take) - 1;
            heads += _popcount(x);
            bits -= take;
            ++word;
        }
    }

    /// @notice 1,000 seeded healthy 50/50 streams, minSamples 20, 10 checkpoints (N up to 10,240)
    ///         at α = 0.05. The alpha-spending guard stays within α (+3σ); naive repeated
    ///         nominal-α looks at the same checkpoints alarm far more often.
    function test_MonteCarlo_HealthyStreams_FalseAlarmWithinAlpha() public view {
        bytes32 seed = keccak256("missing-half/monte-carlo/v1");
        uint256 streams = 1_000;
        uint256 looks = 10;
        uint16[] memory w = _w(5_000, 5_000);
        uint256 seqAlarms;
        uint256 naiveAlarms;
        for (uint256 s; s < streams; ++s) {
            uint256 heads;
            uint256 n;
            bool seqHit;
            bool naiveHit;
            uint256 target = 20;
            for (uint8 j; j < looks; ++j) {
                heads += _flips(seed, s, j, target - n);
                n = target;
                uint256 chi = ChiSquare.statisticE6(_two(uint64(heads), uint64(n - heads)), w);
                if (!seqHit && ChiSquare.rejectsAtCheckpoint(chi, 2, 0, j)) seqHit = true;
                if (!naiveHit && ChiSquare.rejects(chi, 2, 0)) naiveHit = true;
                target *= 2;
            }
            if (seqHit) ++seqAlarms;
            if (naiveHit) ++naiveAlarms;
        }
        console.log("monte-carlo sequential false alarms /1000:", seqAlarms);
        console.log("monte-carlo naive-peeking false alarms /1000:", naiveAlarms);
        // α·n + 3·sqrt(n·α·(1−α)) = 50 + 20.7
        assertLe(seqAlarms, 70, "sequential false-alarm rate exceeds alpha");
        assertGt(naiveAlarms, seqAlarms * 2, "naive peeking should inflate false alarms");
        assertGt(naiveAlarms, 70, "naive peeking should exceed alpha");
    }
}

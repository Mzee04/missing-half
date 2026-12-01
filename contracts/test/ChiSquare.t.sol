// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {ChiSquare} from "../src/ChiSquare.sol";

contract ChiSquareHarness {
    function statisticE6(uint64[] memory counts, uint16[] memory weightsBps) external pure returns (uint256) {
        return ChiSquare.statisticE6(counts, weightsBps);
    }

    function rejects(uint256 chi2e6, uint8 armCount, uint8 sigLevel) external pure returns (bool) {
        return ChiSquare.rejects(chi2e6, armCount, sigLevel);
    }

    function expectedCountsOk(uint256 n, uint16[] memory weightsBps) external pure returns (bool) {
        return ChiSquare.expectedCountsOk(n, weightsBps);
    }

    function criticalE6(uint8 df, uint8 sig) external pure returns (uint256) {
        return ChiSquare.criticalE6(df, sig);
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

    function test_CriticalValues_Df1() public view {
        assertEq(h.criticalE6(1, 0), 3_841_000);
        assertEq(h.criticalE6(1, 1), 6_635_000);
        assertEq(h.criticalE6(1, 2), 10_828_000);
    }

    function test_CriticalValues_MultiDf() public view {
        assertEq(h.criticalE6(2, 2), 13_816_000);
        assertEq(h.criticalE6(7, 2), 24_322_000);
        assertEq(h.criticalE6(0, 0), type(uint256).max);
    }

    function test_Balanced_50_50_IsZero() public view {
        assertEq(h.statisticE6(_two(50, 50), _w(5_000, 5_000)), 0);
        assertEq(h.statisticE6(_two(500, 500), _w(5_000, 5_000)), 0);
    }

    function test_Balanced_70_30_IsZero() public view {
        assertEq(h.statisticE6(_two(70, 30), _w(7_000, 3_000)), 0);
        assertEq(h.statisticE6(_two(700, 300), _w(7_000, 3_000)), 0);
    }

    function test_FiftyFifty_Observed_70_30_N100_Is16() public view {
        // χ² = (70-30)² / 100 = 16 exactly.
        assertEq(h.statisticE6(_two(70, 30), _w(5_000, 5_000)), 16_000_000);
        assertTrue(h.rejects(16_000_000, 2, 2)); // p < 0.001
    }

    function test_FiftyFifty_Observed_60_40_N100_Is4() public view {
        // χ² = (60-40)² / 100 = 4, which is above p<0.05 (3.841) but below p<0.01 (6.635).
        uint256 chi = h.statisticE6(_two(60, 40), _w(5_000, 5_000));
        assertEq(chi, 4_000_000);
        assertTrue(h.rejects(chi, 2, 0));
        assertFalse(h.rejects(chi, 2, 1));
        assertFalse(h.rejects(chi, 2, 2));
    }

    function test_SeventyThirty_Observed_50_50_N100() public view {
        // χ² = 400/70 + 400/30 = 19.047619… → 19_047_619 after half-up per term.
        uint256 chi = h.statisticE6(_two(50, 50), _w(7_000, 3_000));
        assertEq(chi, 19_047_619);
        assertTrue(h.rejects(chi, 2, 2));
    }

    function test_AllTrafficToOneArm_N100() public view {
        // 50/50 planned, 100/0 observed → χ² = 100 exactly.
        uint256 chi = h.statisticE6(_two(100, 0), _w(5_000, 5_000));
        assertEq(chi, 100_000_000);
        assertTrue(h.rejects(chi, 2, 2));
    }

    function test_MissingHalfCrossing_ExactThreshold() public view {
        // Start 50/50 at N=100, then k extra into arm 0: χ² = k² / (100+k).
        // k=38 → 10.464 < 10.828; k=39 → 10.942 >= 10.828.
        uint256 below = h.statisticE6(_two(88, 50), _w(5_000, 5_000)); // k=38, N=138
        uint256 above = h.statisticE6(_two(89, 50), _w(5_000, 5_000)); // k=39, N=139
        assertFalse(h.rejects(below, 2, 2));
        assertTrue(h.rejects(above, 2, 2));
        assertEq(below, 10_463_768); // 1444/138 * 1e6, half-up of two equal terms
        assertEq(above, 10_942_446); // 1521/139 * 1e6
    }

    function test_ThreeArm_Balanced_IsZero() public view {
        uint64[] memory c = new uint64[](3);
        uint16[] memory w = new uint16[](3);
        c[0] = 50;
        c[1] = 30;
        c[2] = 20;
        w[0] = 5_000;
        w[1] = 3_000;
        w[2] = 2_000;
        assertEq(h.statisticE6(c, w), 0);
    }

    function test_ThreeArm_Skew_RejectsDf2() public view {
        uint64[] memory c = new uint64[](3);
        uint16[] memory w = new uint16[](3);
        // Planned 50/30/20, observed 100/0/0, N=100.
        // χ² = (50)²/50 + (30)²/30 + (20)²/20 = 50+30+20 = 100.
        c[0] = 100;
        c[1] = 0;
        c[2] = 0;
        w[0] = 5_000;
        w[1] = 3_000;
        w[2] = 2_000;
        uint256 chi = h.statisticE6(c, w);
        assertEq(chi, 100_000_000);
        assertTrue(h.rejects(chi, 3, 2)); // df=2 threshold 13.816
    }

    function test_ExpectedCountsGuard() public view {
        uint16[] memory w = _w(5_000, 5_000);
        // E_i = N * 0.5 >= 5  => N >= 10
        assertFalse(h.expectedCountsOk(9, w));
        assertTrue(h.expectedCountsOk(10, w));

        uint16[] memory w7030 = _w(7_000, 3_000);
        // minority E = N * 0.3 >= 5 => N >= 17 (16 * 0.3 = 4.8)
        assertFalse(h.expectedCountsOk(16, w7030));
        assertTrue(h.expectedCountsOk(17, w7030));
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

    function test_RevertZeroTotal() public {
        vm.expectRevert(ChiSquare.ZeroTotal.selector);
        h.statisticE6(_two(0, 0), _w(5_000, 5_000));
    }

    function testFuzz_PerfectFitIsZero(uint16 kRaw, uint16 w0Raw) public view {
        // counts = (w0 * k, w1 * k) are an exact fit for weights (w0, w1).
        uint256 k = bound(kRaw, 1, 100);
        uint16 w0 = uint16(bound(w0Raw, 1, 9_999));
        uint16 w1 = 10_000 - w0;
        uint64 c0 = uint64(uint256(w0) * k);
        uint64 c1 = uint64(uint256(w1) * k);
        assertEq(h.statisticE6(_two(c0, c1), _w(w0, w1)), 0);
    }
}

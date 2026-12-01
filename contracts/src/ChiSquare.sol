// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title Fixed-point Pearson chi-square goodness-of-fit / Sample-Ratio-Mismatch test.
/// @notice All statistics are scaled by 1e6 (CHI_SCALE). Critical values are the
///         standard χ²(k-1) quantiles likewise multiplied by 1e6.
/// @dev χ² = Σ_i (O_i - E_i)² / E_i with E_i = N * w_i / W, W = 10_000 bps.
///      For a 2-arm 50/50 split this reduces exactly to (n0 - n1)² / N.
library ChiSquare {
    uint256 internal constant CHI_SCALE = 1_000_000;
    uint16 internal constant BPS_DENOM = 10_000;
    uint8 internal constant MAX_ARMS = 8;

    /// @notice Minimum expected count per arm (Cochran's rule) scaled as an integer: E_i >= 5.
    uint256 internal constant MIN_EXPECTED = 5;

    error InvalidArmCount();
    error WeightSumNotDenom();
    error ZeroTotal();

    /// @notice χ² critical values * 1e6 for df = 1..7 (k = 2..8 arms) at p < 0.05 / 0.01 / 0.001.
    ///         Index 0 is unused so that table[df][sig] is the threshold for that df.
    ///         sig: 0 => p<0.05, 1 => p<0.01, 2 => p<0.001.
    function criticalE6(uint8 df, uint8 sig) internal pure returns (uint256) {
        // Values are the conventional published χ² quantiles (3 d.p.) * 1e6.
        // df=1:  3.841 /  6.635 / 10.828
        // df=2:  5.991 /  9.210 / 13.816
        // df=3:  7.815 / 11.345 / 16.266
        // df=4:  9.488 / 13.277 / 18.467
        // df=5: 11.070 / 15.086 / 20.515
        // df=6: 12.592 / 16.812 / 22.458
        // df=7: 14.067 / 18.475 / 24.322
        uint256[3][8] memory t;
        t[1] = [uint256(3_841_000), 6_635_000, 10_828_000];
        t[2] = [uint256(5_991_000), 9_210_000, 13_816_000];
        t[3] = [uint256(7_815_000), 11_345_000, 16_266_000];
        t[4] = [uint256(9_488_000), 13_277_000, 18_467_000];
        t[5] = [uint256(11_070_000), 15_086_000, 20_515_000];
        t[6] = [uint256(12_592_000), 16_812_000, 22_458_000];
        t[7] = [uint256(14_067_000), 18_475_000, 24_322_000];
        if (df == 0 || df > 7 || sig > 2) return type(uint256).max;
        return t[df][sig];
    }

    /// @notice Pearson χ² statistic * 1e6 with half-up rounding of each term.
    /// @param counts Observed arm counts (length k, 2 <= k <= 8).
    /// @param weightsBps Planned weights in basis points; must sum to 10_000.
    function statisticE6(uint64[] memory counts, uint16[] memory weightsBps) internal pure returns (uint256 chi2e6) {
        uint256 k = counts.length;
        if (k < 2 || k > MAX_ARMS || k != weightsBps.length) revert InvalidArmCount();

        uint256 n;
        uint256 weightSum;
        for (uint256 i; i < k; ++i) {
            n += counts[i];
            weightSum += weightsBps[i];
        }
        if (weightSum != BPS_DENOM) revert WeightSumNotDenom();
        if (n == 0) revert ZeroTotal();

        uint256 wden = BPS_DENOM;
        for (uint256 i; i < k; ++i) {
            // (O_i - E_i)² / E_i = (O_i * W - N * w_i)² / (W * N * w_i)
            // Then * CHI_SCALE, half-up.
            uint256 wi = weightsBps[i];
            if (wi == 0) continue; // a zero-weight arm must have zero observations; skip term
            uint256 diff = counts[i] * wden;
            uint256 expectedNum = n * wi;
            uint256 absDiff = diff > expectedNum ? diff - expectedNum : expectedNum - diff;
            uint256 numer = CHI_SCALE * absDiff * absDiff;
            uint256 denom = wden * n * wi;
            chi2e6 += (numer + denom / 2) / denom;
        }
    }

    /// @notice True when every arm's expected count E_i = N * w_i / W is at least MIN_EXPECTED.
    function expectedCountsOk(uint256 n, uint16[] memory weightsBps) internal pure returns (bool) {
        uint256 k = weightsBps.length;
        for (uint256 i; i < k; ++i) {
            // E_i >= 5  <=>  N * w_i >= 5 * 10_000
            if (n * uint256(weightsBps[i]) < MIN_EXPECTED * BPS_DENOM) return false;
        }
        return true;
    }

    /// @notice Whether the statistic crosses the critical value for (k-1) degrees of freedom.
    function rejects(uint256 chi2e6, uint8 armCount, uint8 sigLevel) internal pure returns (bool) {
        if (armCount < 2) return false;
        return chi2e6 >= criticalE6(armCount - 1, sigLevel);
    }
}

import { describe, expect, it } from "vitest";
import tables from "./spendingThresholds.json";
import {
  criticalE6,
  expectedCountsOk,
  formatChi,
  gammaQ,
  pValue,
  rejects,
  rejectsAtCheckpoint,
  spendingThresholdE6,
  statisticE6,
} from "./chiSquare";

describe("BigInt χ² parity with contracts/test/ChiSquare.t.sol vectors", () => {
  const w50 = [5000, 5000];
  it.each([
    [[70, 30], w50, 16_000_000n],
    [[60, 40], w50, 4_000_000n],
    [[50, 50], [7000, 3000], 19_047_619n],
    [[100, 0], w50, 100_000_000n],
    [[88, 50], w50, 10_463_768n],
    [[89, 50], w50, 10_942_446n],
    [[18, 2], w50, 12_800_000n],
    [[100, 0, 0], [5000, 3000, 2000], 100_000_000n],
    [[50, 30, 20], [5000, 3000, 2000], 0n],
  ] as const)("χ²(%j | %j) = %s", (counts, weights, expected) => {
    expect(statisticE6([...counts], [...weights])).toBe(expected);
  });

  it("matches the Solidity half-up per-term rounding exactly at large N", () => {
    // Values beyond 2^53 intermediate products are exact with BigInt.
    const c = [123_456_789n, 98_765_432n];
    const n = c[0] + c[1];
    let ref = 0n;
    for (const [i, w] of [5000n, 5000n].entries()) {
      const obs = c[i] * 10_000n;
      const exp = n * w;
      const d = obs > exp ? obs - exp : exp - obs;
      const den = 10_000n * n * w;
      ref += (1_000_000n * d * d + den / 2n) / den;
    }
    expect(statisticE6(c, [5000, 5000])).toBe(ref);
  });

  it("rejects zero weights / bad sums / empty totals like Solidity", () => {
    expect(() => statisticE6([1, 1], [10000, 0])).toThrow();
    expect(() => statisticE6([1, 1], [5000, 4000])).toThrow();
    expect(() => statisticE6([0, 0], [5000, 5000])).toThrow();
    expect(() => statisticE6([1], [10000])).toThrow();
  });

  it("expected-count guard (E_i ≥ 5)", () => {
    expect(expectedCountsOk(9, [5000, 5000])).toBe(false);
    expect(expectedCountsOk(10, [5000, 5000])).toBe(true);
    expect(expectedCountsOk(16, [7000, 3000])).toBe(false);
    expect(expectedCountsOk(17, [7000, 3000])).toBe(true);
  });
});

describe("thresholds", () => {
  it("single-look critical values are the ceil-rounded Solidity constants", () => {
    expect(criticalE6(1, 0)).toBe(3_841_459n);
    expect(criticalE6(1, 2)).toBe(10_827_567n);
    expect(criticalE6(7, 2)).toBe(24_321_887n);
    expect(criticalE6(0, 0)).toBeNull();
  });

  it("spending table spot values match Solidity", () => {
    expect(spendingThresholdE6(1, 2, 0)).toBe(12_115_666n);
    expect(spendingThresholdE6(1, 2, 1)).toBe(13_412_148n);
    expect(spendingThresholdE6(7, 2, 15)).toBe(49_878_716n);
    expect(spendingThresholdE6(1, 2, 16)).toBeNull();
  });

  it("every table entry is the χ²(df) quantile at α/2^(j+1) (p-value check, all 336)", () => {
    const keys = ["p05", "p01", "p001"] as const;
    const alphas = [0.05, 0.01, 0.001];
    keys.forEach((k, s) => {
      expect(tables[k]).toHaveLength(112);
      for (let df = 1; df <= 7; df++) {
        for (let j = 0; j < 16; j++) {
          const x = tables[k][(df - 1) * 16 + j] / 1e6;
          const target = alphas[s] / 2 ** (j + 1);
          const p = pValue(x, df);
          // ceil-rounded at 1e-6 → p is at or just below the target α_j
          expect(p).toBeLessThanOrEqual(target * (1 + 1e-6));
          expect(p).toBeGreaterThan(target * (1 - 1e-4));
        }
      }
    });
  });

  it("decisions include k units of rounding slack", () => {
    const thr = spendingThresholdE6(1, 2, 0)!;
    expect(rejectsAtCheckpoint(thr + 1n, 2, 2, 0)).toBe(false);
    expect(rejectsAtCheckpoint(thr + 2n, 2, 2, 0)).toBe(true);
    expect(rejects(4_000_000n, 2, 0)).toBe(true);
    expect(rejects(4_000_000n, 2, 1)).toBe(false);
    expect(rejectsAtCheckpoint(12_800_000n, 2, 2, 0)).toBe(true);
    expect(rejectsAtCheckpoint(12_800_000n, 2, 2, 1)).toBe(false);
  });
});

describe("multi-arm p-values", () => {
  it.each([
    [3.841459, 1, 0.05],
    [10.827566, 1, 0.001],
    [5.991465, 2, 0.05],
    [13.815511, 2, 0.001],
    [11.070498, 5, 0.05],
    [24.321886, 7, 0.001],
  ])("P(χ²>%f | df=%i) ≈ %f", (x, df, p) => {
    expect(pValue(x, df)).toBeCloseTo(p, 6);
  });

  it("Q(a,0)=1 and is monotone decreasing", () => {
    expect(gammaQ(1, 0)).toBe(1);
    expect(pValue(1, 3)).toBeGreaterThan(pValue(2, 3));
  });

  it("formats χ² exactly", () => {
    expect(formatChi(12_800_000n)).toBe("12.800000");
    expect(formatChi(10_942_446n)).toBe("10.942446");
  });
});

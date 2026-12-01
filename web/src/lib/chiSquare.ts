/** Fixed-point Pearson χ² — same integer algorithm as contracts/src/ChiSquare.sol. */

export const CHI_SCALE = 1_000_000;
export const BPS_DENOM = 10_000;
export const MIN_EXPECTED = 5;

/** Critical values * 1e6, indexed [df][sig] where sig 0/1/2 = p<0.05 / 0.01 / 0.001. */
export const CRITICAL_E6: ReadonlyArray<readonly [number, number, number]> = [
  [Number.POSITIVE_INFINITY, Number.POSITIVE_INFINITY, Number.POSITIVE_INFINITY],
  [3_841_000, 6_635_000, 10_828_000],
  [5_991_000, 9_210_000, 13_816_000],
  [7_815_000, 11_345_000, 16_266_000],
  [9_488_000, 13_277_000, 18_467_000],
  [11_070_000, 15_086_000, 20_515_000],
  [12_592_000, 16_812_000, 22_458_000],
  [14_067_000, 18_475_000, 24_322_000],
];

export function statisticE6(counts: number[], weightsBps: number[]): number {
  const k = counts.length;
  if (k < 2 || k !== weightsBps.length) throw new Error("invalid arm count");
  const n = counts.reduce((a, b) => a + b, 0);
  const weightSum = weightsBps.reduce((a, b) => a + b, 0);
  if (weightSum !== BPS_DENOM) throw new Error("weights must sum to 10000");
  if (n === 0) return 0;

  let chi2e6 = 0;
  for (let i = 0; i < k; i++) {
    const wi = weightsBps[i];
    if (wi === 0) continue;
    const diff = counts[i] * BPS_DENOM;
    const expectedNum = n * wi;
    const absDiff = diff > expectedNum ? diff - expectedNum : expectedNum - diff;
    const numer = CHI_SCALE * absDiff * absDiff;
    const denom = BPS_DENOM * n * wi;
    chi2e6 += Math.floor((numer + Math.floor(denom / 2)) / denom);
  }
  return chi2e6;
}

export function expectedCountsOk(n: number, weightsBps: number[]): boolean {
  return weightsBps.every((w) => n * w >= MIN_EXPECTED * BPS_DENOM);
}

export function rejects(chi2e6: number, armCount: number, sigLevel: number): boolean {
  if (armCount < 2) return false;
  const row = CRITICAL_E6[armCount - 1];
  if (!row) return false;
  return chi2e6 >= row[sigLevel as 0 | 1 | 2];
}

/** Complementary error function (Abramowitz & Stegun 7.1.26). */
function erfc(x: number): number {
  const z = Math.abs(x);
  const t = 1 / (1 + 0.3275911 * z);
  const y =
    t *
    (0.254829592 +
      t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429)))) *
    Math.exp(-z * z);
  return x >= 0 ? y : 2 - y;
}

/** χ²(1) survival function: P(χ² > x) = erfc(√(x / 2)). */
export function pValueDf1(chi2: number): number {
  if (chi2 <= 0) return 1;
  return erfc(Math.sqrt(chi2 / 2));
}

export function formatChi(chi2e6: number): string {
  return (chi2e6 / CHI_SCALE).toFixed(6);
}

export function formatP(p: number): string {
  if (p < 0.0001) return "p < 0.0001";
  if (p < 0.001) return p.toExponential(2);
  return p.toFixed(4);
}

export function sigLabel(sigLevel: number): string {
  return sigLevel === 2 ? "p < 0.001" : sigLevel === 1 ? "p < 0.01" : "p < 0.05";
}

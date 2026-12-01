/**
 * Fixed-point Pearson χ² — the exact integer algorithm of contracts/src/ChiSquare.sol,
 * evaluated with BigInt so results are bit-for-bit identical to Solidity at any N.
 * Thresholds are imported from the same generated table the Solidity library packs.
 */
import tables from "./spendingThresholds.json";

export const CHI_SCALE = 1_000_000n;
export const BPS_DENOM = 10_000n;
export const MIN_EXPECTED = 5n;
export const MAX_ARMS = 8;
export const MAX_CHECKPOINTS = 16;
export const ALPHAS = [0.05, 0.01, 0.001] as const;
const SIG_KEYS = ["p05", "p01", "p001"] as const;

/** Single-look critical value * 1e6 (ceil-rounded), df 1..7. */
export function criticalE6(df: number, sig: number): bigint | null {
  const row = tables.critical[SIG_KEYS[sig]];
  if (!row || df < 1 || df > 7) return null;
  return BigInt(row[df - 1]);
}

/** Alpha-spending threshold * 1e6 at checkpoint j: χ²(df) quantile at α / 2^(j+1). */
export function spendingThresholdE6(df: number, sig: number, j: number): bigint | null {
  const flat = tables[SIG_KEYS[sig]];
  if (!flat || df < 1 || df > 7 || j < 0 || j >= MAX_CHECKPOINTS) return null;
  return BigInt(flat[(df - 1) * MAX_CHECKPOINTS + j]);
}

export function statisticE6(counts: readonly (number | bigint)[], weightsBps: readonly number[]): bigint {
  const k = counts.length;
  if (k < 2 || k > MAX_ARMS || k !== weightsBps.length) throw new Error("invalid arm count");
  let n = 0n;
  let wSum = 0n;
  for (let i = 0; i < k; i++) {
    if (weightsBps[i] === 0) throw new Error("zero weight");
    n += BigInt(counts[i]);
    wSum += BigInt(weightsBps[i]);
  }
  if (wSum !== BPS_DENOM) throw new Error("weights must sum to 10000");
  if (n === 0n) throw new Error("zero total");
  let chi = 0n;
  for (let i = 0; i < k; i++) {
    const wi = BigInt(weightsBps[i]);
    const obs = BigInt(counts[i]) * BPS_DENOM;
    const exp = n * wi;
    const d = obs > exp ? obs - exp : exp - obs;
    const denom = BPS_DENOM * n * wi;
    chi += (CHI_SCALE * d * d + denom / 2n) / denom;
  }
  return chi;
}

export function expectedCountsOk(n: number | bigint, weightsBps: readonly number[]): boolean {
  const N = BigInt(n);
  return weightsBps.every((w) => N * BigInt(w) >= MIN_EXPECTED * BPS_DENOM);
}

/** Single-look decision with k units of rounding slack (matches ChiSquare.rejects). */
export function rejects(chi2e6: bigint, armCount: number, sig: number): boolean {
  const c = criticalE6(armCount - 1, sig);
  return c !== null && chi2e6 >= c + BigInt(armCount);
}

/** Sequential decision at checkpoint j (matches ChiSquare.rejectsAtCheckpoint). */
export function rejectsAtCheckpoint(chi2e6: bigint, armCount: number, sig: number, j: number): boolean {
  const t = spendingThresholdE6(armCount - 1, sig, j);
  return t !== null && chi2e6 >= t + BigInt(armCount);
}

// ── p-values (display only; decisions use the integer thresholds above) ─────

function logGamma(x: number): number {
  const g = 7;
  const c = [
    0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313, -176.61502916214059,
    12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7,
  ];
  if (x < 0.5) return Math.log(Math.PI / Math.sin(Math.PI * x)) - logGamma(1 - x);
  x -= 1;
  let a = c[0];
  const t = x + g + 0.5;
  for (let i = 1; i < g + 2; i++) a += c[i] / (x + i);
  return 0.5 * Math.log(2 * Math.PI) + (x + 0.5) * Math.log(t) - t + Math.log(a);
}

/** Regularized upper incomplete gamma Q(a, x) (Numerical Recipes gser / gcf). */
export function gammaQ(a: number, x: number): number {
  if (x <= 0) return 1;
  const gln = logGamma(a);
  if (x < a + 1) {
    let sum = 1 / a;
    let del = sum;
    let ap = a;
    for (let n = 0; n < 500; n++) {
      ap += 1;
      del *= x / ap;
      sum += del;
      if (Math.abs(del) < Math.abs(sum) * 1e-15) break;
    }
    return Math.max(0, 1 - sum * Math.exp(-x + a * Math.log(x) - gln));
  }
  let b = x + 1 - a;
  let c = 1 / 1e-300;
  let d = 1 / b;
  let h = d;
  for (let i = 1; i < 500; i++) {
    const an = -i * (i - a);
    b += 2;
    d = an * d + b;
    if (Math.abs(d) < 1e-300) d = 1e-300;
    c = b + an / c;
    if (Math.abs(c) < 1e-300) c = 1e-300;
    d = 1 / d;
    const del = d * c;
    h *= del;
    if (Math.abs(del - 1) < 1e-15) break;
  }
  return Math.min(1, Math.exp(-x + a * Math.log(x) - gln) * h);
}

/** χ²(df) survival function P(X > x), any df ≥ 1. */
export function pValue(chi2: number, df: number): number {
  if (chi2 <= 0) return 1;
  return gammaQ(df / 2, chi2 / 2);
}

export function toChi(chi2e6: bigint): number {
  return Number(chi2e6) / 1e6;
}

export function formatChi(chi2e6: bigint | number): string {
  const v = typeof chi2e6 === "bigint" ? chi2e6 : BigInt(Math.round(chi2e6));
  const whole = v / CHI_SCALE;
  const frac = (v % CHI_SCALE).toString().padStart(6, "0");
  return `${whole}.${frac}`;
}

export function formatP(p: number): string {
  if (p < 0.0001) return "p < 0.0001";
  if (p < 0.001) return p.toExponential(2);
  return p.toFixed(4);
}

export function sigLabel(sigLevel: number): string {
  return sigLevel === 2 ? "p < 0.001" : sigLevel === 1 ? "p < 0.01" : "p < 0.05";
}

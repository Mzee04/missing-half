import {
  MAX_CHECKPOINTS,
  expectedCountsOk,
  pValue,
  rejectsAtCheckpoint,
  spendingThresholdE6,
  statisticE6,
  toChi,
} from "./chiSquare";

/** Mirrors MissingHalfReactive's lifecycle, plus the consumer router reacting to the freeze. */
export type Stage = "warmup" | "monitoring" | "detected" | "pending" | "confirmed" | "routed";

export const STAGE_LABEL: Record<Stage, string> = {
  warmup: "Warm-up",
  monitoring: "Monitoring",
  detected: "Mismatch Detected",
  pending: "Callback Pending",
  confirmed: "Freeze Confirmed",
  routed: "Consumer Auto-Routed",
};

export const LIFECYCLE: Stage[] = ["monitoring", "detected", "pending", "confirmed", "routed"];

export type ScenarioId = "healthy-random" | "healthy-70-30" | "missing-half" | "three-arm" | "all-one-arm";

export interface Scenario {
  id: ScenarioId;
  title: string;
  blurb: string;
  weightsBps: number[];
  minSamples: number;
  sigLevel: number;
  fallbackArm: number;
  /** Fee (bps) served by each arm in the FeeExperimentRouter consumer. */
  feeBps: number[];
  /** Arm for the step-th assignment; `rand` is a seeded uniform [0,1) source. */
  armAt: (step: number, rand: () => number) => number;
}

/** Deterministic mulberry32 PRNG — same seed, same stream, every reload. */
export function mulberry32(seed: number): () => number {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function weightedArm(weights: number[], u: number): number {
  let acc = 0;
  const roll = u * 10_000;
  for (let i = 0; i < weights.length; i++) {
    acc += weights[i];
    if (roll < acc) return i;
  }
  return weights.length - 1;
}

export const SCENARIOS: Scenario[] = [
  {
    id: "healthy-random",
    title: "Healthy (seeded random)",
    blurb:
      "Fair 50/50 coin flips from a seeded PRNG — real sampling noise, not a perfect alternation. Checkpoints at 100, 200, 400 … spend α/2, α/4, α/8 …, so noise does not trip the guard.",
    weightsBps: [5000, 5000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    feeBps: [30, 10],
    armAt: (_s, rand) => (rand() < 0.5 ? 0 : 1),
  },
  {
    id: "healthy-70-30",
    title: "Healthy 70 / 30",
    blurb: "A planned uneven split, randomly bucketed at 70/30. Planned skew is not a mismatch.",
    weightsBps: [7000, 3000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    feeBps: [30, 10],
    armAt: (_s, rand) => (rand() < 0.7 ? 0 : 1),
  },
  {
    id: "missing-half",
    title: "Missing Half",
    blurb:
      "100 balanced assignments, then arm 1 goes silent. The guard only tests at checkpoints: N=100 passes, N=200 (150/50, χ²=50) fails → freeze → the router falls back to the 30 bps control tier.",
    weightsBps: [5000, 5000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    feeBps: [30, 10],
    armAt: (step) => (step < 100 ? step % 2 : 0),
  },
  {
    id: "three-arm",
    title: "3 arms · df = 2",
    blurb:
      "Planned 50/30/20. After 120 healthy subjects arm 2 breaks. Multi-arm χ² uses df = k − 1 = 2 and the df=2 spending table.",
    weightsBps: [5000, 3000, 2000],
    minSamples: 120,
    sigLevel: 2,
    fallbackArm: 0,
    feeBps: [30, 20, 10],
    armAt: (step, rand) => (step < 120 ? weightedArm([5000, 3000, 2000], rand()) : rand() < 0.6 ? 0 : 1),
  },
  {
    id: "all-one-arm",
    title: "All traffic, one arm",
    blurb: "Every subject lands in arm 0. Nothing is tested before N = minSamples; the first checkpoint freezes it.",
    weightsBps: [5000, 5000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    feeBps: [30, 10],
    armAt: () => 0,
  },
];

export interface CheckpointResult {
  index: number;
  total: number;
  chi2e6: bigint;
  thresholdE6: bigint;
  rejected: boolean;
  skipped: boolean;
}

export interface SimState {
  scenarioId: ScenarioId;
  seed: number;
  rngState: number;
  counts: number[];
  total: number;
  chi2e6: bigint;
  pValue: number;
  stage: Stage;
  stageAt: number;
  checkpointIndex: number;
  nextCheckpoint: number;
  checkpoints: CheckpointResult[];
  freezeAt: number | null;
  lastArm: number | null;
  history: { total: number; chi2: number }[];
  done: boolean;
}

/** Ticks spent in each post-detection stage, so the lifecycle is visible. */
const STAGE_TICKS = 6;

export function initialState(scenario: Scenario, seed = 20261205): SimState {
  return {
    scenarioId: scenario.id,
    seed,
    rngState: seed,
    counts: scenario.weightsBps.map(() => 0),
    total: 0,
    chi2e6: 0n,
    pValue: 1,
    stage: "warmup",
    stageAt: 0,
    checkpointIndex: 0,
    nextCheckpoint: scenario.minSamples,
    checkpoints: [],
    freezeAt: null,
    lastArm: null,
    history: [{ total: 0, chi2: 0 }],
    done: false,
  };
}

export function step(scenario: Scenario, state: SimState): SimState {
  if (state.done) return state;

  // Post-detection stages advance on a timer (callback in flight → confirmation → consumer).
  if (state.stage === "detected" || state.stage === "pending" || state.stage === "confirmed") {
    const ticks = state.stageAt + 1;
    if (ticks < STAGE_TICKS) return { ...state, stageAt: ticks };
    const next: Stage = state.stage === "detected" ? "pending" : state.stage === "pending" ? "confirmed" : "routed";
    return { ...state, stage: next, stageAt: 0, done: next === "routed" };
  }

  // Seeded RNG: advance by one draw per assignment (state stored as the mulberry32 accumulator).
  let acc = state.rngState;
  const rand = () => {
    const r = mulberry32(acc)();
    acc = (acc + 0x6d2b79f5) >>> 0;
    return r;
  };
  const arm = scenario.armAt(state.total, rand);
  const counts = state.counts.slice();
  counts[arm] += 1;
  const total = state.total + 1;
  const k = counts.length;
  const chi2e6 = statisticE6(counts, scenario.weightsBps);

  let stage: Stage = total >= scenario.minSamples ? "monitoring" : "warmup";
  let { checkpointIndex, nextCheckpoint, freezeAt } = state;
  const checkpoints = state.checkpoints.slice();
  let done = false;

  if (total === nextCheckpoint && checkpointIndex < MAX_CHECKPOINTS) {
    const thr = spendingThresholdE6(k - 1, scenario.sigLevel, checkpointIndex) ?? 0n;
    const skipped = !expectedCountsOk(total, scenario.weightsBps);
    const rejected = !skipped && rejectsAtCheckpoint(chi2e6, k, scenario.sigLevel, checkpointIndex);
    checkpoints.push({ index: checkpointIndex, total, chi2e6, thresholdE6: thr, rejected, skipped });
    if (rejected) {
      stage = "detected";
      freezeAt = total;
    } else {
      checkpointIndex += 1;
      nextCheckpoint *= 2;
      if (checkpointIndex >= MAX_CHECKPOINTS) done = true;
    }
  }

  return {
    ...state,
    rngState: acc,
    counts,
    total,
    chi2e6,
    pValue: pValue(toChi(chi2e6), k - 1),
    stage,
    stageAt: 0,
    checkpointIndex,
    nextCheckpoint,
    checkpoints,
    freezeAt,
    lastArm: arm,
    history: [...state.history, { total, chi2: toChi(chi2e6) }].slice(-600),
    done,
  };
}

/** What the consumer router would charge a treatment user right now. */
export function routedFee(scenario: Scenario, state: SimState, preferredArm: number): { fee: number; arm: number; fallback: boolean } {
  const frozen = state.stage === "confirmed" || state.stage === "routed";
  const arm = frozen ? scenario.fallbackArm : preferredArm;
  return { fee: scenario.feeBps[arm], arm, fallback: frozen };
}

export function runUntil(scenario: Scenario, n: number, seed?: number): SimState {
  let s = initialState(scenario, seed);
  for (let i = 0; i < n && !s.done; i++) s = step(scenario, s);
  return s;
}

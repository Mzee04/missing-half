import {
  expectedCountsOk,
  pValueDf1,
  rejects,
  statisticE6,
} from "./chiSquare";

export type ScenarioId = "healthy-50-50" | "healthy-70-30" | "missing-half" | "all-one-arm";

export interface Scenario {
  id: ScenarioId;
  title: string;
  blurb: string;
  weightsBps: number[];
  minSamples: number;
  sigLevel: number;
  fallbackArm: number;
  armAt: (step: number) => number;
}

export const SCENARIOS: Scenario[] = [
  {
    id: "healthy-50-50",
    title: "Healthy 50 / 50",
    blurb: "A balanced stream. χ² stays at 0 past minSamples — the guard must not fire.",
    weightsBps: [5000, 5000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    armAt: (step) => step % 2,
  },
  {
    id: "healthy-70-30",
    title: "Healthy 70 / 30",
    blurb: "A planned uneven split, observed exactly. Still χ² = 0. Planned skew is not a mismatch.",
    weightsBps: [7000, 3000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    armAt: (step) => (step % 10 < 7 ? 0 : 1),
  },
  {
    id: "missing-half",
    title: "Missing Half",
    blurb: "100 balanced assignments, then arm 1 goes silent. χ² crosses 10.828 at assignment 139.",
    weightsBps: [5000, 5000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    armAt: (step) => (step < 100 ? step % 2 : 0),
  },
  {
    id: "all-one-arm",
    title: "All traffic, one arm",
    blurb: "Every subject lands in arm 0. The minSamples guard holds until N = 100, then χ² = 100.",
    weightsBps: [5000, 5000],
    minSamples: 100,
    sigLevel: 2,
    fallbackArm: 0,
    armAt: () => 0,
  },
];

export interface SimState {
  scenarioId: ScenarioId;
  counts: number[];
  total: number;
  chi2e6: number;
  pValue: number;
  ready: boolean;
  rejected: boolean;
  frozen: boolean;
  freezeAt: number | null;
  lastArm: number | null;
  history: { total: number; chi2e6: number }[];
}

export function initialState(scenario: Scenario): SimState {
  return {
    scenarioId: scenario.id,
    counts: scenario.weightsBps.map(() => 0),
    total: 0,
    chi2e6: 0,
    pValue: 1,
    ready: false,
    rejected: false,
    frozen: false,
    freezeAt: null,
    lastArm: null,
    history: [{ total: 0, chi2e6: 0 }],
  };
}

export function step(scenario: Scenario, state: SimState): SimState {
  if (state.frozen) return state;
  const arm = scenario.armAt(state.total);
  const counts = state.counts.slice();
  counts[arm] += 1;
  const total = state.total + 1;

  const ready = total >= scenario.minSamples && expectedCountsOk(total, scenario.weightsBps);
  let chi2e6 = 0;
  let rejected = false;
  if (ready) {
    chi2e6 = statisticE6(counts, scenario.weightsBps);
    rejected = rejects(chi2e6, counts.length, scenario.sigLevel);
  }

  const frozen = rejected;
  return {
    scenarioId: scenario.id,
    counts,
    total,
    chi2e6,
    pValue: ready ? pValueDf1(chi2e6 / 1_000_000) : 1,
    ready,
    rejected,
    frozen,
    freezeAt: frozen ? total : null,
    lastArm: arm,
    history: [...state.history, { total, chi2e6 }].slice(-240),
  };
}

export function runUntil(scenario: Scenario, n: number): SimState {
  let s = initialState(scenario);
  for (let i = 0; i < n; i++) s = step(scenario, s);
  return s;
}

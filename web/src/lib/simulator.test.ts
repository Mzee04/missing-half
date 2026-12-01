import { describe, expect, it } from "vitest";
import { spendingThresholdE6 } from "./chiSquare";
import { SCENARIOS, initialState, mulberry32, routedFee, runUntil, step } from "./simulator";

const byId = (id: string) => SCENARIOS.find((s) => s.id === id)!;

describe("simulator", () => {
  it("seeded PRNG is deterministic", () => {
    const a = mulberry32(42);
    const b = mulberry32(42);
    expect([a(), a(), a()]).toEqual([b(), b(), b()]);
  });

  it("healthy seeded-random stream stays Monitoring through several checkpoints", () => {
    const s = byId("healthy-random");
    const st = runUntil(s, 3200);
    expect(st.stage).toBe("monitoring");
    expect(st.checkpoints.map((c) => c.total)).toEqual([100, 200, 400, 800, 1600, 3200]);
    expect(st.checkpoints.every((c) => !c.rejected)).toBe(true);
    expect(st.counts[0]).not.toBe(st.counts[1]); // real noise, not alternation
  });

  it("healthy streams across 200 seeds false-alarm well under α", () => {
    const s = byId("healthy-random");
    let alarms = 0;
    for (let seed = 1; seed <= 200; seed++) {
      const st = runUntil(s, 1600, seed);
      if (st.freezeAt !== null) alarms++;
    }
    expect(alarms).toBeLessThanOrEqual(2); // α = 0.001
  });

  it("missing half freezes at checkpoint N=200 (not by peeking) and walks the lifecycle", () => {
    const s = byId("missing-half");
    let st = initialState(s);
    const seen = new Set<string>();
    for (let i = 0; i < 400 && !st.done; i++) {
      st = step(s, st);
      seen.add(st.stage);
    }
    expect(st.freezeAt).toBe(200);
    expect(st.checkpoints[0]).toMatchObject({ total: 100, rejected: false });
    expect(st.checkpoints[1]).toMatchObject({ total: 200, rejected: true, chi2e6: 50_000_000n });
    for (const stage of ["detected", "pending", "confirmed", "routed"]) expect(seen.has(stage)).toBe(true);
    expect(st.stage).toBe("routed");
    expect(routedFee(s, st, 1)).toEqual({ fee: 30, arm: 0, fallback: true });
  });

  it("router serves the preferred arm before freeze", () => {
    const s = byId("missing-half");
    const st = runUntil(s, 150);
    expect(routedFee(s, st, 1)).toEqual({ fee: 10, arm: 1, fallback: false });
  });

  it("three-arm scenario uses df = 2 and eventually freezes", () => {
    const s = byId("three-arm");
    const st = runUntil(s, 2000);
    expect(st.counts).toHaveLength(3);
    expect(st.freezeAt).not.toBeNull();
    expect(st.checkpoints[0].thresholdE6).toBe(spendingThresholdE6(2, 2, 0));
    expect(st.checkpoints[0].rejected).toBe(false);
    expect(st.checkpoints[0].total).toBe(120);
  });

  it("all-in-one-arm freezes exactly at minSamples", () => {
    const st = runUntil(byId("all-one-arm"), 400);
    expect(st.freezeAt).toBe(100);
  });
});

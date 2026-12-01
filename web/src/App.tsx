import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import {
  criticalE6,
  formatChi,
  formatP,
  pValue,
  sigLabel,
  spendingThresholdE6,
  statisticE6 as statisticSafe,
  toChi,
} from "./lib/chiSquare";
import {
  LIFECYCLE,
  SCENARIOS,
  STAGE_LABEL,
  initialState,
  routedFee,
  step,
  type Scenario,
  type SimState,
} from "./lib/simulator";
import { readLive, type LiveAddresses, type LiveSnapshot } from "./lib/live";

interface TestResults {
  result: string;
  generatedAt?: string;
  totals: { passed: number; failed: number; skipped: number };
  suites: { name: string; passed: number; failed: number; skipped: number }[];
  vitest?: { passed: number; failed: number; files: number };
  fuzzRuns: number;
  foundry: string;
  solc: string;
  highlights: string[];
}

interface ContractEntry {
  address: string;
  tx: string;
  explorer?: string;
  txExplorer?: string;
  sourcify?: string;
}

interface ProofStep {
  label: string;
  chain: string;
  tx: string;
  explorer: string;
  note?: string;
}

interface SnapshotExperiment {
  id: number;
  originFrozen: boolean;
  guardFrozen: boolean;
  counts: number[];
  total: number;
  chi2e6: string;
  reactiveStatus: string;
  freezeAttempts?: number;
  routeArm: number;
  quoteFeeBps: number;
  fallbackActive: boolean;
}

interface Deployment {
  status: string;
  note: string;
  originChain: { name: string; chainId: number; explorer: string };
  reactiveChain: { name: string; chainId: number; explorer: string };
  callbackProxy: string;
  systemContract: string;
  contracts: Record<string, ContractEntry>;
  demo?: {
    experiments: number[];
    minSamples: number;
    sigLabel: string;
    feeBps: number[];
    steps: ProofStep[];
    snapshot?: { capturedAt: string; experiments: SnapshotExperiment[] };
  };
}

const ARM_COLORS = ["#e2a136", "#6aa6c9", "#9bc47a", "#c98bd6", "#e07a5f", "#5fc9b6", "#d6c65f", "#8a8fe0"];
const BASESCAN = "https://sepolia.basescan.org";
const REACTSCAN = "https://lasna.reactscan.net";

function shortAddr(addr: string): string {
  if (!addr) return "not deployed";
  return `${addr.slice(0, 8)}…${addr.slice(-6)}`;
}

function shortTx(tx: string): string {
  if (!tx) return "—";
  return `${tx.slice(0, 10)}…${tx.slice(-8)}`;
}

function ExplorerLink({ href, children }: { href?: string; children: ReactNode }) {
  if (!href) return <>{children}</>;
  return (
    <a href={href} target="_blank" rel="noreferrer">
      {children}
    </a>
  );
}

function Gauge({ chi, threshold, frozen }: { chi: number; threshold: number; frozen: boolean }) {
  const max = Math.max(16, threshold * 1.5);
  const t = Math.min(chi / max, 1);
  const angle = Math.PI * (1 - t);
  const cx = 160;
  const cy = 120;
  const r = 96;
  const x = cx + r * Math.cos(angle);
  const y = cy - r * Math.sin(angle);
  const a = Math.PI * (1 - Math.min(threshold / max, 1));
  const color = frozen || chi >= threshold ? "var(--danger)" : chi >= threshold * 0.6 ? "var(--amber)" : "var(--ok)";
  return (
    <svg className="gauge-svg" viewBox="0 0 320 150" role="img" aria-label={`chi-square gauge ${chi.toFixed(3)}`}>
      <path d="M 64 120 A 96 96 0 0 1 256 120" fill="none" stroke="var(--line)" strokeWidth="12" strokeLinecap="round" />
      <line
        x1={cx + (r - 14) * Math.cos(a)}
        y1={cy - (r - 14) * Math.sin(a)}
        x2={cx + (r + 14) * Math.cos(a)}
        y2={cy - (r + 14) * Math.sin(a)}
        stroke="var(--danger)"
        strokeWidth="2"
      />
      <text
        x={cx + (r + 26) * Math.cos(a)}
        y={cy - (r + 26) * Math.sin(a)}
        fill="var(--faint)"
        fontSize="9"
        fontFamily="IBM Plex Mono, monospace"
        textAnchor="middle"
      >
        {threshold.toFixed(2)}
      </text>
      <line x1={cx} y1={cy} x2={x} y2={y} stroke={color} strokeWidth="2.5" strokeLinecap="round" />
      <circle cx={cx} cy={cy} r="5" fill={color} />
      <text x={cx} y={142} textAnchor="middle" fill={color} fontFamily="IBM Plex Mono, monospace" fontSize="16">
        χ² = {chi.toFixed(3)}
      </text>
    </svg>
  );
}

function Spark({
  history,
  checkpoints,
}: {
  history: { total: number; chi2: number }[];
  checkpoints: { total: number; threshold: number; rejected: boolean }[];
}) {
  const w = 480;
  const h = 120;
  const pad = 8;
  const maxX = Math.max(200, ...history.map((p) => p.total), 1);
  const maxY = Math.max(
    20,
    ...history.map((p) => p.chi2),
    ...checkpoints.map((c) => c.threshold * 1.2),
  );
  const toX = (t: number) => pad + (t / maxX) * (w - pad * 2);
  const toY = (v: number) => h - pad - (Math.min(v, maxY) / maxY) * (h - pad * 2);
  const d = history.map((p, i) => `${i === 0 ? "M" : "L"} ${toX(p.total).toFixed(1)} ${toY(p.chi2).toFixed(1)}`).join(" ");
  return (
    <svg className="chart" viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none" aria-label="chi-square over assignments">
      {checkpoints.map((c) => (
        <g key={c.total}>
          <line x1={toX(c.total)} y1={pad} x2={toX(c.total)} y2={h - pad} stroke="var(--line)" strokeDasharray="2 3" />
          <circle cx={toX(c.total)} cy={toY(c.threshold)} r="3" fill={c.rejected ? "var(--danger)" : "var(--ok)"} />
        </g>
      ))}
      <path d={d} fill="none" stroke="var(--amber)" strokeWidth="2" />
    </svg>
  );
}

function Lifecycle({ stage }: { stage: SimState["stage"] }) {
  const idx = LIFECYCLE.indexOf(stage === "warmup" ? "monitoring" : stage);
  return (
    <ol className="lifecycle" aria-label="guard lifecycle">
      {LIFECYCLE.map((s, i) => (
        <li key={s} className={i < idx ? "done" : i === idx ? (s === "monitoring" ? "now ok" : "now") : ""}>
          <span className="dot" />
          {STAGE_LABEL[s]}
        </li>
      ))}
    </ol>
  );
}

function bannerFor(state: SimState, scenario: Scenario): { kind: "wait" | "live" | "fire"; text: string } {
  const k = scenario.weightsBps.length;
  const fee = routedFee(scenario, state, 1);
  switch (state.stage) {
    case "warmup":
      return {
        kind: "wait",
        text: `Warm-up · ${state.total} / ${scenario.minSamples} · nothing is tested before the first checkpoint, so early noise cannot trigger.`,
      };
    case "monitoring": {
      const thr = spendingThresholdE6(k - 1, scenario.sigLevel, state.checkpointIndex);
      return {
        kind: "live",
        text: `Monitoring · next checkpoint N = ${state.nextCheckpoint} (j = ${state.checkpointIndex}, α_j = ${sigAlpha(scenario.sigLevel)}/2^${state.checkpointIndex + 1}) · threshold ${thr ? formatChi(thr) : "—"} · treatment users pay ${fee.fee} bps.`,
      };
    }
    case "detected":
      return {
        kind: "fire",
        text: `MISMATCH DETECTED at checkpoint N = ${state.freezeAt} · χ² = ${formatChi(state.chi2e6)} · ${formatP(state.pValue)} (df ${k - 1}) · reactive status → FreezeRequested.`,
      };
    case "pending":
      return {
        kind: "fire",
        text: "CALLBACK PENDING · SYSTEM.requestCallbackV_1_0 → ExperimentGuardCallback.freezeExperiment on Base Sepolia. Auto-retry after 10 more assignments if it does not land.",
      };
    case "confirmed":
      return {
        kind: "fire",
        text: "FREEZE CONFIRMED · origin emitted ExperimentFrozen; the reactive contract observed it → FreezeConfirmed. New assignments revert.",
      };
    case "routed":
      return {
        kind: "fire",
        text: `CONSUMER AUTO-ROUTED · FeeExperimentRouter.quoteFee(id, 1) now serves arm ${fee.arm} at ${fee.fee} bps (fallback) — no revert, no keeper.`,
      };
  }
}

function sigAlpha(sig: number): string {
  return sig === 2 ? "0.001" : sig === 1 ? "0.01" : "0.05";
}

type LiveState =
  | { kind: "loading" }
  | { kind: "live"; snap: LiveSnapshot }
  | { kind: "fallback"; reason: string };

function useLive(deploy: Deployment | null, deployFailed: boolean) {
  const [live, setLive] = useState<LiveState>({ kind: "loading" });
  const busy = useRef(false);
  const refresh = useCallback(async () => {
    if (!deploy || busy.current) return;
    const c = deploy.contracts;
    const addr: LiveAddresses = {
      origin: c.ExperimentOrigin?.address as `0x${string}`,
      guard: c.ExperimentGuardCallback?.address as `0x${string}`,
      router: c.FeeExperimentRouter?.address as `0x${string}`,
      reactive: c.MissingHalfReactive?.address as `0x${string}`,
    };
    if (!addr.origin || !addr.guard || !addr.router || !addr.reactive) {
      setLive({ kind: "fallback", reason: "deployment.json has no complete address set" });
      return;
    }
    busy.current = true;
    try {
      const timeout = new Promise<never>((_, rej) => setTimeout(() => rej(new Error("RPC timeout after 15 s")), 15_000));
      const snap = await Promise.race([readLive(addr, deploy.demo?.experiments ?? [1]), timeout]);
      setLive({ kind: "live", snap });
    } catch (e) {
      setLive({ kind: "fallback", reason: e instanceof Error ? e.message.split("\n")[0] : String(e) });
    } finally {
      busy.current = false;
    }
  }, [deploy]);

  useEffect(() => {
    if (deployFailed) {
      setLive({ kind: "fallback", reason: "deployment.json unavailable" });
      return;
    }
    if (!deploy) return;
    void refresh();
    const id = window.setInterval(() => void refresh(), 30_000);
    return () => window.clearInterval(id);
  }, [deploy, deployFailed, refresh]);

  return { live, refresh };
}

function statusClass(s: string): string {
  return s === "FreezeConfirmed" ? "bad" : s === "FreezeRequested" ? "warn" : s === "Monitoring" ? "ok" : "";
}

function LiveMonitor({
  deploy,
  live,
  onRefresh,
}: {
  deploy: Deployment | null;
  live: LiveState;
  onRefresh: () => void;
}) {
  const c = deploy?.contracts;
  const links = c ? (
    <dl className="kv live-links">
      <dt>ExperimentOrigin</dt>
      <dd>
        <ExplorerLink href={c.ExperimentOrigin?.explorer}>{shortAddr(c.ExperimentOrigin?.address ?? "")}</ExplorerLink>
      </dd>
      <dt>Guard callback</dt>
      <dd>
        <ExplorerLink href={c.ExperimentGuardCallback?.explorer}>
          {shortAddr(c.ExperimentGuardCallback?.address ?? "")}
        </ExplorerLink>
      </dd>
      <dt>Fee router</dt>
      <dd>
        <ExplorerLink href={c.FeeExperimentRouter?.explorer}>{shortAddr(c.FeeExperimentRouter?.address ?? "")}</ExplorerLink>
      </dd>
      <dt>Reactive (Lasna)</dt>
      <dd>
        <ExplorerLink href={c.MissingHalfReactive?.explorer}>{shortAddr(c.MissingHalfReactive?.address ?? "")}</ExplorerLink>
      </dd>
    </dl>
  ) : null;

  let rows: SnapshotExperiment[] = [];
  let source = "";
  if (live.kind === "live") {
    source = `live · Base Sepolia block ${live.snap.baseBlock.toString()}${live.snap.lasnaBlock !== null ? ` · Lasna block ${live.snap.lasnaBlock.toString()}` : ""} · ${new Date(live.snap.fetchedAt).toLocaleTimeString()}`;
    rows = live.snap.experiments.map((e) => ({
      id: e.id,
      originFrozen: e.origin.frozen,
      guardFrozen: e.guardFrozen,
      counts: e.origin.counts,
      total: e.origin.total,
      chi2e6: (e.origin.total > 0 ? chiOf(e.origin.counts, e.origin.weightsBps) : 0n).toString(),
      reactiveStatus: e.reactive?.status ?? "unreadable",
      freezeAttempts: e.reactive?.freezeAttempts,
      routeArm: e.route.arm,
      quoteFeeBps: e.quote?.feeBps ?? NaN,
      fallbackActive: e.quote?.fallbackActive ?? e.route.frozen,
    }));
  } else if (live.kind === "fallback" && deploy?.demo?.snapshot) {
    source = `snapshot from deployment.json (${deploy.demo.snapshot.capturedAt}) · live read failed: ${live.reason}`;
    rows = deploy.demo.snapshot.experiments;
  } else if (live.kind === "fallback") {
    source = `live read failed: ${live.reason}`;
  }

  return (
    <div className="live-shell">
      <div className="live-head">
        <span className={`status-pill ${live.kind === "live" ? "" : "pending"}`}>
          {live.kind === "loading" ? "reading chain…" : live.kind === "live" ? "LIVE RPC" : "FALLBACK"}
        </span>
        <span className="live-source" data-testid="live-source">
          {live.kind === "loading" ? "Querying sepolia.base.org and lasna-rpc.rnk.dev…" : source}
        </span>
        <button type="button" onClick={onRefresh} disabled={live.kind === "loading"}>
          Refresh
        </button>
      </div>
      {live.kind === "live" && live.snap.errors.length > 0 ? (
        <p className="sim-blurb">Partial read: {live.snap.errors.join(" · ")}</p>
      ) : null}
      {rows.length > 0 ? (
        <table className="vals live-table" data-testid="live-table">
          <thead>
            <tr>
              <th>Exp</th>
              <th>Counts</th>
              <th>χ²</th>
              <th>Reactive status</th>
              <th>origin / guard frozen</th>
              <th>route(id, 1)</th>
              <th>quoteFee(id, 1)</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.id}>
                <td>#{r.id}</td>
                <td>{r.counts.join(" / ")} (N={r.total})</td>
                <td>{formatChi(BigInt(r.chi2e6))}</td>
                <td className={statusClass(r.reactiveStatus)}>
                  {r.reactiveStatus}
                  {r.freezeAttempts ? ` · ${r.freezeAttempts} attempt${r.freezeAttempts > 1 ? "s" : ""}` : ""}
                </td>
                <td>
                  {String(r.originFrozen)} / {String(r.guardFrozen)}
                </td>
                <td>arm {r.routeArm}</td>
                <td className={r.fallbackActive ? "bad" : "ok"}>
                  {Number.isNaN(r.quoteFeeBps) ? "—" : `${r.quoteFeeBps} bps`}
                  {r.fallbackActive ? " · fallback" : " · preferred"}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      ) : live.kind === "loading" ? null : (
        <p className="sim-blurb">No experiment data available.</p>
      )}
      {links}
    </div>
  );
}

function chiOf(counts: number[], weights: number[]): bigint {
  try {
    return statisticSafe(counts, weights);
  } catch {
    return 0n;
  }
}


export default function App() {
  const [scenario, setScenario] = useState<Scenario>(SCENARIOS[2]);
  const [state, setState] = useState<SimState>(() => initialState(SCENARIOS[2]));
  const [playing, setPlaying] = useState(false);
  const [speed, setSpeed] = useState(12);
  const [seed, setSeed] = useState(20261205);
  const [tests, setTests] = useState<TestResults | null>(null);
  const [deploy, setDeploy] = useState<Deployment | null>(null);
  const [deployFailed, setDeployFailed] = useState(false);
  const { live, refresh } = useLive(deploy, deployFailed);

  useEffect(() => {
    void fetch("/test-results.json")
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((d: TestResults) => setTests(d))
      .catch(() => setTests(null));
    void fetch("/deployment.json")
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((d: Deployment) => setDeploy(d))
      .catch(() => setDeployFailed(true));
  }, []);

  useEffect(() => {
    if (!playing) return;
    const id = window.setInterval(() => setState((s) => step(scenario, s)), Math.max(16, 1000 / speed));
    return () => window.clearInterval(id);
  }, [playing, speed, scenario]);

  // Side effect lives in an effect, not inside the state updater.
  useEffect(() => {
    if (state.done) setPlaying(false);
  }, [state.done]);

  const switchScenario = (s: Scenario) => {
    setPlaying(false);
    setScenario(s);
    setState(initialState(s, seed));
  };

  const reset = (newSeed = seed) => {
    setPlaying(false);
    setState(initialState(scenario, newSeed));
  };

  const reseed = () => {
    const next = (Math.random() * 2 ** 31) >>> 0;
    setSeed(next);
    reset(next);
  };

  const stepOnce = () => setState((s) => step(scenario, s));

  const k = scenario.weightsBps.length;
  const banner = bannerFor(state, scenario);
  const frozen = state.stage === "confirmed" || state.stage === "routed";
  const fired = state.stage !== "warmup" && state.stage !== "monitoring";
  const currentThreshold = useMemo(() => {
    const j = fired ? Math.max(0, state.checkpoints.length - 1) : state.checkpointIndex;
    const t = spendingThresholdE6(k - 1, scenario.sigLevel, Math.min(j, 15));
    return t ? toChi(t) : 0;
  }, [fired, state.checkpoints.length, state.checkpointIndex, k, scenario.sigLevel]);
  const fee = routedFee(scenario, state, 1);
  const testsLine = tests
    ? `Foundry ${tests.totals.passed}/${tests.totals.passed + tests.totals.failed}${tests.vitest ? ` · Vitest ${tests.vitest.passed}/${tests.vitest.passed + tests.vitest.failed}` : ""}`
    : "tests: loading";

  return (
    <div className="page">
      <header className="mast">
        <div>
          <p className="eyebrow">Reactive Omni Buildathon · Set It and Forget It</p>
          <h1>
            Missing <em>Half</em>
          </h1>
          <p className="lede">
            An on-chain Sample-Ratio-Mismatch guard for A/B experiments. Authorized reporters log one assignment per
            unique subject; a Reactive contract on Lasna runs a sequential χ² test at geometric checkpoints with alpha
            spending, and when a cohort goes missing it freezes the experiment cross-chain — and a fee router falls back
            to the safe tier on its own. No bots, no cron, no keepers.
          </p>
        </div>
        <div className="meta">
          <strong>Due Sat 5 Dec 2026, 9:00 PM WAT</strong>
          Origin / destination: Base Sepolia (84532)
          <br />
          Reactive: Lasna (5318007)
          <br />
          {testsLine}
          <br />
          {deploy?.status === "live-verified" ? "Live testnet loop verified" : deploy ? deploy.status : "deployment: loading"}
        </div>
      </header>

      <section className="section" aria-labelledby="live-title">
        <h2 id="live-title">Live on-chain monitor</h2>
        <p className="sub">
          Read straight from public RPCs with <code>viem</code> — origin, guard and router on Base Sepolia, the reactive
          contract on Lasna. If an RPC is unreachable the panel falls back to the snapshot in{" "}
          <code>deployment.json</code>.
        </p>
        <LiveMonitor deploy={deploy} live={live} onRefresh={() => void refresh()} />
      </section>

      <section className="section" aria-labelledby="arch-title">
        <h2 id="arch-title">Cross-chain loop</h2>
        <p className="sub">
          <code>AbstractReactive.react(LogRecord)</code> on Lasna calls <code>SYSTEM.requestCallbackV_1_0</code>;{" "}
          <code>AbstractCallback</code> on the destination authenticates with <code>onlyServiceProvider</code> and{" "}
          <code>onlyCallbackSender</code>; the origin's <code>ExperimentFrozen</code> log flows back to confirm.
        </p>
        <div className="arch arch-4">
          <article className={`arch-node ${state.lastArm !== null ? "active" : ""}`}>
            <p className="kicker">Origin · 84532</p>
            <h3>ExperimentOrigin</h3>
            <p>Owner opens splits; reporter-only, one-per-subject Assignment(id, arm, subject, sequence).</p>
          </article>
          <div className="arch-arrow">
            <span>→</span>log
          </div>
          <article className={`arch-node ${state.lastArm !== null ? "active" : ""} ${fired ? "fired" : ""}`}>
            <p className="kicker">Reactive Lasna · 5318007</p>
            <h3>MissingHalfReactive</h3>
            <p>Dedupes by sequence, tests at N = m·2^j, Monitoring → FreezeRequested → FreezeConfirmed, bounded retry.</p>
          </article>
          <div className="arch-arrow">
            <span>→</span>callback
          </div>
          <article className={`arch-node ${frozen ? "fired" : ""}`}>
            <p className="kicker">Destination · 84532</p>
            <h3>ExperimentGuardCallback</h3>
            <p>Idempotent freeze; asks the origin to emit ExperimentFrozen (re-emitted on retry).</p>
          </article>
          <div className="arch-arrow">
            <span>→</span>route
          </div>
          <article className={`arch-node ${state.stage === "routed" ? "fired" : ""}`}>
            <p className="kicker">Consumer · 84532</p>
            <h3>FeeExperimentRouter</h3>
            <p>30 bps control vs 10 bps treatment; after freeze every quote serves the 30 bps fallback.</p>
          </article>
        </div>
      </section>

      <section className="section" aria-labelledby="sim-title">
        <h2 id="sim-title">Simulator</h2>
        <p className="sub">
          The exact BigInt χ² and spending table the contracts use. A healthy random stream holds; a broken cohort is
          caught at the next checkpoint and the lifecycle plays out through to the consumer.
        </p>
        <div className="sim-shell">
          <div className="sim-tabs" role="tablist">
            {SCENARIOS.map((s) => (
              <button
                key={s.id}
                type="button"
                role="tab"
                className={s.id === scenario.id ? "on" : ""}
                aria-selected={s.id === scenario.id}
                onClick={() => switchScenario(s)}
              >
                {s.title}
              </button>
            ))}
          </div>
          <div className="sim-body">
            <p className="sim-blurb">{scenario.blurb}</p>
            <div className="controls">
              <button type="button" className="primary" onClick={() => setPlaying((p) => !p)} disabled={state.done}>
                {playing ? "Pause" : "Play stream"}
              </button>
              <button type="button" onClick={stepOnce} disabled={state.done}>
                Step
              </button>
              <button type="button" onClick={() => reset()}>
                Reset
              </button>
              <button type="button" onClick={reseed} title="New random seed">
                Seed {seed}
              </button>
              <label>
                Speed
                <input type="range" min={2} max={60} value={speed} onChange={(e) => setSpeed(Number(e.target.value))} />
              </label>
            </div>

            <Lifecycle stage={state.stage} />

            <div className="metrics">
              <div className="metric">
                <div className="lbl">Assignments N</div>
                <div className="val">{state.total}</div>
                <div className="hint">
                  next checkpoint {fired ? "—" : state.nextCheckpoint} · j = {state.checkpointIndex}
                </div>
              </div>
              <div className="metric">
                <div className="lbl">χ² × 1e6</div>
                <div className={`val ${fired ? "bad" : "ok"}`}>{state.chi2e6.toLocaleString()}</div>
                <div className="hint">{formatChi(state.chi2e6)}</div>
              </div>
              <div className="metric">
                <div className="lbl">p-value (df {k - 1})</div>
                <div className={`val ${fired ? "bad" : ""}`}>{state.total ? formatP(state.pValue) : "—"}</div>
                <div className="hint">family-wise {sigLabel(scenario.sigLevel)}</div>
              </div>
              <div className="metric">
                <div className="lbl">Router quote (arm 1)</div>
                <div className={`val ${fee.fallback ? "bad" : "ok"}`}>{fee.fee} bps</div>
                <div className="hint">{fee.fallback ? `fallback arm ${fee.arm}` : "preferred arm served"}</div>
              </div>
            </div>

            <div className="viz">
              <div className="bars">
                <h3>Cohort counts vs planned weight</h3>
                {scenario.weightsBps.map((w, i) => {
                  const expected = w / 10_000;
                  const maxN = Math.max(state.total, 1);
                  return (
                    <div className="bar-row" key={i}>
                      <header>
                        <span>
                          Arm {i} · {scenario.feeBps[i]} bps{i === scenario.fallbackArm ? " · fallback" : ""}
                        </span>
                        <span>
                          {state.counts[i]} / {state.total} · planned {(expected * 100).toFixed(0)}%
                        </span>
                      </header>
                      <div className="track">
                        <div
                          className="fill"
                          style={{
                            width: `${(state.counts[i] / maxN) * 100}%`,
                            background: ARM_COLORS[i],
                            opacity: state.lastArm === i ? 1 : 0.85,
                          }}
                        />
                        <div className="expect" style={{ left: `${expected * 100}%` }} title="expected share" />
                      </div>
                    </div>
                  );
                })}
                <h3 style={{ marginTop: 18 }}>Checkpoints</h3>
                <ul className="cp-log" data-testid="checkpoints">
                  {state.checkpoints.length === 0 ? <li>none yet — first at N = {scenario.minSamples}</li> : null}
                  {state.checkpoints.map((c) => (
                    <li key={c.index} className={c.rejected ? "bad" : "ok"}>
                      j={c.index} · N={c.total} · χ² {formatChi(c.chi2e6)} {c.rejected ? "≥" : "<"} {formatChi(c.thresholdE6)}
                      {c.skipped ? " · skipped (E_i < 5)" : c.rejected ? " · REJECT" : " · pass"}
                    </li>
                  ))}
                </ul>
              </div>
              <div>
                <div className="gauge-wrap">
                  <h3>χ² vs current checkpoint threshold</h3>
                  <Gauge chi={toChi(state.chi2e6)} threshold={currentThreshold} frozen={fired} />
                </div>
                <div className="chart-wrap">
                  <h3>χ² over the stream · dots are checkpoint thresholds</h3>
                  <Spark
                    history={state.history}
                    checkpoints={state.checkpoints.map((c) => ({
                      total: c.total,
                      threshold: toChi(c.thresholdE6),
                      rejected: c.rejected,
                    }))}
                  />
                </div>
              </div>
            </div>

            <div className={`banner ${banner.kind}`}>{banner.text}</div>
          </div>
        </div>
      </section>

      <section className="section" aria-labelledby="math-title">
        <h2 id="math-title">The test, on-chain</h2>
        <p className="sub">
          Pearson goodness-of-fit with half-up rounding, identical in Solidity and here (BigInt). Tested only at
          checkpoints N = minSamples · 2^j, j = 0…15, each spending α_j = α / 2^(j+1). The union bound keeps the
          family-wise false-alarm rate below α however long a healthy experiment runs (asymptotic χ², E_i ≥ 5).
        </p>
        <div className="math">
          <pre className="formula">{`E_i   =  N · w_i / 10_000
χ²    =  Σ (O_i · W − N · w_i)² / (W · N · w_i)        df = k − 1
term  =  (1e6 · d² + den/2) / den     (half-up, ≤ ½ unit error each)

checkpoint j at N = m · 2^j,   α_j = α / 2^(j+1),   Σ α_j < α
reject  ⇔  chi2e6 ≥ ceil(χ²_{df}(1 − α_j) · 1e6) + k

demo (m = 20, 50/50, α = 0.001):
  N=20  counts 18/2   χ² = 12.800000  ≥ 12.115666 + 2  → freeze`}</pre>
          <table className="vals">
            <thead>
              <tr>
                <th>df</th>
                <th>single look p&lt;0.001</th>
                <th>j=0</th>
                <th>j=1</th>
                <th>j=2</th>
                <th>j=15</th>
              </tr>
            </thead>
            <tbody>
              {[1, 2, 3, 4, 5, 6, 7].map((df) => (
                <tr key={df}>
                  <td>{df}</td>
                  <td>{formatChi(criticalE6(df, 2)!)}</td>
                  {[0, 1, 2, 15].map((j) => (
                    <td key={j}>{formatChi(spendingThresholdE6(df, 2, j)!)}</td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="sim-blurb" style={{ marginTop: 12 }}>
          Check: P(χ²₁ &gt; 12.115666) = {pValue(12.115666, 1).toExponential(3)} = 0.001 / 2.
        </p>
      </section>

      <section className="section" aria-labelledby="status-title">
        <h2 id="status-title">Tests and deployment</h2>
        <p className="sub">Testnets only (Base Sepolia + Lasna). Every deploy script refuses any other chain id.</p>
        <div className="grid-2">
          <article className="card">
            <h3>Tests</h3>
            {tests ? (
              <>
                <p>
                  <span className="status-pill">
                    Foundry {tests.totals.passed} passed · {tests.totals.failed} failed
                  </span>{" "}
                  {tests.vitest ? (
                    <span className="status-pill">
                      Vitest {tests.vitest.passed} passed · {tests.vitest.failed} failed
                    </span>
                  ) : null}
                </p>
                <dl className="kv" style={{ marginTop: 14 }}>
                  <dt>Suites</dt>
                  <dd>{tests.suites.map((s) => `${s.name} ${s.passed}/${s.passed + s.failed}`).join(" · ")}</dd>
                  <dt>Fuzz runs</dt>
                  <dd>{tests.fuzzRuns} per fuzz test</dd>
                  <dt>Tooling</dt>
                  <dd>
                    Foundry {tests.foundry} · solc {tests.solc}
                  </dd>
                </dl>
                <ul className="highlights" style={{ marginTop: 14 }}>
                  {tests.highlights.map((h) => (
                    <li key={h}>{h}</li>
                  ))}
                </ul>
              </>
            ) : (
              <p>test-results.json unavailable.</p>
            )}
          </article>
          <article className="card">
            <h3>Testnet proof</h3>
            {deploy ? (
              <>
                <p>
                  <span className={`status-pill ${deploy.status === "live-verified" ? "" : "pending"}`}>
                    {deploy.status}
                  </span>
                </p>
                <p className="sim-blurb" style={{ marginTop: 12 }}>
                  {deploy.note}
                </p>
                <dl className="kv">
                  {Object.entries(deploy.contracts).map(([name, ce]) => (
                    <FragmentKV key={name} name={name} ce={ce} />
                  ))}
                  {deploy.demo?.steps.map((s) => (
                    <FragmentStep key={s.tx + s.label} s={s} />
                  ))}
                </dl>
              </>
            ) : deployFailed ? (
              <p>deployment.json unavailable.</p>
            ) : (
              <p>Loading deployment.json…</p>
            )}
          </article>
        </div>
      </section>

      <footer className="colophon">
        <span>Missing Half · MIT · reactive-lib-omni v0.1.0</span>
        <span>
          <a href={BASESCAN} target="_blank" rel="noreferrer">
            Basescan
          </a>{" "}
          ·{" "}
          <a href={REACTSCAN} target="_blank" rel="noreferrer">
            Reactscan
          </a>{" "}
          · github.com/Mzee04/missing-half
        </span>
      </footer>
    </div>
  );
}

function FragmentKV({ name, ce }: { name: string; ce: ContractEntry }) {
  return (
    <>
      <dt>{name}</dt>
      <dd>
        <ExplorerLink href={ce.explorer}>{shortAddr(ce.address)}</ExplorerLink>
        {ce.sourcify ? ` · Sourcify ${ce.sourcify}` : ""}
      </dd>
    </>
  );
}

function FragmentStep({ s }: { s: ProofStep }) {
  return (
    <>
      <dt>{s.label}</dt>
      <dd>
        <ExplorerLink href={s.explorer}>{shortTx(s.tx)}</ExplorerLink>
        {` · ${s.chain}${s.note ? ` · ${s.note}` : ""}`}
      </dd>
    </>
  );
}

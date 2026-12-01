import { useEffect, useMemo, useState, type ReactNode } from "react";
import { CRITICAL_E6, formatChi, formatP, sigLabel } from "./lib/chiSquare";
import {
  SCENARIOS,
  initialState,
  step,
  type Scenario,
  type SimState,
} from "./lib/simulator";

interface TestResults {
  result: string;
  totals: { passed: number; failed: number; skipped: number };
  suites: { name: string; passed: number; failed: number; skipped: number }[];
  fuzzRuns: number;
  foundry: string;
  solc: string;
  highlights: string[];
}

interface Deployment {
  status: string;
  note: string;
  originChain: { name: string; chainId: number; explorer: string };
  reactiveChain: { name: string; chainId: number; explorer: string };
  callbackProxy: string;
  systemContract: string;
  contracts: Record<string, { address: string; tx: string; explorer?: string; txExplorer?: string }>;
  demo?: {
    experimentId: number;
    minSamples: number;
    sigLabel: string;
    openExplorer?: string;
    lasnaTrackedExplorer?: string;
    reactCrossingExplorer?: string;
    callbackExplorer?: string;
    crossing?: { total: number; counts: number[]; chi2: number; chi2e6: number };
    onChainReads?: { "origin.isFrozen": boolean; "guard.isFrozen": boolean; chi2e6: number; total: number };
    frozenAt?: string;
  };
}

function shortAddr(addr: string): string {
  if (!addr) return "not deployed yet";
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

function Gauge({ chi2e6, frozen }: { chi2e6: number; frozen: boolean }) {
  const chi = chi2e6 / 1_000_000;
  const max = 16;
  const t = Math.min(chi / max, 1);
  const angle = Math.PI * (1 - t);
  const cx = 160;
  const cy = 120;
  const r = 96;
  const x = cx + r * Math.cos(angle);
  const y = cy - r * Math.sin(angle);
  const marks = [
    { v: 3.841, label: "0.05" },
    { v: 6.635, label: "0.01" },
    { v: 10.828, label: "0.001" },
  ];
  const color = frozen || chi >= 10.828 ? "var(--danger)" : chi >= 6.635 ? "var(--amber)" : chi >= 3.841 ? "var(--warn)" : "var(--ok)";

  return (
    <svg className="gauge-svg" viewBox="0 0 320 150" role="img" aria-label={`chi-square gauge ${chi.toFixed(3)}`}>
      <path d="M 64 120 A 96 96 0 0 1 256 120" fill="none" stroke="var(--line)" strokeWidth="12" strokeLinecap="round" />
      {marks.map((m) => {
        const a = Math.PI * (1 - Math.min(m.v / max, 1));
        const x1 = cx + (r - 14) * Math.cos(a);
        const y1 = cy - (r - 14) * Math.sin(a);
        const x2 = cx + (r + 14) * Math.cos(a);
        const y2 = cy - (r + 14) * Math.sin(a);
        const lx = cx + (r + 26) * Math.cos(a);
        const ly = cy - (r + 26) * Math.sin(a);
        return (
          <g key={m.label}>
            <line x1={x1} y1={y1} x2={x2} y2={y2} stroke="var(--muted)" strokeWidth="1.5" />
            <text x={lx} y={ly} fill="var(--faint)" fontSize="9" fontFamily="IBM Plex Mono, monospace" textAnchor="middle">
              {m.label}
            </text>
          </g>
        );
      })}
      <line x1={cx} y1={cy} x2={x} y2={y} stroke={color} strokeWidth="2.5" strokeLinecap="round" />
      <circle cx={cx} cy={cy} r="5" fill={color} />
      <text x={cx} y={142} textAnchor="middle" fill={color} fontFamily="IBM Plex Mono, monospace" fontSize="16">
        χ² = {chi.toFixed(3)}
      </text>
    </svg>
  );
}

function Spark({ history, threshold }: { history: { total: number; chi2e6: number }[]; threshold: number }) {
  const w = 480;
  const h = 120;
  const pad = 8;
  const maxX = Math.max(160, ...history.map((p) => p.total), 1);
  const maxY = Math.max(threshold * 1.4, ...history.map((p) => p.chi2e6 / 1_000_000), 1);
  const toX = (t: number) => pad + (t / maxX) * (w - pad * 2);
  const toY = (v: number) => h - pad - (v / maxY) * (h - pad * 2);
  const d = history
    .map((p, i) => `${i === 0 ? "M" : "L"} ${toX(p.total).toFixed(1)} ${toY(p.chi2e6 / 1_000_000).toFixed(1)}`)
    .join(" ");
  const yTh = toY(threshold);
  return (
    <svg className="chart" viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none" aria-label="chi-square over assignments">
      <line x1={pad} y1={yTh} x2={w - pad} y2={yTh} stroke="var(--danger)" strokeDasharray="4 3" strokeWidth="1" />
      <path d={d} fill="none" stroke="var(--amber)" strokeWidth="2" />
    </svg>
  );
}

function bannerFor(state: SimState, scenario: Scenario): { kind: "wait" | "live" | "fire"; text: string } {
  if (state.frozen && state.freezeAt !== null) {
    return {
      kind: "fire",
      text: `CALLBACK FIRED at assignment #${state.freezeAt}  ·  χ² = ${formatChi(state.chi2e6)}  ·  ${formatP(state.pValue)}  ·  ExperimentGuardCallback froze the experiment and armed fallback arm ${scenario.fallbackArm}.`,
    };
  }
  if (!state.ready) {
    return {
      kind: "wait",
      text: `minSamples guard  ·  ${state.total} / ${scenario.minSamples} assignments  ·  statistic withheld so early noise cannot false-trigger.`,
    };
  }
  return {
    kind: "live",
    text: `Experiment live  ·  χ² = ${formatChi(state.chi2e6)}  ·  ${formatP(state.pValue)}  ·  below the ${sigLabel(scenario.sigLevel)} threshold of ${(CRITICAL_E6[scenario.weightsBps.length - 1][scenario.sigLevel] / 1_000_000).toFixed(3)}.`,
  };
}

export default function App() {
  const [scenario, setScenario] = useState<Scenario>(SCENARIOS[2]);
  const [state, setState] = useState<SimState>(() => initialState(SCENARIOS[2]));
  const [playing, setPlaying] = useState(false);
  const [speed, setSpeed] = useState(8);
  const [tests, setTests] = useState<TestResults | null>(null);
  const [deploy, setDeploy] = useState<Deployment | null>(null);

  useEffect(() => {
    void fetch("/test-results.json")
      .then((r) => r.json())
      .then((d: TestResults) => setTests(d))
      .catch(() => setTests(null));
    void fetch("/deployment.json")
      .then((r) => r.json())
      .then((d: Deployment) => setDeploy(d))
      .catch(() => setDeploy(null));
  }, []);

  useEffect(() => {
    if (!playing) return;
    const id = window.setInterval(() => {
      setState((s) => {
        const next = step(scenario, s);
        if (next.frozen) setPlaying(false);
        return next;
      });
    }, Math.max(30, 1000 / speed));
    return () => window.clearInterval(id);
  }, [playing, speed, scenario]);

  const switchScenario = (s: Scenario) => {
    setPlaying(false);
    setScenario(s);
    setState(initialState(s));
  };

  const reset = () => {
    setPlaying(false);
    setState(initialState(scenario));
  };

  const stepOnce = () => setState((s) => step(scenario, s));

  const totalWeight = scenario.weightsBps.reduce((a, b) => a + b, 0);
  const banner = bannerFor(state, scenario);
  const archStage = state.frozen ? 2 : state.lastArm !== null ? 1 : 0;

  const threshold = useMemo(
    () => CRITICAL_E6[scenario.weightsBps.length - 1][scenario.sigLevel] / 1_000_000,
    [scenario],
  );

  return (
    <div className="page">
      <header className="mast">
        <div>
          <p className="eyebrow">Reactive Omni Buildathon  ·  Set It and Forget It</p>
          <h1>
            Missing <em>Half</em>
          </h1>
          <p className="lede">
            An on-chain Sample-Ratio-Mismatch and A/B experiment guard. Protocols register a split;
            a Reactive contract computes an exact Pearson χ² statistic as assignments arrive, and the
            instant a cohort goes missing the experiment freezes itself — no bots, no cron, no keepers.
          </p>
        </div>
        <div className="meta">
          <strong>Due Sat 5 Dec 2026, 9:00 PM WAT</strong>
          Origin / destination: Base Sepolia (84532)
          <br />
          Reactive: Lasna (5318007)
          <br />
          Foundry: 30 / 30 tests passing
          <br />
          Live testnet loop verified
        </div>
      </header>

      <section className="section" aria-labelledby="arch-title">
        <h2 id="arch-title">Cross-chain loop</h2>
        <p className="sub">
          Official Omni pattern: <code>AbstractReactive.react(LogRecord)</code> on Lasna calls{" "}
          <code>SYSTEM.requestCallbackV_1_0</code>, and <code>AbstractCallback</code> on the destination
          authenticates with both <code>onlyServiceProvider</code> and <code>onlyCallbackSender</code>.
        </p>
        <div className="arch">
          <article className={`arch-node ${archStage >= 0 ? "active" : ""}`}>
            <p className="kicker">Origin chain  ·  84532</p>
            <h3>ExperimentOrigin</h3>
            <p>Registers the planned split and emits Assignment(experimentId, arm, subject) as each user is bucketed.</p>
            <div className="addr">
              <ExplorerLink href={deploy?.contracts.ExperimentOrigin.explorer}>
                {shortAddr(deploy?.contracts.ExperimentOrigin.address ?? "")}
              </ExplorerLink>
            </div>
          </article>
          <div className="arch-arrow">
            <span>→</span>
            log
          </div>
          <article className={`arch-node ${archStage >= 1 ? "active" : ""} ${state.frozen ? "fired" : ""}`}>
            <p className="kicker">Reactive Lasna  ·  5318007</p>
            <h3>MissingHalfReactive</h3>
            <p>
              <code>react()</code> keeps running counts, computes χ² × 1e6, and requests a callback the
              moment the statistic crosses the configured critical value.
            </p>
            <div className="addr">
              <ExplorerLink href={deploy?.contracts.MissingHalfReactive.explorer}>
                {shortAddr(deploy?.contracts.MissingHalfReactive.address ?? "")}
              </ExplorerLink>
            </div>
          </article>
          <div className="arch-arrow">
            <span>→</span>
            callback
          </div>
          <article className={`arch-node ${state.frozen ? "fired" : ""}`}>
            <p className="kicker">Destination  ·  84532</p>
            <h3>ExperimentGuardCallback</h3>
            <p>One-shot freeze. <code>route()</code> returns the fallback arm; the origin rejects further assignments.</p>
            <div className="addr">
              <ExplorerLink href={deploy?.contracts.ExperimentGuardCallback.explorer}>
                {shortAddr(deploy?.contracts.ExperimentGuardCallback.address ?? "")}
              </ExplorerLink>
            </div>
          </article>
        </div>
      </section>

      <section className="section" aria-labelledby="sim-title">
        <h2 id="sim-title">Live simulator</h2>
        <p className="sub">
          Same integer χ² the contracts use. Watch a healthy stream hold the line, then break a cohort and
          see the exact assignment where the Reactive callback fires.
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
              <button type="button" className="primary" onClick={() => setPlaying((p) => !p)} disabled={state.frozen}>
                {playing ? "Pause" : "Play stream"}
              </button>
              <button type="button" onClick={stepOnce} disabled={state.frozen}>
                Step
              </button>
              <button type="button" onClick={reset}>
                Reset
              </button>
              <label>
                Speed
                <input
                  type="range"
                  min={2}
                  max={24}
                  value={speed}
                  onChange={(e) => setSpeed(Number(e.target.value))}
                />
              </label>
            </div>

            <div className="metrics">
              <div className="metric">
                <div className="lbl">Assignments N</div>
                <div className="val">{state.total}</div>
                <div className="hint">minSamples {scenario.minSamples}</div>
              </div>
              <div className="metric">
                <div className="lbl">χ² × 1e6</div>
                <div className={`val ${state.frozen ? "bad" : state.ready ? "ok" : ""}`}>
                  {state.ready ? state.chi2e6.toLocaleString() : "—"}
                </div>
                <div className="hint">{state.ready ? formatChi(state.chi2e6) : "guarded"}</div>
              </div>
              <div className="metric">
                <div className="lbl">p-value (1 df)</div>
                <div className={`val ${state.frozen ? "bad" : ""}`}>{state.ready ? formatP(state.pValue) : "—"}</div>
                <div className="hint">threshold {sigLabel(scenario.sigLevel)}</div>
              </div>
              <div className="metric">
                <div className="lbl">Status</div>
                <div className={`val ${state.frozen ? "bad" : "ok"}`}>{state.frozen ? "FROZEN" : "LIVE"}</div>
                <div className="hint">{state.frozen ? `callback @ #${state.freezeAt}` : "awaiting mismatch"}</div>
              </div>
            </div>

            <div className="viz">
              <div className="bars">
                <h3>Cohort counts vs planned weight</h3>
                {scenario.weightsBps.map((w, i) => {
                  const expected = w / totalWeight;
                  const maxN = Math.max(state.total, 1);
                  return (
                    <div className="bar-row" key={i}>
                      <header>
                        <span>
                          Arm {i} {i === 0 ? "· control" : "· treatment"}
                        </span>
                        <span>
                          {state.counts[i]} / {state.total}  ·  planned {(expected * 100).toFixed(0)}%
                        </span>
                      </header>
                      <div className="track">
                        <div
                          className="fill"
                          style={{
                            width: `${(state.counts[i] / maxN) * 100}%`,
                            background: i === 0 ? "var(--arm0)" : "var(--arm1)",
                            opacity: state.lastArm === i ? 1 : 0.85,
                          }}
                        />
                        <div className="expect" style={{ left: `${expected * 100}%` }} title="expected share" />
                      </div>
                    </div>
                  );
                })}
              </div>
              <div>
                <div className="gauge-wrap">
                  <h3>Significance gauge  ·  marks at 3.841 / 6.635 / 10.828</h3>
                  <Gauge chi2e6={state.chi2e6} frozen={state.frozen} />
                </div>
                <div className="chart-wrap">
                  <h3>χ² over the stream  ·  dashed line is p &lt; 0.001</h3>
                  <Spark history={state.history} threshold={threshold} />
                </div>
              </div>
            </div>

            <div className={`banner ${banner.kind}`}>{banner.text}</div>
          </div>
        </div>
      </section>

      <section className="section" aria-labelledby="math-title">
        <h2 id="math-title">The statistic, on-chain</h2>
        <p className="sub">
          Pearson goodness-of-fit with half-up rounding, identical in Solidity and in this dashboard.
          For a 2-arm 50/50 split it reduces exactly to (n₀ − n₁)² / N.
        </p>
        <div className="math">
          <pre className="formula">{`E_i  =  N · w_i / 10_000
χ²   =  Σ  (O_i − E_i)² / E_i
     =  Σ  (O_i · W − N · w_i)² / (W · N · w_i)

chi2e6 += (1e6 * absDiff² + denom/2) / denom

Guards:  N ≥ minSamples    and    E_i ≥ 5  (Cochran)

Missing-half crossing, 50/50 after a 100-sample warmup:
  k=38  N=138  (88, 50)  χ² = 10.463768   below 10.828
  k=39  N=139  (89, 50)  χ² = 10.942446   callback fires`}</pre>
          <table className="vals">
            <thead>
              <tr>
                <th>df</th>
                <th>p &lt; 0.05</th>
                <th>p &lt; 0.01</th>
                <th>p &lt; 0.001</th>
              </tr>
            </thead>
            <tbody>
              {CRITICAL_E6.slice(1).map((row, i) => (
                <tr key={i}>
                  <td>{i + 1}</td>
                  <td>{(row[0] / 1_000_000).toFixed(3)}</td>
                  <td>{(row[1] / 1_000_000).toFixed(3)}</td>
                  <td>{(row[2] / 1_000_000).toFixed(3)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="section" aria-labelledby="status-title">
        <h2 id="status-title">Tests and deployment</h2>
        <p className="sub">
          Local verification is complete, and the Lasna + Base Sepolia loop is live. This repo never broadcasts mainnet transactions.
        </p>
        <div className="grid-2">
          <article className="card">
            <h3>Foundry</h3>
            {tests ? (
              <>
                <p>
                  <span className="status-pill">{tests.totals.passed} passed · {tests.totals.failed} failed</span>
                </p>
                <dl className="kv" style={{ marginTop: 14 }}>
                  <dt>Suites</dt>
                  <dd>
                    {tests.suites.map((s) => `${s.name} ${s.passed}/${s.passed + s.failed}`).join("  ·  ")}
                  </dd>
                  <dt>Fuzz runs</dt>
                  <dd>{tests.fuzzRuns} per fuzz test</dd>
                  <dt>Tooling</dt>
                  <dd>
                    Foundry {tests.foundry}  ·  solc {tests.solc}
                  </dd>
                </dl>
                <ul className="highlights" style={{ marginTop: 14 }}>
                  {tests.highlights.map((h) => (
                    <li key={h}>{h}</li>
                  ))}
                </ul>
              </>
            ) : (
              <p>Loading test-results.json…</p>
            )}
          </article>
          <article className="card">
            <h3>Testnet</h3>
            {deploy ? (
              <>
                <p>
                  <span className={`status-pill ${deploy.status === "local-verified" ? "pending" : ""}`}>
                    {deploy.status}
                  </span>
                </p>
                <p className="sim-blurb" style={{ marginTop: 12 }}>
                  {deploy.note}
                </p>
                <dl className="kv">
                  <dt>Origin</dt>
                  <dd>
                    {deploy.originChain.name} ({deploy.originChain.chainId})
                  </dd>
                  <dt>Reactive</dt>
                  <dd>
                    {deploy.reactiveChain.name} ({deploy.reactiveChain.chainId})
                  </dd>
                  <dt>SYSTEM</dt>
                  <dd>{deploy.systemContract}</dd>
                  <dt>Callback proxy</dt>
                  <dd>{deploy.callbackProxy}</dd>
                  <dt>ExperimentOrigin</dt>
                  <dd>
                    <ExplorerLink href={deploy.contracts.ExperimentOrigin.explorer}>
                      {deploy.contracts.ExperimentOrigin.address || "—"}
                    </ExplorerLink>
                  </dd>
                  <dt>MissingHalfReactive</dt>
                  <dd>
                    <ExplorerLink href={deploy.contracts.MissingHalfReactive.explorer}>
                      {deploy.contracts.MissingHalfReactive.address || "—"}
                    </ExplorerLink>
                  </dd>
                  <dt>Guard callback</dt>
                  <dd>
                    <ExplorerLink href={deploy.contracts.ExperimentGuardCallback.explorer}>
                      {deploy.contracts.ExperimentGuardCallback.address || "—"}
                    </ExplorerLink>
                  </dd>
                  {deploy.demo ? (
                    <>
                      <dt>Open experiment</dt>
                      <dd>
                        <ExplorerLink href={deploy.demo.openExplorer}>
                          {shortTx(deploy.demo.openExplorer?.split("/tx/")[1] ?? "")}
                        </ExplorerLink>
                        {" "}· minSamples {deploy.demo.minSamples} · {deploy.demo.sigLabel}
                      </dd>
                      <dt>Lasna react() freeze</dt>
                      <dd>
                        <ExplorerLink href={deploy.demo.reactCrossingExplorer}>
                          {shortTx(deploy.demo.reactCrossingExplorer?.split("/tx/")[1] ?? "")}
                        </ExplorerLink>
                        {deploy.demo.crossing
                          ? `  ·  N=${deploy.demo.crossing.total}  χ²=${deploy.demo.crossing.chi2}`
                          : ""}
                      </dd>
                      <dt>Destination callback</dt>
                      <dd>
                        <ExplorerLink href={deploy.demo.callbackExplorer}>
                          {shortTx(deploy.demo.callbackExplorer?.split("/tx/")[1] ?? "")}
                        </ExplorerLink>
                        {deploy.demo.onChainReads?.["guard.isFrozen"] ? "  ·  frozen == true" : ""}
                      </dd>
                    </>
                  ) : null}
                </dl>
              </>
            ) : (
              <p>Loading deployment.json…</p>
            )}
          </article>
        </div>
      </section>

      <footer className="colophon">
        <span>Missing Half  ·  MIT  ·  reactive-lib-omni v0.1.0</span>
        <span>
          Official docs: dev.reactive.network  ·  DoraHacks: reactive-omni-buildathon
        </span>
      </footer>
    </div>
  );
}

# Missing Half

**On-chain Sample-Ratio-Mismatch (SRM) guard for A/B experiments, built on Reactive Network Omni.**

A protocol registers an experiment split on an origin chain: 50/50, 70/30, or up to 8 arms. Authorized reporters log one `Assignment` per unique subject. A Reactive contract on Lasna subscribes to those logs and keeps cohort counts. It runs a **sequential** Pearson χ² test at geometric checkpoints with alpha spending. When a cohort goes missing, it fires a cross-chain callback that freezes the experiment, and the origin's own `ExperimentFrozen` log confirms the freeze back on Lasna. After that, a consumer contract (a fee-tier router) serves the safe fallback arm without any action from anyone.

No off-chain bots, no cron jobs, no keepers.

**Live demo:** [https://missing-half.vercel.app](https://missing-half.vercel.app). It includes a live on-chain monitor that reads the contracts below over public RPCs.  
**Source:** [https://github.com/Mzee04/missing-half](https://github.com/Mzee04/missing-half)

Built for the [Reactive Omni Buildathon](https://dorahacks.io/hackathon/reactive-omni-buildathon), track **Set It and Forget It**. Deadline: **Sat 5 Dec 2026, 9:00 PM WAT** (20:00 UTC).

---

## Live testnet deployment, v2 (1 Dec 2026, ~9:00 PM WAT)

All four contracts are **Sourcify `exact_match`** (creation + runtime).

| Contract | Chain | Address | Deploy tx | Sourcify |
| --- | --- | --- | --- | --- |
| `ExperimentOrigin` | Base Sepolia (84532) | [`0x95A0cE1D6AbE0152e47Dd1887be2A4d4C8B41876`](https://sepolia.basescan.org/address/0x95A0cE1D6AbE0152e47Dd1887be2A4d4C8B41876) | [`0x100c2de0…8bdbfd`](https://sepolia.basescan.org/tx/0x100c2de03799dddd0da7e6bbe1a629e217457a20c9c193e26c88bbc2898bdbfd) | [exact_match](https://sourcify.dev/server/v2/contract/84532/0x95A0cE1D6AbE0152e47Dd1887be2A4d4C8B41876) |
| `MissingHalfReactive` | Lasna (5318007) | [`0x7E3B53b04A577EF734e1C7d05232db63C23b4CAc`](https://lasna.reactscan.net/address/0x7E3B53b04A577EF734e1C7d05232db63C23b4CAc) | [`0xc67e8ce3…998e8a`](https://lasna.reactscan.net/tx/0xc67e8ce314a47d7fa4bceee8a05f27b042ac5a097c9d0afca7bfc19d75998e8a) | [exact_match](https://sourcify.dev/server/v2/contract/5318007/0x7E3B53b04A577EF734e1C7d05232db63C23b4CAc) |
| `ExperimentGuardCallback` | Base Sepolia (84532) | [`0xe43EA190381873A074EBB58bA80319F396a97b44`](https://sepolia.basescan.org/address/0xe43EA190381873A074EBB58bA80319F396a97b44) | [`0xd83ff859…b69620`](https://sepolia.basescan.org/tx/0xd83ff859f4f3c9c13cc6d480f1dd855347bc99962d99a40ddf8f6e45c1b69620) | [exact_match](https://sourcify.dev/server/v2/contract/84532/0xe43EA190381873A074EBB58bA80319F396a97b44) |
| `FeeExperimentRouter` | Base Sepolia (84532) | [`0xFf5919b0C31E21C17Db0e2A62aB31F2adaD7D576`](https://sepolia.basescan.org/address/0xFf5919b0C31E21C17Db0e2A62aB31F2adaD7D576) | [`0x9b71b464…b949f3`](https://sepolia.basescan.org/tx/0x9b71b464abfaa0dec8c723765fbb7c0f8ca7ab823023554eb3a4bccec8b949f3) | [exact_match](https://sourcify.dev/server/v2/contract/84532/0xFf5919b0C31E21C17Db0e2A62aB31F2adaD7D576) |

Wiring transactions: [`setGuard`](https://sepolia.basescan.org/tx/0xcd6afadb6bc7e0f0a216687250192dc965fc7ac3b042793a4bf31eb7d8796405), [`setDestination`](https://lasna.reactscan.net/tx/0xc7efbe093ed46ae569eb68fc5ae2f98a15b65fff064e7318e66adcd909965175), and [`watch()`](https://lasna.reactscan.net/tx/0x0195f9d10b91908b6b264242801bd94dd6df730065f5be5c5d4e2e79c410722d), which makes three subscriptions. Callback proxy: `0x476F44b11F5C942c58f4c8E3d0300E5710743585`.

### Full-loop proof (experiment #1: 50/50, `minSamples = 20`, family-wise `p < 0.001`, fallback arm 0 = 30 bps)

| # | Step | Tx |
| --- | --- | --- |
| 1 | Open experiments #1 and #2 (`openExperiment`) | [`0xa60b91ac…58f588`](https://sepolia.basescan.org/tx/0xa60b91ac4fd9ce43e509eaa886a85a87daeab8f3cc0a16a02d92c4cffe58f588) · [`0xf2aab7b3…cfecfa`](https://sepolia.basescan.org/tx/0xf2aab7b31d3cd78e22e61b02496f6057528c793a79d4edf1bdcd7d8273cfecfa) |
| 2 | Router fee tiers `configure(1, [30, 10])` | [`0xe5ef7df7…71a8dd`](https://sepolia.basescan.org/tx/0xe5ef7df78fa9467250eaa22129644be049c5dedcf1cc9030e361816d9471a8dd) |
| 3 | Lasna `ExperimentTracked` for #1 | [`0x7e764a38…c75dfa`](https://lasna.reactscan.net/tx/0x7e764a38f18147a27b174abe5df8a8ae75a0ff47afa07703abd2493638c75dfa) |
| 4 | Authorize a separate reporter wallet, `setReporter(0x7b1a…FaE3, true)`. A non-reporter `assign()` eth_call reverts with `NotReporter()` (`0xe5ce9c09`) | [`0x6275b143…845843`](https://sepolia.basescan.org/tx/0x6275b143f3b40baffbd3931c9f1f7dc3c528246922d2ec730057f0154b845843) |
| 5 | **Before freeze:** `executeRoute(1, 1)` emits `Routed(served arm 1, 10 bps, fallback = false)` | [`0x009de5e9…361594`](https://sepolia.basescan.org/tx/0x009de5e9441ee6fe0791f46ffb9cfa23335c5f7da248e37d94830744c0361594) |
| 6 | Reporter `assignBatch` sends 20 unique subjects to #1, ending at 18/2 | [`0xdd3341a8…d77c7b`](https://sepolia.basescan.org/tx/0xdd3341a8793b3a0b11b80863ab00d810a883dacd0ab59a8e616c8e423cd77c7b) |
| 7 | Reporter `assignBatch` sends 20 unique subjects to #2, ending at 10/10 (healthy control) | [`0xbd11c0ad…b8dff3`](https://sepolia.basescan.org/tx/0xbd11c0ad34a152678748795c08d5b74c9ff1036752dc1922bd90d690eab8dff3) |
| 8 | Lasna `react()`, checkpoint j=0 at N=20: χ² = 12.800000 ≥ 12.115666 + 2 → `MissingHalfDetected` + `FreezeRequested` (attempt 1) | [`0x58f2a1b3…a178d3`](https://lasna.reactscan.net/tx/0x58f2a1b355b261ce90f4ddd466b1ccc7a4822a86c4f1e04202e271130ba178d3) |
| 9 | Destination callback `freezeExperiment` on the guard, then `origin.applyFreeze`, which emits `ExperimentFrozen` | [`0x3ba70132…d30f12`](https://sepolia.basescan.org/tx/0x3ba70132f259e9eb3ee100efc6f37d269b01216d5e546fc7e605cc9b9ad30f12) |
| 10 | Lasna observes `ExperimentFrozen` → **`FreezeConfirmed`** | [`0x7c578581…bcd31e`](https://lasna.reactscan.net/tx/0x7c578581a36a9128e1cd0f781259090d86f0e8991482bcd53750add1cebcd31e) |
| 11 | Lasna tests #2 at checkpoint j=0: χ² = 0, so it stays `Monitoring` | [`0x62306151…b4a744`](https://lasna.reactscan.net/tx/0x62306151b19a047dc57a57a4357a0553be058d87d7ce349aaf14444b7bb4a744) |
| 12 | **After freeze:** `executeRoute(1, 1)` emits `Routed(served arm 0, 30 bps, fallback = true)` without reverting | [`0xeef4605c…f2b907`](https://sepolia.basescan.org/tx/0xeef4605c7a9f3d633d2e57d23ec46c99ae52cbfd4c3caf0645440dc670f2b907) |

On-chain reads after the loop:

- `origin.isFrozen(1)` and `guard.isFrozen(1)` both return `true`.
- `reactive.getTracked(1)` returns status `3` (FreezeConfirmed), counts `[18, 2]`, `lastChi2e6 = 12_800_000`, and 1 freeze attempt.
- `quoteFee(1, 1)` returns `(30, 0, true)`, the fallback. Before the freeze it returned `(10, 1, false)`.
- Experiment #2 remains `Monitoring` with next checkpoint N = 40, and `quoteFee(2, 1)` returns `(10, 1, false)`.

Every address, transaction and snapshot is in [`deployments/testnet.json`](deployments/testnet.json). The v1 deployment, which used naive per-assignment peeking, is superseded and listed there under `previousDeployment`.

---

## Why this belongs on Reactive

Any dashboard can compute χ². What an SRM guard adds is that the experiment **stops itself** when a cohort goes silent, on-chain, using the inverted-control loop Reactive is built for:

```
Origin   ExperimentOrigin.assign*()  ── reporter-only, unique subject, sequence n
           │  Assignment(id, arm, subject, sequence)
           ▼
Lasna    MissingHalfReactive.react()             ← SYSTEM delivers the log
           │  dedupe by sequence · count · test only at N = m·2^j
           │  Monitoring ──reject──▶ FreezeRequested
           ▼
         SYSTEM.requestCallbackV_1_0(freezeExperiment)
           ▼
Dest     ExperimentGuardCallback.freezeExperiment()   (idempotent)
           │  origin.applyFreeze() ─▶ ExperimentFrozen
           ▼
Lasna    react(ExperimentFrozen) ─▶ FreezeConfirmed
           ▼
Consumer FeeExperimentRouter.quoteFee() → guard.route() → fallback tier, no revert
```

### Callback lifecycle and recovery (three states)

| State | Entered when | Leaves when |
| --- | --- | --- |
| `Monitoring` | `ExperimentOpened` passes validation | a checkpoint rejects |
| `FreezeRequested` | a checkpoint rejects and the callback is requested (attempt 1) | the origin's `ExperimentFrozen` log arrives |
| `FreezeConfirmed` | `ExperimentFrozen` was observed for this experiment | terminal state |

- **Bounded auto-retry.** If assignments keep arriving while the experiment is `FreezeRequested`, the freeze has not landed, because a frozen origin rejects new assignments. After `retryCooldown` further assignments (10 by default), the contract re-requests the callback. It does this at most `MAX_FREEZE_ATTEMPTS = 3` times.
- **Manual reconciliation.** The owner can call `retryFreeze(id)`. If no destination was set when detection happened, the freeze is deferred and can be retried after `setDestination`.
- **Idempotent guard.** A repeated callback changes no state. It emits `FreezeReaffirmed` and asks the origin to re-emit `ExperimentFrozen` with the originally stored values, so a retry still produces a confirmation.
- **Funding.** Unpaid debt stops execution. Both contracts are payable and expose `coverDebt()`, and the tests cover the path from `InsufficientFunds` to funding to `coverDebt`.

### Consumer: `FeeExperimentRouter`

This is a concrete integration: a fee-tier A/B test with arm 0 at 30 bps (control and fallback) and arm 1 at 10 bps (treatment). `quoteFee(id, preferredArm)` asks `guard.route()`. Before a freeze it serves the caller's arm. After a freeze it serves the fallback arm and sets `fallbackActive = true`. `executeRoute` emits an auditable `Routed(...)` event and never reverts because of a freeze. The protocol needs no admin action and no pause switch.

---

## Official Omni patterns (verified)

Current docs at [dev.reactive.network](https://dev.reactive.network/) — **not** the legacy ReactVM / Kopli / `rvmIdOnly` surface.

| Piece | Official value |
| --- | --- |
| Base class (reactive) | `AbstractReactive` / `IReactive.react(LogRecord calldata)` with `onlySystem` |
| Base class (callback) | `AbstractCallback(callbackProxy_, callbackSender_)` |
| Auth | **Both** `onlyServiceProvider` (callback proxy) **and** `onlyCallbackSender(reactive_)` |
| System contract | `0x8888888888888888888888888888888888888888` on Lasna and mainnet |
| Subscribe | `SYSTEM.subscribe(chainId, contract, topic0..3)` with `REACTIVE_IGNORE` wildcards |
| Callback | `SYSTEM.requestCallbackV_1_0(CallbackConfiguration_V_1_0{chainId, recipient, gasLimit, payload})` |
| Payload | First argument is `address(0)` — the network overwrites it with the reactive address |
| Library | `Reactive-Network/reactive-lib-omni` **v0.1.0** (`3ade0dc`) |
| Solidity | `0.8.29` |

Legacy names (`ISubscriptionService` still exists as the subscribe/unsubscribe surface on `ISystemContract`; the old `Callback` event on `IReactive` is **deprecated** and is not used here). Kopli is not on the current official origins/destinations list; the official testnet is **Lasna**.

A contract cannot be both reactive and callback. Deploy reactive first, then the callback (which bakes the reactive address in immutably), then `setDestination()` + `watch()` on the reactive contract, then keep both funded. Unpaid debt silently stops execution — both contracts expose `coverDebt()` and are payable.

### Chains used for the demo

| Role | Network | Chain ID | RPC | Explorer | Callback proxy |
| --- | --- | --- | --- | --- | --- |
| Origin + destination | Base Sepolia | `84532` | `https://sepolia.base.org` | https://sepolia.basescan.org | `0x476F44b11F5C942c58f4c8E3d0300E5710743585` |
| Reactive | Lasna | `5318007` | `https://lasna-rpc.rnk.dev/` | https://lasna.reactscan.net | — (SYSTEM at `0x8888…8888`) |

Using the same chain as origin and destination is valid on Omni and makes the freeze visible on one explorer. Other official destinations (Ethereum Sepolia proxy `0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4`, Unichain Sepolia proxy `0x775c9B990ADe401060B78D0e98684eEf8d2466C1`) can be swapped via env.

**Do not mix mainnet and testnet.** Reactive mainnet is chain `1597` and is not targeted by any script in this repo.

---

---

## The statistic and the sequential guarantee

```
E_i  = N · w_i / 10_000
χ²   = Σ (O_i · W − N · w_i)² / (W · N · w_i)            df = k − 1   (2 ≤ k ≤ 8)
term = (1e6 · d² + den/2) / den                         (half-up at 1e-6)
```

**Why checkpoints.** Re-testing a χ² after every assignment ("peeking") inflates the false-alarm rate far above the nominal α. The seeded Monte Carlo below shows this directly. Missing Half tests **only** at the following points:

| checkpoint `j` | at `N =` | spends `α_j =` |
| --- | --- | --- |
| 0 | `minSamples` | α / 2 |
| 1 | `2 · minSamples` | α / 4 |
| j | `minSamples · 2^j` | α / 2^(j+1) |
| 15 (last) | `minSamples · 2^15` | α / 2^16 |

**Guarantee.** By the union bound, the probability that any checkpoint falsely rejects a healthy experiment is at most Σ α_j = α · (1 − 2^-16), which is less than α, no matter how long the experiment runs. After checkpoint 15 the guard emits `HorizonReached` and stops testing rather than spend more α. Honest caveats:

- The per-checkpoint quantile relies on the usual large-sample χ² approximation. Checkpoints where some expected count `E_i < 5` (Cochran's rule) are **skipped**, and their α_j is still counted as spent, which is conservative.
- Each of the k terms is rounded half-up at 1e-6, so the on-chain statistic can exceed the exact value by at most k/2 units. The decision is `chi2e6 ≥ threshold + k`. That k-unit slack means every on-chain rejection implies the exact χ² is strictly above the tabulated quantile.
- The thresholds `ceil(χ²_df⁻¹(1 − α_j) · 1e6)` for df 1–7, j 0–15 and α ∈ {0.05, 0.01, 0.001} come from [`tools/gen_thresholds.py`](tools/gen_thresholds.py), which uses scipy. They are stored as packed `bytes` constants in [`ChiSquareTables.sol`](contracts/src/ChiSquareTables.sol) and read with one `mload`, with no memory array per call. The single-look `criticalE6` is a pure branch chain. The same generator writes `web/src/lib/spendingThresholds.json`. A Foundry test asserts that all 357 Solidity values equal the JSON, and Vitest checks every entry's p-value against α_j.
- The guard tests one fixed pre-registered hypothesis: the planned weights. It does not adapt to the data.

**Measured:** across 1,000 seeded healthy 50/50 streams with 10 checkpoints each (N up to 10,240) at α = 0.05, the guard raised **21 false alarms (2.1%)**. Naive peeking at the nominal 0.05 threshold at the same 10 looks raised **289 (28.9%)**. A numpy cross-check over 20,000 streams gave 3.1% versus 29.2%.

**Demo crossing (m = 20, 50/50, α = 0.001):** at N = 20 the counts are 18/2, so χ² = (8² + 8²)/10 = 12.800000. That is at least 12.115666 + 2, the j=0 threshold at α/2 = 0.0005, so the experiment freezes at the first checkpoint. The same counts at j=1 (threshold 13.412148) would pass.

### Hardening

- **Origin:** `owner` and a `reporters` allow-list (`setReporter`). `assign`, `assignBatch` and `assignWeighted` are reporter-only, and the owner is always allowed. Each `(experimentId, subject)` can be assigned only once (`DuplicateSubject`). `Assignment` carries a 1-based, strictly increasing `sequence`. `openExperiment` rejects zero weights, a bad sigLevel (`InvalidSigLevel`), an out-of-range fallback, and weights that do not sum to 10,000. The origin's `counts` and `total` are kept **only so dashboards can read origin-side truth**. The freeze decision comes from the reactive event stream.
- **Reactive:** `react()` filters by chain id and the watched origin and **never reverts**. `ExperimentOpened` is decoded by hand, with checks on length, offset, array length, arm count, minSamples, sigLevel, fallback, and non-zero weights summing to 10,000. Malformed, duplicate or unknown logs are counted in `ignoredLogs` and emitted as `LogIgnored`. Assignments with `arm ≥ armCount` are rejected, which fixes the old `uint8(topic2)` wrap. Duplicate or out-of-order deliveries are dropped by sequence. Experiments are keyed by `keccak256(chainId, origin, experimentId)`, so `unwatch()` followed by `watch(newOrigin)` can never collide with an earlier origin's IDs.
- **Deploy scripts:** every entry point in `script/Deploy.s.sol` first runs `require(block.chainid == 84532)` or `require(block.chainid == 5318007)`, and a test proves each one reverts on chain 1.

---

## Repository layout

```
contracts/src/ChiSquare.sol                 Fixed-point χ², thresholds, decisions
contracts/src/ChiSquareTables.sol           Generated packed alpha-spending tables
contracts/src/ExperimentOrigin.sol          Registry, reporter auth, Assignment(+sequence)
contracts/src/MissingHalfReactive.sol       Lasna reactive: checkpoints + 3-state lifecycle
contracts/src/ExperimentGuardCallback.sol   Destination freeze (idempotent) + route()
contracts/src/FeeExperimentRouter.sol       Consumer: fee-tier A/B with auto-fallback
contracts/test/ChiSquare.t.sol              Math, tables, parity, gas, Monte Carlo
contracts/test/MissingHalf.t.sol            Full loop, lifecycle, hardening, router, debt
script/Deploy.s.sol                         Chain-pinned testnet deploy steps
tools/gen_thresholds.py                     Generates the Solidity + JSON tables
tools/gen_test_results.py                   Writes web/public/test-results.json
web/                                        React + Vite + TS dashboard (viem live monitor)
.github/workflows/ci.yml                    forge fmt/build/test + Vitest + web build
```

## Clone, test, build

```bash
git clone --recurse-submodules https://github.com/Mzee04/missing-half.git
cd missing-half
forge test                       # 65 tests
cd web && npm ci && npm test     # 31 Vitest tests
npm run build
```

**Foundry: 65 passed, 0 failed** (Foundry 1.10.0, solc 0.8.29, 256-run fuzzing). This covers every item from the code review:

1. An unauthorized reporter cannot inject assignments, and a revoked reporter is blocked again.
2. A duplicate subject is rejected, including inside a batch. The same subject may join a different experiment.
3. Failed callback recovery: an undeliverable callback, then auto-retry after 10 assignments, then `retryFreeze()`, with the attempt cap respected, ends in `FreezeConfirmed`. A duplicate callback is idempotent.
4. The seeded Monte Carlo keeps the false-alarm rate within α, while naive peeking far exceeds it.
5. Zero-weight arms are rejected on both the origin (revert) and the reactive contract (ignored), along with the other invalid parameters.
6. Duplicate event delivery and stale sequences are ignored, and a duplicate `ExperimentOpened` does not reset state.
7. Malformed data never makes `react()` revert: short, bad offset, absurd length, truncated, the arm-wrap case, and a fuzzed variant.
8. Experiments stay isolated across `watch` / `unwatch`, because keys are namespaced.
9. End-to-end runs for 2, 3, 4, 5, 6, 7 and 8 arms, each with a healthy twin.
10. The router serves the preferred fee before a freeze and the fallback after, without reverting.
11. Insufficient callback funds and debt recovery, on both the guard and the reactive contract.
12. Gas and constant lookups: all lookups are cheap, and an 8-arm checkpoint `react()` costs about 84k gas.

Also covered: deploy scripts refuse non-testnet chain ids, `CheckpointSkipped` fires when `E_i < 5`, there is no peeking between checkpoints, and unauthorized callback senders are rejected.

**Vitest: 31 passed.** It checks BigInt χ² parity with the Solidity vectors, the p-values of all 336 table entries, multi-arm p-values (df 1–7), and the simulator (seeded RNG, checkpoints, lifecycle, router).

## Dashboard

The dashboard is at **[https://missing-half.vercel.app](https://missing-half.vercel.app)**. It is public and has no auth wall.

- **Live on-chain monitor:** `viem` reads Base Sepolia (origin, guard, router) and Lasna (reactive) public RPCs, then shows status, counts, χ², `route()` and `quoteFee()` with explorer links. It refreshes every 30 seconds. If an RPC fails or takes longer than 15 seconds, it falls back to the snapshot in `deployment.json` and shows the reason instead of loading forever.
- **Simulator:** uses the same BigInt χ² and spending table as the contracts. It offers a seeded random healthy mode, checkpoints with thresholds, a 3-arm df=2 scenario, and the lifecycle stages Mismatch Detected → Callback Pending → Freeze Confirmed → Consumer Auto-Routed.

```bash
cd web && npm install && npm run dev
```

---

## Testnet deployment (Lasna + Base Sepolia only)

```bash
set -a && source .env && set +a      # PRIVATE_KEY, RPCs, CALLBACK_PROXY (see .env.example)
forge script script/Deploy.s.sol:DeployOrigin             --rpc-url $BASE_SEPOLIA_RPC --broadcast
forge script script/Deploy.s.sol:DeployReactive           --rpc-url $LASNA_RPC        --broadcast
forge script script/Deploy.s.sol:DeployGuardRouterAndWire --rpc-url $BASE_SEPOLIA_RPC --broadcast
forge script script/Deploy.s.sol:WatchAndSetDestination   --rpc-url $LASNA_RPC        --broadcast
forge script script/Deploy.s.sol:OpenDemoExperiments      --rpc-url $BASE_SEPOLIA_RPC --broadcast
cast send $ORIGIN_ADDRESS "setReporter(address,bool)" $REPORTER true ...
cast send $ORIGIN_ADDRESS "assignBatch(uint256,uint8[],address[])" 1 "[0,0,1,1,0,…]" "[0x…,…]" ...  # from the reporter
```

Paste each printed address into `.env` between steps. Lasna lREACT comes from the faucet: send Base Sepolia ETH to `0x2afaFD298b23b62760711756088F75B7409f5967`, and 1 ETH returns 100 lREACT. Each script reverts unless `block.chainid` is the expected testnet.

### Submission checklist (Set It and Forget It)

- [x] Public open-source repo: [github.com/Mzee04/missing-half](https://github.com/Mzee04/missing-half) (MIT)
- [x] Deployed contract addresses on Lasna and Base Sepolia, all Sourcify `exact_match`
- [x] Full-loop transaction hashes: origin event → Lasna `react()` → destination callback → `FreezeConfirmed` → consumer fallback
- [x] CI: Foundry and Vitest tests plus the web build ([workflow](.github/workflows/ci.yml))
- [x] Live dashboard with on-chain reads
- [x] Demo video under 3 minutes (2:29, 1080p, burned-in captions): [`docs/missing-half-demo.mp4`](docs/missing-half-demo.mp4), captions in [`docs/missing-half-demo.srt`](docs/missing-half-demo.srt)
- [x] README (this file)

SIAF judging weights Execution, Integration, Usefulness and Craft at 25% each. A submission without a real origin → `react()` → callback loop is not scored further. Lasna is accepted for this track.

---

## License

MIT. The Reactive Omni library (`lib/reactive-lib-omni`) is vendored at v0.1.0 under its own license.

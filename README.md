# Missing Half

**On-chain Sample-Ratio-Mismatch (SRM) & A/B Experiment Guard, powered by Reactive Network Omni.**

A set-it-and-forget-it contract: a protocol registers an experiment split (50/50, 70/30, or up to 8 arms) on an origin chain. A Reactive contract on Lasna subscribes to the assignment logs, maintains running cohort counts, computes an exact fixed-point Pearson χ² statistic inside `react()`, and the instant a "missing half" — or any broken split past a chosen p-value — is detected, it autonomously fires a cross-chain callback that freezes the experiment and switches traffic to a safe fallback arm.

No off-chain bots. No cron. No keepers.

**Live demo:** [https://missing-half.vercel.app](https://missing-half.vercel.app)  
**Source:** [https://github.com/Mzee04/missing-half](https://github.com/Mzee04/missing-half)


Built for the [Reactive Omni Buildathon](https://dorahacks.io/hackathon/reactive-omni-buildathon), track **Set It and Forget It**. Deadline: **Sat 5 Dec 2026, 9:00 PM WAT** (20:00 UTC).


## Live testnet deployment (1 Dec 2026, 7:56 PM WAT)

The full origin → Lasna `react()` → Base Sepolia callback loop is **live and verified on-chain**. Experiment 1 is frozen.

| Contract | Chain | Address | Deploy tx |
| --- | --- | --- | --- |
| `ExperimentOrigin` | Base Sepolia (84532) | [`0xe4c555d7932EDdb9b313c280324528D374Eb817E`](https://sepolia.basescan.org/address/0xe4c555d7932EDdb9b313c280324528D374Eb817E) | [tx](https://sepolia.basescan.org/tx/0xb2e98bcde8bb93d3fe60a95cf4b435d59f53f7ad40ef8f2da5b7c71e8fba4ba0) |
| `MissingHalfReactive` | Lasna (5318007) | [`0x659F3dB5693047BA82a6321b9f47a5E033B7FbE9`](https://lasna.reactscan.net/address/0x659F3dB5693047BA82a6321b9f47a5E033B7FbE9) | [tx](https://lasna.reactscan.net/tx/0xd3c0a45adb8fdb8da76174e715c60fbbf701a95a9016483fa1d606353cb36971) |
| `ExperimentGuardCallback` | Base Sepolia (84532) | [`0x67fAaa3264763fC3b699d8d3BE64fEF28621c7f7`](https://sepolia.basescan.org/address/0x67fAaa3264763fC3b699d8d3BE64fEF28621c7f7) | [tx](https://sepolia.basescan.org/tx/0x891b30c0fc91f38297b050ca1e92fe6d285b6433ddd6e4423a695ca7795cc71c) |

Callback proxy: [`0x476F44b11F5C942c58f4c8E3d0300E5710743585`](https://sepolia.basescan.org/address/0x476F44b11F5C942c58f4c8E3d0300E5710743585). Wiring: [`setGuard`](https://sepolia.basescan.org/tx/0x2f26e75cdc91d34bb3eef31aa9558d86dd98586a487e5a9feb67e72b5e64dc45), [`setDestination`](https://lasna.reactscan.net/tx/0x8088c01bd3883fd80b2b4d9eac0452c7c9cadc565f652fa5bf08da1756a53ae6), [`watch()`](https://lasna.reactscan.net/tx/0x41e3151938ffbc6b7e854747d57823d8602228c9695d472b3a424f64a5030609).

### Full-loop proof (experiment 1, 50/50, `minSamples = 10`, `p < 0.001`)

1. **Open** — [`0x60664dbd4d6b816379d31ba87534c21cb9f05ced75f9985fbb8cc0b7521aed5a`](https://sepolia.basescan.org/tx/0x60664dbd4d6b816379d31ba87534c21cb9f05ced75f9985fbb8cc0b7521aed5a). Lasna picked it up in [`ExperimentTracked`](https://lasna.reactscan.net/tx/0xc9f337212bf8c3bc8bd97df5b9ee8b579904b72d2d3abe1b026529558a3de122).
2. **Healthy stream** — 10 alternating assignments (counts 5/5). Lasna `getTracked(1)` read `χ² = 0`, `frozen = false`. No callback. Assignment txs are listed in [`deployments/testnet.json`](deployments/testnet.json).
3. **Missing half** — 18 further assignments all into arm 0. At `N = 27` (22/5) `χ² = 10.703704` was still below 10.828. At `N = 28` (23/5) `χ² = 11.571428` (`11_571_428`) crossed `p < 0.001`.
4. **Lasna `react()` + callback request** — [`0x54cb39da420d294ba92998e76dca934e00380a0d23ea44f3b5396e8488dcfc42`](https://lasna.reactscan.net/tx/0x54cb39da420d294ba92998e76dca934e00380a0d23ea44f3b5396e8488dcfc42) (block 9716327) emitted `StatisticUpdated` (rejected), `MissingHalfDetected`, and `FreezeRequested`.
5. **Autonomous destination freeze** — [`0x153c59acffc9f5054c7c9775ff2dc5075774a0f9223d8bb993091e74a443105a`](https://sepolia.basescan.org/tx/0x153c59acffc9f5054c7c9775ff2dc5075774a0f9223d8bb993091e74a443105a) (Base Sepolia block 66147483, 7:56:05 PM WAT). The official callback proxy received the Reactive Network submission and called `ExperimentGuardCallback.freezeExperiment`. On-chain reads now return `isFrozen(1) = true` on both the guard and the origin, and `route(1, preferredArm=1)` returns fallback arm `0`.

SYSTEM debt and callback-proxy debt are both `0`. The reactive contract still holds ~0.59 lREACT; the guard still holds ~0.02 ETH.

All three contracts are **Sourcify `exact_match`** (creation + runtime) on their respective chains: [ExperimentOrigin](https://sourcify.dev/server/v2/contract/84532/0xe4c555d7932EDdb9b313c280324528D374Eb817E), [ExperimentGuardCallback](https://sourcify.dev/server/v2/contract/84532/0x67fAaa3264763fC3b699d8d3BE64fEF28621c7f7), [MissingHalfReactive](https://sourcify.dev/server/v2/contract/5318007/0x659F3dB5693047BA82a6321b9f47a5E033B7FbE9).


---

## Why this belongs on Reactive

The value of an SRM guard is *not* that someone can compute χ². Any dashboard can do that. The value is that the moment a cohort goes silent, the experiment **stops itself** — on-chain, in the same inverted-control loop the network is built for:

```
Origin log (Assignment)
        │
        ▼
Lasna MissingHalfReactive.react()     ← SYSTEM delivers the log
        │  running counts + χ² * 1e6
        │  minSamples + E_i ≥ 5 guards
        ▼
SYSTEM.requestCallbackV_1_0(...)
        │
        ▼
Destination ExperimentGuardCallback.freezeExperiment()
        │
        ▼
Origin.applyFreeze() + route() falls back
```

Judges can leave it running. A healthy 50/50 or 70/30 stream never false-triggers. A sudden missing cohort crosses `p < 0.001` and the callback is one-shot.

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

## The statistic

Pearson goodness-of-fit / sample-ratio mismatch, computed entirely in integer arithmetic and scaled by `1e6`:

```
E_i  = N * w_i / W          W = 10_000 bps
χ²   = Σ_i (O_i − E_i)² / E_i
     = Σ_i (O_i * W − N * w_i)² / (W * N * w_i)
```

On-chain, each term is multiplied by `1e6` and rounded half-up:

```solidity
chi2e6 += (CHI_SCALE * absDiff * absDiff + denom / 2) / denom;
```

For a 2-arm 50/50 split this is exactly `(n0 − n1)² / N`.

### Critical values (χ² * 1e6)

| df (k − 1) | p < 0.05 | p < 0.01 | p < 0.001 |
| --- | ---: | ---: | ---: |
| 1 (2 arms) | 3.841 → `3_841_000` | 6.635 → `6_635_000` | 10.828 → `10_828_000` |
| 2 | 5.991 | 9.210 | 13.816 |
| … | | | |
| 7 (8 arms) | 14.067 | 18.475 | 24.322 |

### Guards against false triggers

1. **`minSamples`** — the statistic is not consulted until `N` reaches the configured floor (default 100).
2. **Cochran's rule** — every expected cell must satisfy `E_i ≥ 5` (`N * w_i ≥ 50_000`).
3. **One-shot freeze** — the first crossing requests exactly one callback; later logs are ignored for that experiment.
4. **`react()` never reverts** — malformed or irrelevant logs return early (a revert is still billed).

### Worked crossing (the "missing half")

Healthy 50/50 warmup to `N = 100` → `χ² = 0`. Arm 1 then goes silent. After `k` extra arm-0 assignments, `χ² = k² / (100 + k)`:

| k | N | (n0, n1) | χ² * 1e6 | vs `10_828_000` |
| --- | --- | --- | ---: | --- |
| 38 | 138 | 88 / 50 | `10_463_768` | below |
| 39 | 139 | 89 / 50 | `10_942_446` | **crosses p < 0.001** → callback |

Other exact fixtures used in tests: 50/50 observed as 70/30 at N=100 → `16_000_000`; 60/40 → `4_000_000` (p < 0.05 only); 70/30 observed as 50/50 → `19_047_619`; 100/0 vs 50/50 → `100_000_000`.

---

## Repository layout

```
contracts/src/ChiSquare.sol                  Fixed-point χ² library
contracts/src/ExperimentOrigin.sol           Origin registry + Assignment events
contracts/src/MissingHalfReactive.sol        Lasna reactive contract
contracts/src/ExperimentGuardCallback.sol    Destination freeze / fallback
contracts/test/ChiSquare.t.sol               16 tests (math + fuzz)
contracts/test/MissingHalf.t.sol             14 tests (full loop + fuzz)
script/Deploy.s.sol                          Stepwise testnet deploy
script/deploy-testnet.sh                     Dry-run plan (live only with --go)
web/                                         React + Vite + TypeScript dashboard
```

---

## Clone

```bash
git clone --recurse-submodules https://github.com/Mzee04/missing-half.git
cd missing-half
# or: git clone ... && git submodule update --init --recursive
export PATH="$HOME/.foundry/bin:$PATH"
forge test
```

## Tests

```bash
export PATH="$HOME/.foundry/bin:$PATH"
forge test
```

**30 passed, 0 failed** (Foundry 1.10.0, solc 0.8.29), including 256-run fuzz tests:

- Balanced 50/50 and 70/30 streams — no false positive, no callback.
- Sudden missing-half drop — χ² crosses `p < 0.001` at assignment 139, `requestCallbackV_1_0` fires, the guard freezes the experiment, `route()` returns the fallback arm, further `assign()` reverts.
- `minSamples` guard — 99 all-in-one-arm assignments stay live; the 100th freezes.
- Unauthorized callback sender — non-proxy caller (`onlyServiceProvider`) and wrong reactive address (`onlyCallbackSender`) both revert.
- Multi-experiment isolation — a broken experiment freezes; a healthy twin on the same contracts stays live.
- Fuzz: perfect-fit samples have `χ² = 0`; all-in-one-arm freezes after `minSamples`; `N < minSamples` never freezes.

SYSTEM (`0x8888…8888`) and the Base Sepolia callback proxy are etched with mocks so the tests exercise the real Omni bases (`AbstractReactive`, `AbstractCallback`).

---

## Dashboard

The production dashboard is live at **[https://missing-half.vercel.app](https://missing-half.vercel.app)** (public, no Vercel auth wall). It shows the architecture, the interactive simulator, Foundry results, and the verified Base Sepolia + Lasna contract addresses and transaction links.

```bash
cd web
npm install
npm run dev      # local
npm run build    # production bundle
```

The UI lets a judge inspect the origin → `react()` → callback architecture, run a live "Missing Half" simulator (healthy stream vs. broken cohort, live χ², p-value gauge, the exact assignment where the callback fires), and view Foundry results plus (once deployed) contract addresses and transaction links.

---

## Testnet deployment (Lasna + Base Sepolia)

**This repo has a live Lasna + Base Sepolia deployment (see above).** No mainnet transactions are broadcast. The commands below reproduce the same path on a funded throwaway wallet.

### 1. Wallet + faucet

You need:

- **Base Sepolia ETH** — origin deploy, guard deploy, assignment txs, and the lREACT faucet payment.
- **Lasna lREACT** — reactive deploy, `watch()`, and every `react()` / callback fee.

Official lREACT faucet (100 lREACT per 1 ETH sent):

- Ethereum Sepolia: `0x9b9BB25f1A81078C544C829c5EB7822d747Cf434`
- Base Sepolia: `0x2afaFD298b23b62760711756088F75B7409f5967`

```bash
cp .env.example .env   # fill PRIVATE_KEY and confirm RPCs

cast send 0x2afaFD298b23b62760711756088F75B7409f5967 \
  --rpc-url $BASE_SEPOLIA_RPC --private-key $PRIVATE_KEY \
  "request(address)" $YOUR_WALLET --value 0.1ether

# wait, then:
cast balance $YOUR_WALLET --rpc-url $BASE_SEPOLIA_RPC
cast balance $YOUR_WALLET --rpc-url https://lasna-rpc.rnk.dev/
```

RPCs were reachable (Lasna `5318007`, Base Sepolia `84532`). A throwaway wallet was later funded, dripped 10 lREACT from the official Base Sepolia faucet (0.1 ETH), and used for the live deployment recorded above. Do not commit `.env` or `.testnet-wallet.json`.

### 2. Deploy order

```bash
# Dry-run the plan (no broadcast):
./script/deploy-testnet.sh

# 1. Base Sepolia — origin
forge script script/Deploy.s.sol:DeployOrigin \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast -vvv
# paste ExperimentOrigin into ORIGIN_ADDRESS

# 2. Lasna — reactive (if simulation fails on SYSTEM, add --skip-simulation)
forge script script/Deploy.s.sol:DeployReactive \
  --rpc-url $LASNA_RPC --broadcast --skip-simulation -vvv
# paste MissingHalfReactive into REACTIVE_ADDRESS

# 3. Base Sepolia — guard + origin.setGuard
forge script script/Deploy.s.sol:DeployGuardAndWire \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast -vvv
# paste ExperimentGuardCallback into GUARD_ADDRESS

# 4. Lasna — setDestination + watch()
forge script script/Deploy.s.sol:WatchAndSetDestination \
  --rpc-url $LASNA_RPC --broadcast --skip-simulation -vvv

# 5. Base Sepolia — open a 50/50, p<0.001, minSamples=100 demo
forge script script/Deploy.s.sol:OpenDemoExperiment \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast -vvv

# 6. Stream assignments (ARM_MODE=2 alternate, or 0/1 to break a cohort)
ASSIGN_COUNT=100 ARM_MODE=2 forge script script/Deploy.s.sol:AssignBurst \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast
ASSIGN_COUNT=50  ARM_MODE=0 forge script script/Deploy.s.sol:AssignBurst \
  --rpc-url $BASE_SEPOLIA_RPC --broadcast
```

Record every transaction hash in `deployments/testnet.json` (see `deployments/testnet.example.json`). Verify contracts on Sourcify where the explorer supports it. Keep both contracts funded; call `coverDebt()` if a subscription stalls.

### 3. Submission checklist (Set It and Forget It)

From the official DoraHacks page and the [Reactive Omni Buildathon blog](https://blog.reactive.network/reactive-omni-buildathon-thirty-days-to-find-out-what-one-second-buys/):

- [ ] Public open-source repo (not pushed yet — waiting on confirmation)
- [x] Deployed contract addresses (Lasna + Base Sepolia) — see live section and `deployments/testnet.json`
- [x] Full-loop transaction hashes: origin event → reactive `react()` → destination callback → freeze
- [ ] Demo video under 3 minutes
- [x] README (this file)
- [x] Work built during the event (this repo)

SIAF judging is 25% each Execution / Integration / Usefulness / Craft. Usefulness beats raw speed. "Would you leave it running?" is the track question. A submission **without** a real origin → `react()` → callback loop is not scored further. Mainnet **or** Lasna is accepted for this track.

---

## License

MIT. The Reactive Omni library (`lib/reactive-lib-omni`) is vendored at v0.1.0 under its own license.

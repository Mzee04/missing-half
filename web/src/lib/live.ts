/** Live on-chain reads (public RPCs, no wallet) for the Monitor panel. */
import { createPublicClient, defineChain, http, parseAbi, type Address } from "viem";

export const baseSepolia = defineChain({
  id: 84532,
  name: "Base Sepolia",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: ["https://sepolia.base.org"] } },
  blockExplorers: { default: { name: "Basescan", url: "https://sepolia.basescan.org" } },
});

export const lasna = defineChain({
  id: 5318007,
  name: "Reactive Lasna",
  nativeCurrency: { name: "lREACT", symbol: "lREACT", decimals: 18 },
  rpcUrls: { default: { http: ["https://lasna-rpc.rnk.dev/"] } },
  blockExplorers: { default: { name: "Reactscan", url: "https://lasna.reactscan.net" } },
});

export const ORIGIN_ABI = parseAbi([
  "function getExperiment(uint256) view returns (bool exists, bool frozen, uint8 armCount, uint8 sigLevel, uint8 fallbackArm, uint32 minSamples, uint256 frozenChi2e6, uint64 total, uint16[] weightsBps, uint64[] counts)",
  "function nextExperimentId() view returns (uint256)",
]);
export const GUARD_ABI = parseAbi([
  "function isFrozen(uint256) view returns (bool)",
  "function route(uint256, uint8) view returns (uint8 arm, bool frozen)",
]);
export const ROUTER_ABI = parseAbi([
  "function quoteFee(uint256, uint8) view returns (uint16 feeBps, uint8 servedArm, bool fallbackActive)",
]);
export const REACTIVE_ABI = parseAbi([
  "function getTracked(uint256) view returns (uint8 status, uint8 armCount, uint8 sigLevel, uint8 fallbackArm, uint32 minSamples, uint64 total, uint64 nextCheckpoint, uint8 checkpointIndex, uint8 freezeAttempts, uint256 lastChi2e6, uint16[] weightsBps, uint64[] counts)",
]);

export const REACTIVE_STATUS = ["None", "Monitoring", "FreezeRequested", "FreezeConfirmed"] as const;

export interface LiveAddresses {
  origin: Address;
  guard: Address;
  router: Address;
  reactive: Address;
}

export interface LiveExperiment {
  id: number;
  origin: {
    frozen: boolean;
    armCount: number;
    sigLevel: number;
    fallbackArm: number;
    minSamples: number;
    total: number;
    frozenChi2e6: bigint;
    weightsBps: number[];
    counts: number[];
  };
  guardFrozen: boolean;
  route: { arm: number; frozen: boolean };
  quote: { feeBps: number; servedArm: number; fallbackActive: boolean } | null;
  reactive: {
    status: (typeof REACTIVE_STATUS)[number];
    total: number;
    nextCheckpoint: number;
    checkpointIndex: number;
    freezeAttempts: number;
    lastChi2e6: bigint;
    counts: number[];
  } | null;
}

export interface LiveSnapshot {
  fetchedAt: string;
  baseBlock: bigint;
  lasnaBlock: bigint | null;
  experiments: LiveExperiment[];
  errors: string[];
}

const transportOpts = { timeout: 8_000, retryCount: 1 } as const;
const base = createPublicClient({ chain: baseSepolia, transport: http(undefined, transportOpts) });
const react = createPublicClient({ chain: lasna, transport: http(undefined, transportOpts) });

function msg(e: unknown): string {
  const m = e instanceof Error ? e.message : String(e);
  return m.split("\n")[0].slice(0, 160);
}

export async function readLive(addr: LiveAddresses, ids: number[]): Promise<LiveSnapshot> {
  const errors: string[] = [];
  const baseBlock = await base.getBlockNumber();
  const lasnaBlock = await react.getBlockNumber().catch((e) => {
    errors.push(`Lasna RPC: ${msg(e)}`);
    return null;
  });

  const experiments: LiveExperiment[] = [];
  for (const id of ids) {
    const bid = BigInt(id);
    const [exp, guardFrozen, route, quote] = await Promise.all([
      base.readContract({ address: addr.origin, abi: ORIGIN_ABI, functionName: "getExperiment", args: [bid] }),
      base.readContract({ address: addr.guard, abi: GUARD_ABI, functionName: "isFrozen", args: [bid] }),
      base.readContract({ address: addr.guard, abi: GUARD_ABI, functionName: "route", args: [bid, 1] }),
      base
        .readContract({ address: addr.router, abi: ROUTER_ABI, functionName: "quoteFee", args: [bid, 1] })
        .catch((e) => {
          errors.push(`router.quoteFee(${id}): ${msg(e)}`);
          return null;
        }),
    ]);
    let reactive: LiveExperiment["reactive"] = null;
    if (lasnaBlock !== null) {
      try {
        const t = await react.readContract({
          address: addr.reactive,
          abi: REACTIVE_ABI,
          functionName: "getTracked",
          args: [bid],
        });
        reactive = {
          status: REACTIVE_STATUS[t[0]] ?? "None",
          total: Number(t[5]),
          nextCheckpoint: Number(t[6]),
          checkpointIndex: t[7],
          freezeAttempts: t[8],
          lastChi2e6: t[9],
          counts: t[11].map(Number),
        };
      } catch (e) {
        errors.push(`reactive.getTracked(${id}): ${msg(e)}`);
      }
    }
    if (!exp[0]) continue;
    experiments.push({
      id,
      origin: {
        frozen: exp[1],
        armCount: exp[2],
        sigLevel: exp[3],
        fallbackArm: exp[4],
        minSamples: exp[5],
        frozenChi2e6: exp[6],
        total: Number(exp[7]),
        weightsBps: exp[8].map(Number),
        counts: exp[9].map(Number),
      },
      guardFrozen,
      route: { arm: route[0], frozen: route[1] },
      quote: quote ? { feeBps: quote[0], servedArm: quote[1], fallbackActive: quote[2] } : null,
      reactive,
    });
  }
  return { fetchedAt: new Date().toISOString(), baseBlock, lasnaBlock, experiments, errors };
}

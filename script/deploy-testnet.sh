#!/usr/bin/env bash
# Testnet deploy plan for Missing Half. Does not run unless you pass --go
# and have a funded .env. Never targets Reactive mainnet (1597) or Ethereum mainnet.
set -euo pipefail
export PATH="$HOME/.foundry/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ ! -f .env ]]; then
  echo "Copy .env.example to .env and fill PRIVATE_KEY plus faucet funds first."
  exit 1
fi
# shellcheck disable=SC1091
set -a && source .env && set +a

: "${PRIVATE_KEY:?}"
: "${BASE_SEPOLIA_RPC:?}"
: "${LASNA_RPC:?}"
: "${CALLBACK_PROXY:?}"

if [[ "${1:-}" != "--go" ]]; then
  cat <<MSG
Dry run — no transactions will be sent.

Required balances:
  - Base Sepolia ETH for origin + guard deploy and (optionally) the lREACT faucet
  - Lasna lREACT for MissingHalfReactive deploy, watch(), and react()/callback fees

Official faucet: send Base Sepolia ETH to 0x2afaFD298b23b62760711756088F75B7409f5967
  1 ETH → 100 lREACT on Lasna (see .env.example).

Steps this script would run with --go:
  1. forge script script/Deploy.s.sol:DeployOrigin            --rpc-url \$BASE_SEPOLIA_RPC --broadcast
  2. forge script script/Deploy.s.sol:DeployReactive          --rpc-url \$LASNA_RPC --broadcast
  3. forge script script/Deploy.s.sol:DeployGuardRouterAndWire --rpc-url \$BASE_SEPOLIA_RPC --broadcast
  4. forge script script/Deploy.s.sol:WatchAndSetDestination  --rpc-url \$LASNA_RPC --broadcast
  5. forge script script/Deploy.s.sol:OpenDemoExperiments     --rpc-url \$BASE_SEPOLIA_RPC --broadcast

Addresses are printed to stdout; paste them back into .env between steps
(or export them in this shell). If a Lasna constructor/script simulation
fails because SYSTEM (0x8888…8888) is missing from the fork, use:

  forge script ... --broadcast --skip-simulation

MSG
  exit 0
fi

echo "Broadcasting DeployOrigin on Base Sepolia…"
forge script script/Deploy.s.sol:DeployOrigin --rpc-url "$BASE_SEPOLIA_RPC" --broadcast -vvv
echo "Set ORIGIN_ADDRESS in .env, then re-run the remaining steps one at a time."

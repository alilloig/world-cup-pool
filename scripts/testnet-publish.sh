#!/usr/bin/env bash
#
# testnet-publish.sh — Code Forge cycle C5, AC-011 (part 1: persistent publish).
#
# Publishes the `world_cup_pool` package to TESTNET (a persistent, durable
# publication — NOT the ephemeral `test-publish` used by the C4 localnet runner)
# and captures the package ID plus the two capabilities minted at publish time:
#   * the singleton world_cup_pool::BookieCap (minted by the module `init`)
#   * the standard 0x2::package::UpgradeCap (retained by the publisher for the
#     standard upgradeable policy, AC-011)
#
# Outputs a machine-readable publish artifact to BOTH:
#   cycles/C5/publish.json           (forge dual-path convention)
#   .forge/cycles/C5/green/publish.json
# and prints the IDs to stdout. The seed script reads the artifact.
#
# Idempotent-ish: set REUSE_PACKAGE_ID=0x... to skip publishing and reuse an
# existing on-chain package (the script then re-derives the cap ids from the
# recorded artifact if present, else requires REUSE_* overrides).
#
# Prerequisites: sui CLI on PATH, jq, active env = testnet with a funded address.
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
if [[ -n "${SUI_BIN:-}" ]]; then
  SUI="$SUI_BIN"
elif command -v sui >/dev/null 2>&1; then
  SUI="$(command -v sui)"
else
  SUI="$HOME/.local/bin/sui"
fi
PUBLISH_BUDGET="${PUBLISH_BUDGET:-1000000000}"   # 1 SUI ceiling; publish is heavy

# Repo root = parent of this script's dir, so the script works from any cwd.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PUB_OUT="$ROOT/cycles/C5/publish.json"
PUB_OUT_FORGE="$ROOT/.forge/cycles/C5/green/publish.json"

mkdir -p "$ROOT/cycles/C5" "$ROOT/.forge/cycles/C5/green"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
# created_id <json-file> <objectType-substring> — first created objectId whose
# objectType contains the substring.
created_id() {
  jq -r --arg t "$2" '.objectChanges[]? | select(.type=="created") | select(.objectType|contains($t)) | .objectId' "$1" | head -1
}

die() { echo "FATAL: $*" >&2; exit 1; }

[[ -x "$SUI" || -n "$(command -v "$SUI")" ]] || die "sui binary not found at $SUI"
command -v jq >/dev/null || die "jq not found"

# Ensure we are on testnet (AC-011 targets testnet specifically).
ENV_NOW="$("$SUI" client active-env 2>/dev/null || true)"
if [[ "$ENV_NOW" != "testnet" ]]; then
  "$SUI" client switch --env testnet >/dev/null 2>&1 \
    || die "could not switch to testnet env (current: ${ENV_NOW:-<none>})"
fi
SENDER="$("$SUI" client active-address)"
echo "==================================================================="
echo "World Cup Pool — testnet publish (cycle C5, AC-011)"
echo "==================================================================="
echo "env     : testnet"
echo "sender  : $SENDER"

# ---------------------------------------------------------------------------
# Reuse path
# ---------------------------------------------------------------------------
if [[ -n "${REUSE_PACKAGE_ID:-}" ]]; then
  echo "REUSE_PACKAGE_ID set -> skipping publish, reusing $REUSE_PACKAGE_ID"
  if [[ -s "$PUB_OUT" ]]; then
    PKG="$(jq -r '.packageId' "$PUB_OUT")"
    [[ "$PKG" == "$REUSE_PACKAGE_ID" ]] || echo "WARN: artifact packageId ($PKG) != REUSE_PACKAGE_ID" >&2
    echo "Reusing existing artifact at $PUB_OUT"
    cat "$PUB_OUT"
    exit 0
  fi
  die "REUSE_PACKAGE_ID set but no prior artifact at $PUB_OUT to reuse cap ids from"
fi

# ---------------------------------------------------------------------------
# Publish (persistent testnet publication)
# ---------------------------------------------------------------------------
echo ""
echo "--- publishing (sui client publish --json) ------------------------"
RAW="$ROOT/cycles/C5/publish.raw.json"
"$SUI" client publish --json --gas-budget "$PUBLISH_BUDGET" "$ROOT" \
  >"$RAW" 2>"${RAW}.err" || true

jq -e '.effects.status.status == "success"' "$RAW" >/dev/null 2>&1 || {
  echo "----- publish FAILED -----" >&2
  head -c 2500 "$RAW" >&2; echo >&2
  head -c 1500 "${RAW}.err" >&2; echo >&2
  die "publish did not succeed"
}

PKG="$(jq -r '.objectChanges[]? | select(.type=="published") | .packageId' "$RAW")"
BOOKIE_CAP="$(created_id "$RAW" "::world_cup_pool::BookieCap")"
UPGRADE_CAP="$(created_id "$RAW" "0x2::package::UpgradeCap")"
DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$RAW")"

[[ "$PKG" == 0x* ]] || die "no package id captured from publish"
[[ "$BOOKIE_CAP" == 0x* ]] || die "init did not mint a BookieCap"
[[ "$UPGRADE_CAP" == 0x* ]] || die "publish did not mint an UpgradeCap"

echo "packageId   : $PKG"
echo "BookieCap   : $BOOKIE_CAP"
echo "UpgradeCap  : $UPGRADE_CAP  (custody: $SENDER)"
echo "digest      : $DIGEST"

# ---------------------------------------------------------------------------
# Write artifact (dual-path)
# ---------------------------------------------------------------------------
jq -n \
  --arg net "testnet" \
  --arg pkg "$PKG" \
  --arg bookie "$BOOKIE_CAP" \
  --arg upgrade "$UPGRADE_CAP" \
  --arg custody "$SENDER" \
  --arg digest "$DIGEST" \
  --argjson ts "$(($(date +%s) * 1000))" \
  '{network:$net, packageId:$pkg, bookieCap:$bookie,
    upgradeCap:{id:$upgrade, custody:($custody + " (publisher / deployer address)")},
    publishTxDigest:$digest, publishedAtMs:$ts}' \
  >"$PUB_OUT"
cp "$PUB_OUT" "$PUB_OUT_FORGE"

echo ""
echo "publish artifact -> $PUB_OUT"
echo "publish artifact -> $PUB_OUT_FORGE"
echo "==================================================================="
echo "PUBLISH OK"
echo "==================================================================="

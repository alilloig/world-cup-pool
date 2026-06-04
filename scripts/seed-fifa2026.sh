#!/usr/bin/env bash
#
# seed-fifa2026.sh — Code Forge cycle C5, AC-011 (part 2: seed + config export).
#
# Reads the publish artifact (cycles/C5/publish.json) for packageId + BookieCap,
# then PTB-drives the FIFA 2026 demo competition + the single SUI demo pool on
# TESTNET, and exports everything the frontend needs into
#   frontend/src/config/deployment.json
#
# FIFA 2026 demo structure (see .forge/spec.md):
#   * 48 teams (T00..T47), indices 0..47
#   * 12 groups of 4: group g owns indices [4g..4g+3]; round-robin 6 matches each
#     -> 72 group matches (round 0, "Group", knockout:false, weight 1)
#   * 6 rounds: 0 Group(false) 1 R32(true) 2 R16(true) 3 QF(true) 4 SF(true) 5 Final(true)
#   * 103 matches:
#       0..71   group         round 0 weight 1   slots = the two team indices
#       72..87  R32 (16)      round 1 weight 2   slots = no_team()
#       88..95  R16 (8)       round 2 weight 3   slots = no_team()
#       96..99  QF  (4)       round 3 weight 4   slots = no_team()
#       100..101 SF (2)       round 4 weight 5   slots = no_team()
#       102     Final (1)     round 5 weight 6   slots = no_team()
#   * 30 bracket refs wiring winners forward (R32->R16->QF->SF->Final)
#   * no third-place match
#
# The whole competition (190-ish commands) is created+frozen in ONE PTB, exactly
# as create_competition requires (all make-move-vec inputs in the same PTB).
#
# Usage:
#   bash scripts/seed-fifa2026.sh              # reads packageId from artifact
#   PACKAGE_ID=0x.. BOOKIE_CAP=0x.. bash scripts/seed-fifa2026.sh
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
GAS_BUDGET="${GAS_BUDGET:-500000000}"            # 0.5 SUI for the big create PTB
CFG_BUDGET="${CFG_BUDGET:-100000000}"            # 0.1 SUI for small config txs
NT=18446744073709551615                          # competition::no_team() sentinel
ENTRY_FEE="${ENTRY_FEE:-100000000}"              # 0.1 SUI demo entry fee (MIST)
DIST_BPS=(5000 3000 2000)                        # 50/30/20 tiered split (sum 10000)
KICK_BASE_OFFSET_MS=86400000                     # first kickoff ~1 day out
KICK_STEP_MS=3600000                             # 1h spacing between matches
ACTIVATE="${ACTIVATE:-0}"                        # 1 to attempt activate (optional)

# Fail fast in shell if the distribution is malformed, before any on-chain work.
# set_distribution enforces sum==10000 on-chain; this is defense-in-depth so a
# bad DIST_BPS override aborts the script instead of burning a failed-tx gas.
dist_sum=0
for s in "${DIST_BPS[@]}"; do
  [[ "$s" =~ ^[0-9]+$ ]] || { echo "FATAL: non-numeric DIST_BPS tier: $s" >&2; exit 1; }
  (( s > 0 )) || { echo "FATAL: DIST_BPS tier must be > 0, got: $s" >&2; exit 1; }
  dist_sum=$(( dist_sum + s ))
done
(( dist_sum == 10000 )) || { echo "FATAL: DIST_BPS must sum to 10000 bps, got $dist_sum (${DIST_BPS[*]})" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PUB_OUT="$ROOT/cycles/C5/publish.json"
DEPLOY="$ROOT/frontend/src/config/deployment.json"
NOTES="$ROOT/cycles/C5/integration_notes.md"
NOTES_FORGE="$ROOT/.forge/cycles/C5/integration_notes.md"
SEED_OUT="$ROOT/cycles/C5/seed.json"
SEED_OUT_FORGE="$ROOT/.forge/cycles/C5/green/seed.json"

mkdir -p "$ROOT/frontend/src/config" "$ROOT/cycles/C5" "$ROOT/.forge/cycles/C5/green"

die() { echo "FATAL: $*" >&2; exit 1; }
command -v jq >/dev/null || die "jq not found"

# Assert a value is a canonical Sui object/package id: 0x + exactly 64 lowercase
# hex chars. Guards both artifact-derived ids and any env override (REUSE_PACKAGE_ID
# / PACKAGE_ID / BOOKIE_CAP) against malformed or injected input.
assert_id() { # name value
  [[ "$2" =~ ^0x[0-9a-f]{64}$ ]] || die "bad $1 (expected 0x + 64 hex): $2"
}

# ---------------------------------------------------------------------------
# Resolve package + caps
# ---------------------------------------------------------------------------
if [[ -n "${PACKAGE_ID:-}" ]]; then
  PKG="$PACKAGE_ID"
elif [[ -s "$PUB_OUT" ]]; then
  PKG="$(jq -r '.packageId' "$PUB_OUT")"
else
  die "no PACKAGE_ID env and no artifact at $PUB_OUT — run testnet-publish.sh first"
fi
if [[ -n "${BOOKIE_CAP:-}" ]]; then
  : # keep override
elif [[ -s "$PUB_OUT" ]]; then
  BOOKIE_CAP="$(jq -r '.bookieCap' "$PUB_OUT")"
else
  die "no BOOKIE_CAP env and no artifact to read it from"
fi
UPGRADE_CAP_ID=""; UPGRADE_CAP_CUSTODY=""; PUBLISH_DIGEST=""
if [[ -s "$PUB_OUT" ]]; then
  UPGRADE_CAP_ID="$(jq -r '.upgradeCap.id // empty' "$PUB_OUT")"
  UPGRADE_CAP_CUSTODY="$(jq -r '.upgradeCap.custody // empty' "$PUB_OUT")"
  PUBLISH_DIGEST="$(jq -r '.publishTxDigest // empty' "$PUB_OUT")"
fi

assert_id "packageId" "$PKG"
assert_id "BookieCap" "$BOOKIE_CAP"

ENV_NOW="$("$SUI" client active-env 2>/dev/null || true)"
[[ "$ENV_NOW" == "testnet" ]] || "$SUI" client switch --env testnet >/dev/null 2>&1 \
  || die "could not switch to testnet"
SENDER="$("$SUI" client active-address)"

echo "==================================================================="
echo "World Cup Pool — seed FIFA 2026 (cycle C5, AC-011)"
echo "==================================================================="
echo "packageId  : $PKG"
echo "BookieCap  : $BOOKIE_CAP"
echo "sender     : $SENDER"

created_id() {
  jq -r --arg t "$2" '.objectChanges[]? | select(.type=="created") | select(.objectType|contains($t)) | .objectId' "$1" | head -1
}

# ---------------------------------------------------------------------------
# Build the create_competition PTB argument list programmatically.
# ---------------------------------------------------------------------------
# Round-robin pairing within a group of 4 local slots (0..3), spec order:
ROBIN=("0 1" "2 3" "0 2" "1 3" "0 3" "1 2")

# args is a bash array we feed to `sui client ptb`.
declare -a ARGS

# --- 48 teams: new_team("T##") --------------------------------------------
# "T" = 84, digit chars = 48 + d. e.g. "T07" -> vector[84u8,48u8,55u8].
ascii_of() { printf '%d' "'$1"; }
for ((i=0; i<48; i++)); do
  d1=$((i / 10)); d2=$((i % 10))
  b1=84                       # 'T'
  b2=$((48 + d1))             # tens digit
  b3=$((48 + d2))             # ones digit
  ARGS+=( --move-call "$PKG::competition::new_team" "vector[${b1}u8,${b2}u8,${b3}u8]" --assign "t$i" )
done
team_refs=""
for ((i=0; i<48; i++)); do team_refs+="t$i,"; done
team_refs="[${team_refs%,}]"
ARGS+=( --make-move-vec "<$PKG::competition::Team>" "$team_refs" --assign teams )

# --- 6 rounds -------------------------------------------------------------
# name bytes + knockout flag. Build the byte-vector literal for an ASCII name.
name_vec() {
  local s="$1" out="" c
  for ((j=0; j<${#s}; j++)); do
    c="${s:$j:1}"; out+="$(ascii_of "$c")u8,"
  done
  echo "vector[${out%,}]"
}
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_vec Group)" false --assign r0 )
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_vec R32)"   true  --assign r1 )
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_vec R16)"   true  --assign r2 )
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_vec QF)"    true  --assign r3 )
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_vec SF)"    true  --assign r4 )
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_vec Final)" true  --assign r5 )
ARGS+=( --make-move-vec "<$PKG::competition::Round>" "[r0,r1,r2,r3,r4,r5]" --assign rounds )

# --- 103 matches ----------------------------------------------------------
NOW_MS=$(($(date +%s) * 1000))
BASE_K=$((NOW_MS + KICK_BASE_OFFSET_MS))
mk=0
add_match() { # round home away kickoff weight
  ARGS+=( --move-call "$PKG::competition::new_match" "$1" "$2" "$3" "$4" "$5" --assign "m$mk" )
  mk=$((mk + 1))
}
# 0..71 group matches (round 0, weight 1)
for ((g=0; g<12; g++)); do
  base=$((4 * g))
  for pr in "${ROBIN[@]}"; do
    read -r a b <<<"$pr"
    home=$((base + a)); away=$((base + b))
    kick=$((BASE_K + mk * KICK_STEP_MS))
    add_match 0 "$home" "$away" "$kick" 1
  done
done
# 72..87 R32 (round 1, weight 2), slots = no_team()
for ((n=0; n<16; n++)); do kick=$((BASE_K + mk * KICK_STEP_MS)); add_match 1 "$NT" "$NT" "$kick" 2; done
# 88..95 R16 (round 2, weight 3)
for ((n=0; n<8;  n++)); do kick=$((BASE_K + mk * KICK_STEP_MS)); add_match 2 "$NT" "$NT" "$kick" 3; done
# 96..99 QF (round 3, weight 4)
for ((n=0; n<4;  n++)); do kick=$((BASE_K + mk * KICK_STEP_MS)); add_match 3 "$NT" "$NT" "$kick" 4; done
# 100..101 SF (round 4, weight 5)
for ((n=0; n<2;  n++)); do kick=$((BASE_K + mk * KICK_STEP_MS)); add_match 4 "$NT" "$NT" "$kick" 5; done
# 102 Final (round 5, weight 6)
kick=$((BASE_K + mk * KICK_STEP_MS)); add_match 5 "$NT" "$NT" "$kick" 6
[[ "$mk" -eq 103 ]] || die "match count mismatch: built $mk, expected 103"

match_refs=""
for ((i=0; i<103; i++)); do match_refs+="m$i,"; done
match_refs="[${match_refs%,}]"
ARGS+=( --make-move-vec "<$PKG::competition::Match>" "$match_refs" --assign matches )

# --- 30 bracket refs ------------------------------------------------------
# (from_match, to_match, to_slot). R32->R16, R16->QF, QF->SF, SF->Final.
bk=0
add_bracket() { # from to slot
  ARGS+=( --move-call "$PKG::competition::new_bracket_ref" "$1" "$2" "$3" --assign "b$bk" )
  bk=$((bk + 1))
}
# R32(72..87) -> R16(88..95): pairs of two feed slots 0/1 of each R16 match.
to=88; slot=0
for ((from=72; from<=87; from++)); do
  add_bracket "$from" "$to" "$slot"
  if [[ "$slot" -eq 0 ]]; then slot=1; else slot=0; to=$((to + 1)); fi
done
# R16(88..95) -> QF(96..99)
to=96; slot=0
for ((from=88; from<=95; from++)); do
  add_bracket "$from" "$to" "$slot"
  if [[ "$slot" -eq 0 ]]; then slot=1; else slot=0; to=$((to + 1)); fi
done
# QF(96..99) -> SF(100..101)
to=100; slot=0
for ((from=96; from<=99; from++)); do
  add_bracket "$from" "$to" "$slot"
  if [[ "$slot" -eq 0 ]]; then slot=1; else slot=0; to=$((to + 1)); fi
done
# SF(100..101) -> Final(102)
add_bracket 100 102 0
add_bracket 101 102 1
[[ "$bk" -eq 30 ]] || die "bracket count mismatch: built $bk, expected 30"

bracket_refs=""
for ((i=0; i<30; i++)); do bracket_refs+="b$i,"; done
bracket_refs="[${bracket_refs%,}]"
ARGS+=( --make-move-vec "<$PKG::competition::BracketRef>" "$bracket_refs" --assign bracket )

# --- create_competition (freezes the Competition) -------------------------
ARGS+=( --move-call "$PKG::competition::create_competition" \
        "@$BOOKIE_CAP" teams rounds matches bracket )

echo ""
echo "--- creating + freezing Competition (single PTB) -----------------"
echo "    PTB commands ~ $(( ${#ARGS[@]} ))  (array entries incl. flags)"
CC="$ROOT/cycles/C5/competition.json"
"$SUI" client ptb "${ARGS[@]}" --gas-budget "$GAS_BUDGET" --json \
  >"$CC" 2>"${CC}.err" || true
jq -e '.effects.status.status == "success"' "$CC" >/dev/null 2>&1 || {
  echo "----- create_competition PTB FAILED -----" >&2
  head -c 3000 "$CC" >&2; echo >&2
  head -c 2000 "${CC}.err" >&2; echo >&2
  die "create_competition PTB did not succeed"
}
COMP="$(created_id "$CC" "::competition::Competition")"
COMP_DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$CC")"
[[ "$COMP" == 0x* ]] || die "no Competition created"
echo "Competition : $COMP"
echo "digest      : $COMP_DIGEST"

# ---------------------------------------------------------------------------
# create_pool<SUI> + transfer PoolCap to sender
# ---------------------------------------------------------------------------
echo ""
echo "--- create_pool<SUI> ---------------------------------------------"
CP="$ROOT/cycles/C5/createpool.json"
"$SUI" client ptb \
  --move-call "$PKG::pool::create_pool" "<0x2::sui::SUI>" "@$COMP" --assign cap \
  --move-call "0x2::tx_context::sender" --assign me \
  --transfer-objects "[cap]" me \
  --gas-budget "$CFG_BUDGET" --json >"$CP" 2>"${CP}.err" || true
jq -e '.effects.status.status == "success"' "$CP" >/dev/null 2>&1 || {
  echo "----- create_pool PTB FAILED -----" >&2
  head -c 2000 "$CP" >&2; echo >&2; head -c 1500 "${CP}.err" >&2; echo >&2
  die "create_pool PTB did not succeed"
}
POOL="$(created_id "$CP" "::pool::Pool<")"
POOL_CAP="$(created_id "$CP" "::pool::PoolCap")"
POOL_DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$CP")"
[[ "$POOL" == 0x* ]] || die "no Pool created"
[[ "$POOL_CAP" == 0x* ]] || die "no PoolCap created"
echo "Pool        : $POOL"
echo "PoolCap     : $POOL_CAP"
echo "digest      : $POOL_DIGEST"

# ---------------------------------------------------------------------------
# Configure: set_entry_fee + set_distribution (Configuring state only)
# ---------------------------------------------------------------------------
echo ""
echo "--- configure entry_fee + distribution ---------------------------"
dist_vec=""
for s in "${DIST_BPS[@]}"; do dist_vec+="${s},"; done
dist_vec="[${dist_vec%,}]"
CFG="$ROOT/cycles/C5/config.json"
"$SUI" client ptb \
  --move-call "$PKG::pool::set_entry_fee" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "$ENTRY_FEE" \
  --make-move-vec "<u64>" "$dist_vec" --assign dist \
  --move-call "$PKG::pool::set_distribution" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" dist \
  --gas-budget "$CFG_BUDGET" --json >"$CFG" 2>"${CFG}.err" || true
jq -e '.effects.status.status == "success"' "$CFG" >/dev/null 2>&1 || {
  echo "----- config PTB FAILED -----" >&2
  head -c 2000 "$CFG" >&2; echo >&2; head -c 1500 "${CFG}.err" >&2; echo >&2
  die "config PTB did not succeed"
}
CFG_DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$CFG")"
echo "entry_fee   : $ENTRY_FEE MIST"
echo "distribution: ${DIST_BPS[*]} bps"
echo "digest      : $CFG_DIGEST"

# ---------------------------------------------------------------------------
# Optional activate (skipped by default; betting/conclude is out of AC-011)
# ---------------------------------------------------------------------------
ACTIVATE_DIGEST=""
ACTIVATE_RESULT="skipped (AC-011 needs only publish+seed+config; left in Configuring)"
if [[ "$ACTIVATE" == "1" ]]; then
  echo ""
  echo "--- activate (optional) ------------------------------------------"
  ACT="$ROOT/cycles/C5/activate.json"
  if "$SUI" client ptb \
      --move-call "$PKG::pool::activate" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" @0x6 \
      --gas-budget "$CFG_BUDGET" --json >"$ACT" 2>"${ACT}.err" \
      && jq -e '.effects.status.status == "success"' "$ACT" >/dev/null 2>&1; then
    ACTIVATE_DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$ACT")"
    ACTIVATE_RESULT="activated (round 0 open)"
    echo "activated, digest: $ACTIVATE_DIGEST"
  else
    ACTIVATE_RESULT="activate attempted but failed; left in Configuring (see activate.json)"
    echo "activate failed; leaving pool in Configuring" >&2
  fi
fi

# ---------------------------------------------------------------------------
# Export deployment.json (frontend-consumable; poolId + packageId top-level)
# ---------------------------------------------------------------------------
echo ""
echo "--- exporting frontend/src/config/deployment.json ----------------"
SEED_DIGESTS_JSON="$(jq -cn \
  --arg a "$COMP_DIGEST" --arg b "$POOL_DIGEST" --arg c "$CFG_DIGEST" --arg d "$ACTIVATE_DIGEST" \
  '[$a,$b,$c,$d] | map(select(. != "" and . != null))')"
DIST_JSON="$(printf '%s\n' "${DIST_BPS[@]}" | jq -R 'tonumber' | jq -cs '.')"

jq -n \
  --arg net "testnet" \
  --arg pkg "$PKG" \
  --arg pool "$POOL" \
  --arg comp "$COMP" \
  --arg bookie "$BOOKIE_CAP" \
  --arg poolcap "$POOL_CAP" \
  --arg upid "$UPGRADE_CAP_ID" \
  --arg upcust "$UPGRADE_CAP_CUSTODY" \
  --arg coin "0x2::sui::SUI" \
  --arg fee "$ENTRY_FEE" \
  --argjson dist "$DIST_JSON" \
  --arg pubdig "$PUBLISH_DIGEST" \
  --argjson seeddig "$SEED_DIGESTS_JSON" \
  --argjson ts "$(($(date +%s) * 1000))" \
  '{
    network: $net,
    packageId: $pkg,
    poolId: $pool,
    competitionId: $comp,
    bookieCap: $bookie,
    poolCap: $poolcap,
    upgradeCap: { id: $upid, custody: $upcust },
    pool: { id: $pool, coinType: $coin, entryFeeMist: $fee, distributionBps: $dist },
    competition: {
      id: $comp, format: "FIFA-2026", teams: 48, groups: 12,
      rounds: ["Group","R32","R16","QF","SF","Final"],
      matches: 103, thirdPlace: false
    },
    publishTxDigest: $pubdig,
    seedTxDigests: $seeddig,
    deployedAtMs: $ts
  }' >"$DEPLOY"

# Seed artifact for the forge green dir.
cp "$DEPLOY" "$SEED_OUT"
cp "$DEPLOY" "$SEED_OUT_FORGE"

echo "deployment  -> $DEPLOY"
echo ""
echo "==================================================================="
echo "SEED OK"
echo "  packageId   : $PKG"
echo "  competition : $COMP"
echo "  pool        : $POOL"
echo "  poolCap     : $POOL_CAP"
echo "  bookieCap   : $BOOKIE_CAP"
echo "  upgradeCap  : $UPGRADE_CAP_ID"
echo "  activate    : $ACTIVATE_RESULT"
echo "==================================================================="

# Record outcome for the result phase.
export SEED_ACTIVATE_RESULT="$ACTIVATE_RESULT"

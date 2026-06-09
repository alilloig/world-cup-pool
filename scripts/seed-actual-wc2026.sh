#!/usr/bin/env bash
#
# seed-actual-wc2026.sh
#
# Creates a Competition from the REAL FIFA 2026 match data
# (openfootball/worldcup.json) and a new SUI pool, then writes
# the IDs to scripts/artifacts/wc2026-actual.json.
#
# Reads packageId + bookieCap from frontend/src/config/deployment.json.
# Does NOT overwrite deployment.json — run with UPDATE_DEPLOY=1 to do so.
#
# Usage:
#   bash scripts/seed-actual-wc2026.sh
#   UPDATE_DEPLOY=1 bash scripts/seed-actual-wc2026.sh

set -euo pipefail

if [[ -n "${SUI_BIN:-}" ]]; then SUI="$SUI_BIN"
elif command -v sui >/dev/null 2>&1; then SUI="$(command -v sui)"
else SUI="$HOME/.local/bin/sui"; fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY="$ROOT/frontend/src/config/deployment.json"
ARTIFACTS="$ROOT/scripts/artifacts"
mkdir -p "$ARTIFACTS"

die() { echo "FATAL: $*" >&2; exit 1; }
command -v jq >/dev/null || die "jq required"
command -v python3 >/dev/null || die "python3 required"
command -v curl >/dev/null || die "curl required"

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------
[[ -s "$DEPLOY" ]] || die "deployment.json not found — run testnet-publish.sh first"
PKG="$(jq -r '.packageId' "$DEPLOY")"
BOOKIE_CAP="$(jq -r '.bookieCap' "$DEPLOY")"
[[ "$PKG" =~ ^0x[0-9a-f]{64}$ ]] || die "bad packageId in deployment.json"
[[ "$BOOKIE_CAP" =~ ^0x[0-9a-f]{64}$ ]] || die "bad bookieCap in deployment.json"

GAS_BUDGET="${GAS_BUDGET:-600000000}"
CFG_BUDGET="${CFG_BUDGET:-100000000}"
ENTRY_FEE="${ENTRY_FEE:-100000000}"   # 0.1 SUI
DIST_BPS=(5000 3000 2000)
NT=18446744073709551615               # competition::no_team() sentinel

ENV_NOW="$("$SUI" client active-env 2>/dev/null || true)"
[[ "$ENV_NOW" == "testnet" ]] || "$SUI" client switch --env testnet >/dev/null 2>&1 \
  || die "could not switch to testnet"
SENDER="$("$SUI" client active-address)"

echo "=================================================================="
echo "  Seeding REAL FIFA 2026 competition + pool"
echo "=================================================================="
echo "  packageId  : $PKG"
echo "  bookieCap  : $BOOKIE_CAP"
echo "  sender     : $SENDER"

# ---------------------------------------------------------------------------
# Fetch & cache the openfootball JSON
# ---------------------------------------------------------------------------
WC_CACHE="/tmp/wc2026-openfootball.json"
if [[ ! -s "$WC_CACHE" ]]; then
  echo ""
  echo "--- fetching openfootball/worldcup.json …"
  curl -sf \
    "https://raw.githubusercontent.com/openfootball/worldcup.json/master/2026/worldcup.json" \
    > "$WC_CACHE" || die "failed to fetch match data"
fi
echo "--- match data: $WC_CACHE ($(wc -c < "$WC_CACHE" | tr -d ' ') bytes)"

# ---------------------------------------------------------------------------
# Python: parse JSON → emit bash ARGS array + metadata
# ---------------------------------------------------------------------------
PTB_SH="/tmp/wc2026_ptb_args.sh"
python3 - "$WC_CACHE" "$PKG" "$NT" >"$PTB_SH" <<'PYEOF'
import json, sys, re
from datetime import datetime, timezone, timedelta

wc_file, PKG, NT = sys.argv[1], sys.argv[2], sys.argv[3]
with open(wc_file) as f:
    data = json.load(f)

all_matches = data['matches']
group_matches = [m for m in all_matches if m.get('group')]
ko_matches    = [m for m in all_matches if not m.get('group')]

# ---- Teams (48 real teams, ordered by first appearance in group matches) --
teams = []
seen = set()
for m in group_matches:
    for t in [m['team1'], m['team2']]:
        if t not in seen:
            seen.add(t)
            teams.append(t)
assert len(teams) == 48, f"Expected 48 teams, got {len(teams)}"
team_idx = {t: i for i, t in enumerate(teams)}

# ---- Parse kickoff timestamps to epoch-ms --------------------------------
_tz_re = re.compile(r'(\d+):(\d+)\s+UTC([+-])(\d+)')
def kickoff_ms(date_str, time_str):
    m = _tz_re.match(time_str)
    if not m:
        raise ValueError(f"Cannot parse time: {time_str!r}")
    h, mn = int(m.group(1)), int(m.group(2))
    sign = 1 if m.group(3) == '+' else -1
    tz = timezone(timedelta(hours=sign * int(m.group(4))))
    dt = datetime.fromisoformat(date_str).replace(hour=h, minute=mn, tzinfo=tz)
    return int(dt.timestamp() * 1000)

# ---- Rounds (7) -----------------------------------------------------------
# 0 Group Stage  (knockout=false)
# 1 Round of 32  (knockout=true)
# 2 Round of 16  (knockout=true)
# 3 Quarter-finals (knockout=true)
# 4 Semi-finals   (knockout=true)
# 5 3rd-place play-off (knockout=true)
# 6 Final         (knockout=true)
ROUNDS = [
    ("Group Stage",          "false"),
    ("Round of 32",          "true"),
    ("Round of 16",          "true"),
    ("Quarter-finals",       "true"),
    ("Semi-finals",          "true"),
    ("3rd-place play-off",   "true"),
    ("Final",                "true"),
]
ROUND_IDX = {
    "Group Stage": 0,
    "Round of 32": 1,
    "Round of 16": 2,
    "Quarter-final": 3,
    "Semi-final": 4,
    "Match for third place": 5,
    "Final": 6,
}
ROUND_WEIGHT = [1, 2, 3, 5, 8, 3, 13]   # group=1, R32=2, R16=3, QF=5, SF=8, 3rd=3, Final=13

def name_bytes(s):
    return "vector[" + ",".join(f"{ord(c)}u8" for c in s) + "]"

# ---- Group matches (sorted by kickoff, then original order) ---------------
def sort_key(m):
    return kickoff_ms(m['date'], m['time'])

sorted_group = sorted(group_matches, key=sort_key)

# ---- Knockout matches: by round, then by kickoff --------------------------
ko_order = ["Round of 32", "Round of 16", "Quarter-final", "Semi-final",
            "Match for third place", "Final"]
sorted_ko = []
for rname in ko_order:
    rmatches = [m for m in ko_matches if m['round'] == rname]
    sorted_ko.extend(sorted(rmatches, key=sort_key))

assert len(sorted_ko) == 32, f"Expected 32 knockout matches, got {len(sorted_ko)}"

all_ordered = sorted_group + sorted_ko   # 72 + 32 = 104
assert len(all_ordered) == 104

# Build a mapping from openfootball 1-indexed match number → our 0-indexed.
# openfootball labels knockout slots as "W<N>" where N is the match number
# in the FULL sequence (1-indexed over all 104 matches). Since group matches
# are sorted differently here we can't use positional equality — instead we
# parse the team1/team2 fields of knockout matches for WN references.
#
# Build: openfootball_order = original list order (1-indexed match numbers).
# R16/QF/SF/Final reference R32/R16/QF/SF results as "W<N>" where N is the
# sequential position in the original JSON (1-indexed). Group matches come
# first in openfootball (positions 1..72 total for 72 group matches but they
# are spread across matchdays). Knockout matches start at position 73.
#
# Strategy: number openfootball matches sequentially:
#   group matches (72, in original JSON order) → positions 1..72
#   R32 matches (16)      → positions 73..88
#   R16 matches (8)       → positions 89..96
#   QF  matches (4)       → positions 97..100
#   SF  matches (2)       → positions 101..102
#   3rd match (1)         → position 103
#   Final (1)             → position 104
#
# Our sorted order may differ from the original JSON order for group matches.
# For knockout matches the relative order within each round is the same.
# Build openfootball_pos → our_idx mapping.

of_group    = [m for m in all_matches if m.get('group')]              # 72
of_r32      = [m for m in all_matches if m.get('round') == 'Round of 32']   # 16
of_r16      = [m for m in all_matches if m.get('round') == 'Round of 16']   # 8
of_qf       = [m for m in all_matches if m.get('round') == 'Quarter-final'] # 4
of_sf       = [m for m in all_matches if m.get('round') == 'Semi-final']    # 2
of_3rd      = [m for m in all_matches if m.get('round') == 'Match for third place']  # 1
of_final    = [m for m in all_matches if m.get('round') == 'Final']          # 1

of_order = of_group + of_r32 + of_r16 + of_qf + of_sf + of_3rd + of_final
assert len(of_order) == 104

# Build lookup: (team1, team2) → openfootball 1-indexed position
of_pos = {(m['team1'], m['team2']): (i+1) for i, m in enumerate(of_order)}

# Build: openfootball_pos (1-indexed) → our sorted 0-indexed
of_to_our = {}
for our_idx, m in enumerate(all_ordered):
    key = (m['team1'], m['team2'])
    op = of_pos[key]
    of_to_our[op] = our_idx

# Parse bracket references from knockout match team1/team2 fields ("WN", "LN")
_wref = re.compile(r'^W(\d+)$')
brackets = []   # list of (from_our_idx, to_our_idx, slot)

for our_ko_idx, m in enumerate(sorted_ko):
    our_idx = 72 + our_ko_idx   # absolute match index
    for slot, team_ref in enumerate([m['team1'], m['team2']]):
        mw = _wref.match(team_ref)
        if mw:
            of_src = int(mw.group(1))
            from_our = of_to_our[of_src]
            brackets.append((from_our, our_idx, slot))
        # "LN" refs (3rd-place from SF losers) are intentionally skipped;
        # those slots stay NO_TEAM and the admin submits them via seeding.

# ---- Emit bash -----------------------------------------------------------
lines = []
lines.append(f'# Auto-generated by seed-actual-wc2026.sh — {len(teams)} teams, '
             f'{len(ROUNDS)} rounds, {len(all_ordered)} matches, {len(brackets)} bracket refs')
lines.append('declare -a ARGS=()')

# Teams
for i, name in enumerate(teams):
    lines.append(f'ARGS+=( --move-call "{PKG}::competition::new_team" '
                 f'"{name_bytes(name)}" --assign "t{i}" )')
team_refs = "[" + ",".join(f"t{i}" for i in range(len(teams))) + "]"
lines.append(f'ARGS+=( --make-move-vec "<{PKG}::competition::Team>" "{team_refs}" --assign teams )')

# Rounds
for ri, (rname, knockout) in enumerate(ROUNDS):
    lines.append(f'ARGS+=( --move-call "{PKG}::competition::new_round" '
                 f'"{name_bytes(rname)}" {knockout} --assign "r{ri}" )')
round_refs = "[" + ",".join(f"r{i}" for i in range(len(ROUNDS))) + "]"
lines.append(f'ARGS+=( --make-move-vec "<{PKG}::competition::Round>" "{round_refs}" --assign rounds )')

# Matches
for mi, m in enumerate(all_ordered):
    rname_of = m['round']
    # Map openfootball round name to our round index
    if rname_of.startswith('Matchday'):
        r_idx = 0
    else:
        r_idx = ROUND_IDX[rname_of]
    weight = ROUND_WEIGHT[r_idx]
    kick = kickoff_ms(m['date'], m['time'])
    if m.get('group'):
        home = team_idx[m['team1']]
        away = team_idx[m['team2']]
    else:
        home = NT
        away = NT
    lines.append(f'ARGS+=( --move-call "{PKG}::competition::new_match" '
                 f'{r_idx} {home} {away} {kick} {weight} --assign "m{mi}" )')
match_refs = "[" + ",".join(f"m{i}" for i in range(len(all_ordered))) + "]"
lines.append(f'ARGS+=( --make-move-vec "<{PKG}::competition::Match>" "{match_refs}" --assign matches )')

# Bracket refs
for bi, (frm, to, slot) in enumerate(brackets):
    lines.append(f'ARGS+=( --move-call "{PKG}::competition::new_bracket_ref" '
                 f'{frm} {to} {slot} --assign "b{bi}" )')
bracket_refs = "[" + ",".join(f"b{i}" for i in range(len(brackets))) + "]"
lines.append(f'ARGS+=( --make-move-vec "<{PKG}::competition::BracketRef>" "{bracket_refs}" --assign bracket )')

# create_competition call
lines.append(f'ARGS+=( --move-call "{PKG}::competition::create_competition" "@$BOOKIE_CAP" teams rounds matches bracket )')

# Metadata for assertions
lines.append(f'TEAM_COUNT={len(teams)}')
lines.append(f'ROUND_COUNT={len(ROUNDS)}')
lines.append(f'MATCH_COUNT={len(all_ordered)}')
lines.append(f'BRACKET_COUNT={len(brackets)}')

print('\n'.join(lines))
PYEOF

# Source the generated PTB args
# shellcheck source=/dev/null
source "$PTB_SH"

echo ""
echo "--- competition data -------------------------------------------------"
echo "    teams    : $TEAM_COUNT"
echo "    rounds   : $ROUND_COUNT"
echo "    matches  : $MATCH_COUNT"
echo "    brackets : $BRACKET_COUNT"
echo "    PTB args : ${#ARGS[@]}"

# ---------------------------------------------------------------------------
# create_competition (single PTB — freezes Competition)
# ---------------------------------------------------------------------------
echo ""
echo "--- create_competition (PTB) -----------------------------------------"
CC="$ARTIFACTS/wc2026-create-competition.json"
"$SUI" client ptb "${ARGS[@]}" --gas-budget "$GAS_BUDGET" --json \
  >"$CC" 2>"${CC}.err" || true
jq -e '.effects.status.status == "success"' "$CC" >/dev/null 2>&1 || {
  echo "----- create_competition PTB FAILED -----" >&2
  head -c 4000 "$CC" >&2; echo >&2
  head -c 2000 "${CC}.err" >&2; echo >&2
  die "create_competition failed"
}
COMP="$(jq -r '.objectChanges[]? | select(.type=="created") | select(.objectType|contains("::competition::Competition")) | .objectId' "$CC" | head -1)"
COMP_DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$CC")"
[[ "$COMP" == 0x* ]] || die "no Competition object in tx output"
echo "    Competition : $COMP"
echo "    digest      : $COMP_DIGEST"

# ---------------------------------------------------------------------------
# create_pool<SUI>
# ---------------------------------------------------------------------------
echo ""
echo "--- create_pool<SUI> -------------------------------------------------"
CP="$ARTIFACTS/wc2026-create-pool.json"
"$SUI" client ptb \
  --move-call "$PKG::pool::create_pool" "<0x2::sui::SUI>" "@$COMP" --assign cap \
  --move-call "0x2::tx_context::sender" --assign me \
  --transfer-objects "[cap]" me \
  --gas-budget "$CFG_BUDGET" --json >"$CP" 2>"${CP}.err" || true
jq -e '.effects.status.status == "success"' "$CP" >/dev/null 2>&1 || {
  echo "----- create_pool PTB FAILED -----" >&2
  head -c 2000 "$CP" >&2; echo >&2; head -c 1500 "${CP}.err" >&2; echo >&2
  die "create_pool failed"
}
POOL="$(jq -r '.objectChanges[]? | select(.type=="created") | select(.objectType|contains("::pool::Pool<")) | .objectId' "$CP" | head -1)"
POOL_CAP="$(jq -r '.objectChanges[]? | select(.type=="created") | select(.objectType|contains("::pool::PoolCap")) | .objectId' "$CP" | head -1)"
POOL_DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$CP")"
[[ "$POOL" == 0x* ]] || die "no Pool object in tx output"
[[ "$POOL_CAP" == 0x* ]] || die "no PoolCap object in tx output"
echo "    Pool    : $POOL"
echo "    PoolCap : $POOL_CAP"
echo "    digest  : $POOL_DIGEST"

# ---------------------------------------------------------------------------
# set_entry_fee + set_distribution
# ---------------------------------------------------------------------------
echo ""
echo "--- configure entry_fee + distribution -------------------------------"
dist_vec="[$(IFS=,; echo "${DIST_BPS[*]}")]"
CFG="$ARTIFACTS/wc2026-config.json"
"$SUI" client ptb \
  --move-call "$PKG::pool::set_entry_fee" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "$ENTRY_FEE" \
  --make-move-vec "<u64>" "$dist_vec" --assign dist \
  --move-call "$PKG::pool::set_distribution" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" dist \
  --gas-budget "$CFG_BUDGET" --json >"$CFG" 2>"${CFG}.err" || true
jq -e '.effects.status.status == "success"' "$CFG" >/dev/null 2>&1 || {
  echo "----- config PTB FAILED -----" >&2
  head -c 2000 "$CFG" >&2; echo >&2; head -c 1500 "${CFG}.err" >&2; echo >&2
  die "configure PTB failed"
}
CFG_DIGEST="$(jq -r '.digest // .effects.transactionDigest // empty' "$CFG")"
echo "    entry_fee    : $ENTRY_FEE MIST (0.1 SUI)"
echo "    distribution : ${DIST_BPS[*]} bps (50/30/20)"
echo "    digest       : $CFG_DIGEST"

# ---------------------------------------------------------------------------
# activate (optional, off by default — pool must be activated before betting)
# ---------------------------------------------------------------------------
if [[ "${ACTIVATE:-0}" == "1" ]]; then
  echo ""
  echo "--- activate ---------------------------------------------------------"
  ACT="$ARTIFACTS/wc2026-activate.json"
  "$SUI" client ptb \
    --move-call "$PKG::pool::activate" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" \
    "@0x6" \
    --gas-budget "$CFG_BUDGET" --json >"$ACT" 2>"${ACT}.err" || true
  jq -e '.effects.status.status == "success"' "$ACT" >/dev/null 2>&1 || {
    echo "WARN: activate failed (pool may already be active or first round not open yet)" >&2
  }
  echo "    pool activated"
fi

# ---------------------------------------------------------------------------
# Write artifact
# ---------------------------------------------------------------------------
OUT="$ARTIFACTS/wc2026-actual.json"
jq -n \
  --arg packageId "$PKG" \
  --arg competitionId "$COMP" \
  --arg poolId "$POOL" \
  --arg poolCap "$POOL_CAP" \
  --arg bookieCap "$BOOKIE_CAP" \
  --arg upgradeCap "$(jq -r '.upgradeCap // empty' "$DEPLOY")" \
  --argjson teamCount "$TEAM_COUNT" \
  --argjson matchCount "$MATCH_COUNT" \
  --arg source "openfootball/worldcup.json 2026" \
  '{packageId:$packageId,competitionId:$competitionId,poolId:$poolId,
    poolCap:$poolCap,bookieCap:$bookieCap,upgradeCap:$upgradeCap,
    meta:{source:$source,teams:$teamCount,matches:$matchCount}}' \
  > "$OUT"
echo ""
echo "--- artifact ---------------------------------------------------------"
echo "    $OUT"
cat "$OUT"

# Optionally overwrite deployment.json so the frontend uses this pool
if [[ "${UPDATE_DEPLOY:-0}" == "1" ]]; then
  cp "$DEPLOY" "${DEPLOY}.bak"
  jq --arg competitionId "$COMP" \
     --arg poolId "$POOL" \
     --arg poolCap "$POOL_CAP" \
     '. + {competitionId:$competitionId,poolId:$poolId,poolCap:$poolCap}' \
     "$DEPLOY" > "${DEPLOY}.tmp" && mv "${DEPLOY}.tmp" "$DEPLOY"
  echo ""
  echo "    deployment.json updated (backup: ${DEPLOY}.bak)"
fi

echo ""
echo "==================================================================="
echo "  Done."
echo "  To activate the pool before participants register, run:"
echo "    ACTIVATE=1 bash scripts/seed-actual-wc2026.sh"
echo "  Or manually:"
echo "    sui client call --package $PKG --module pool --function activate \\"
echo "      --args $POOL $POOL_CAP 0x6"
echo "==================================================================="

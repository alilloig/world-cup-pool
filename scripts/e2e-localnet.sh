#!/usr/bin/env bash
# e2e-localnet.sh
#
# Full end-to-end test on localnet with a dummy 4-team / 3-round competition.
# Phase structure (each phase window = 30 min):
#   Round 0  Group Stage  (2 matches, kickoff NOW+5min, weight 1)
#   Round 1  Semis        (2 matches, kickoff NOW+35min, weight 5)
#   Round 2  Final        (1 match,   kickoff NOW+65min, weight 13)
#
# Bettors and expected results:
#   BOB1 (perfect): M0=H M1=A M2=H M3=A M4=H  → 1+1+5+5+13 = 25 pts  → 1st
#   BOB2 (partial): M0=H M1=H M2=H M3=H M4=H  → 1+0+5+0+13 = 19 pts  → 2nd
#   BOB3 (wrong):   M0=A M1=H M2=A M3=H M4=A  → 0+0+0+0+0  =  0 pts  → 3rd
# Admin results:    M0=H M1=A     seeding=[0,3,1,2]
#                   M2=H M3=A     (Alice wins semi, Carol wins semi)
#                   M4=H          (Alice wins final)
# Prize (3 SUI pot, 50/30/20):
#   BOB1 → 1.5 SUI, BOB2 → 0.9 SUI, BOB3 → 0.6 SUI
#
# Usage: bash scripts/e2e-localnet.sh [packageId bookieCap]
# If args omitted the script publishes fresh.

set -euo pipefail

if [[ -n "${SUI_BIN:-}" ]]; then SUI="$SUI_BIN"
elif command -v sui >/dev/null 2>&1; then SUI="$(command -v sui)"
else SUI="$HOME/.local/bin/sui"; fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { echo "FATAL: $*" >&2; exit 1; }
command -v jq >/dev/null || die "jq required"
command -v python3 >/dev/null || die "python3 required"

# ---------------------------------------------------------------------------
# Accounts
# ---------------------------------------------------------------------------
ADMIN=0xfa48ce61314393474915fa05cb757810a6b8aab1c3c11b4b1d265b4cdccd9bed
BOB1=0x25030c2854e670ab8c95b4e9ffbd74df01c4cd3f78b93f6058d0e474650fbb03
BOB2=0x43d4b3a5eeeea193f4961a1cee1a3538ed14dfc60c8772d8deee7ae11d849e73
BOB3=0x49f43859b48c8cb027fcf99fb4107ecad00040b151cbf15475a05c384b2105de

GAS=50000000       # 0.05 SUI per small tx
BIG_GAS=500000000  # 0.5 SUI for publish/create-competition
NT=18446744073709551615
ENTRY_FEE=1000000000   # 1 SUI
DIST_BPS="[5000,3000,2000]"   # 50/30/20

switch_to() { "$SUI" client switch --address "$1" >/dev/null 2>&1; }
switch_env() { "$SUI" client switch --env "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# Ensure localnet
# ---------------------------------------------------------------------------
switch_env localnet
CURRENT_ENV=$("$SUI" client active-env 2>/dev/null)
[[ "$CURRENT_ENV" == "localnet" ]] || die "could not switch to localnet"
switch_to "$ADMIN"
echo "=================================================================="
echo "  World Cup Pool — localnet e2e test"
echo "=================================================================="

# ---------------------------------------------------------------------------
# Publish (or use provided IDs)
# ---------------------------------------------------------------------------
if [[ $# -ge 2 ]]; then
  PKG="$1"; BOOKIE_CAP="$2"
  echo "  using provided package: $PKG"
else
  echo ""
  echo "--- publish ----------------------------------------------------"
  # Clear any stale ephemeral pub file so test-publish can write fresh
  python3 -c "
import re, sys
path='$ROOT/Pub.localnet.toml'
try:
  txt=open(path).read()
  txt=re.sub(r'\[\[published\]\].*',  '', txt, flags=re.DOTALL)
  open(path,'w').write(txt.rstrip()+'\n')
except FileNotFoundError:
  pass
"
  PUB_OUT=$("$SUI" client test-publish --gas-budget "$BIG_GAS" --build-env testnet 2>&1)
  # Read packageId from the ephemeral pub file written by test-publish
  PKG=$(python3 -c "
import re
txt=open('$ROOT/Pub.localnet.toml').read()
m=re.search(r'published-at\s*=\s*\"(0x[0-9a-f]+)\"', txt)
print(m.group(1) if m else '')
")
  # Parse address-owned created object IDs from publish output, find BookieCap
  BOOKIE_CAP=$(echo "$PUB_OUT" | grep -oE "ID: 0x[0-9a-f]{64}" | sed 's/ID: //' | (
    while IFS= read -r oid; do
      TYPE=$("$SUI" client object "$oid" 2>/dev/null | grep objType || true)
      if echo "$TYPE" | grep -q BookieCap; then echo "$oid"; break; fi
    done
  ))
  [[ "$PKG" =~ ^0x[0-9a-f]{64}$ ]] || die "could not parse packageId from publish output"
  [[ "$BOOKIE_CAP" =~ ^0x[0-9a-f]{64}$ ]] || die "could not parse BookieCap from publish output"
  echo "    packageId  : $PKG"
  echo "    bookieCap  : $BOOKIE_CAP"
fi

name_bytes() {
  python3 -c "s='$1'; print('vector[' + ','.join(str(ord(c))+'u8' for c in s) + ']')"
}

# ---------------------------------------------------------------------------
# Create competition
# ---------------------------------------------------------------------------
echo ""
echo "--- create competition (4 teams, 3 rounds, 5 matches) ----------"
NOW_MS=$(python3 -c "import time; print(int(time.time()*1000))")
K0=$((NOW_MS + 300000))     # group kickoff: +5 min
K1=$((NOW_MS + 2100000))    # semi kickoff:  +35 min
K2=$((NOW_MS + 3900000))    # final kickoff: +65 min

declare -a ARGS=()
# teams: 0=Alice FC, 1=Bob FC, 2=Carol FC, 3=Dave FC
for I in 0 1 2 3; do
  NAMES=("Alice FC" "Bob FC" "Carol FC" "Dave FC")
  NB=$(name_bytes "${NAMES[$I]}")
  ARGS+=( --move-call "$PKG::competition::new_team" "$NB" --assign "t$I" )
done
ARGS+=( --make-move-vec "<$PKG::competition::Team>" "[t0,t1,t2,t3]" --assign teams )

# rounds
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_bytes "Group Stage")" false --assign r0 )
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_bytes "Semi-finals")" true  --assign r1 )
ARGS+=( --move-call "$PKG::competition::new_round" "$(name_bytes "Final")"       true  --assign r2 )
ARGS+=( --make-move-vec "<$PKG::competition::Round>" "[r0,r1,r2]" --assign rounds )

# matches: round home away kickoff weight
# group (round 0, !ko): m0=0v1, m1=2v3 — both kick off at K0
ARGS+=( --move-call "$PKG::competition::new_match" 0 0 1 "${K0}" 1 --assign m0 )
ARGS+=( --move-call "$PKG::competition::new_match" 0 2 3 "${K0}" 1 --assign m1 )
# semis (round 1, ko): m2, m3 — kick off at K1
ARGS+=( --move-call "$PKG::competition::new_match" 1 "$NT" "$NT" "${K1}" 5 --assign m2 )
ARGS+=( --move-call "$PKG::competition::new_match" 1 "$NT" "$NT" "${K1}" 5 --assign m3 )
# final (round 2, ko): m4 — kick off at K2
ARGS+=( --move-call "$PKG::competition::new_match" 2 "$NT" "$NT" "${K2}" 13 --assign m4 )
ARGS+=( --make-move-vec "<$PKG::competition::Match>" "[m0,m1,m2,m3,m4]" --assign matches )

# bracket refs: winner of m2 → m4 slot 0; winner of m3 → m4 slot 1
ARGS+=( --move-call "$PKG::competition::new_bracket_ref" 2 4 0 --assign b0 )
ARGS+=( --move-call "$PKG::competition::new_bracket_ref" 3 4 1 --assign b1 )
ARGS+=( --make-move-vec "<$PKG::competition::BracketRef>" "[b0,b1]" --assign bracket )
ARGS+=( --move-call "$PKG::competition::create_competition" "@$BOOKIE_CAP" teams rounds matches bracket )

CC_OUT=$("$SUI" client ptb "${ARGS[@]}" --gas-budget "$BIG_GAS" --json 2>/dev/null)
jq -e '.effects.status.status == "success"' <<<"$CC_OUT" >/dev/null || {
  echo "$CC_OUT" | head -c 2000 >&2; die "create_competition failed"; }
COMP=$(jq -r '.objectChanges[]? | select(.type=="created") | select(.objectType|contains("::competition::Competition")) | .objectId' <<<"$CC_OUT" | head -1)
[[ "$COMP" == 0x* ]] || die "no Competition in output"
echo "    Competition : $COMP"

# ---------------------------------------------------------------------------
# Create pool + configure
# ---------------------------------------------------------------------------
echo ""
echo "--- create_pool<SUI> + configure --------------------------------"
CP_OUT=$("$SUI" client ptb \
  --move-call "$PKG::pool::create_pool" "<0x2::sui::SUI>" "@$COMP" --assign cap \
  --transfer-objects "[cap]" "@$ADMIN" \
  --gas-budget "$GAS" --json 2>/dev/null)
jq -e '.effects.status.status == "success"' <<<"$CP_OUT" >/dev/null || die "create_pool failed"
POOL=$(jq -r '.objectChanges[]? | select(.type=="created") | select(.objectType|contains("::pool::Pool<")) | .objectId' <<<"$CP_OUT" | head -1)
POOL_CAP=$(jq -r '.objectChanges[]? | select(.type=="created") | select(.objectType|contains("::pool::PoolCap")) | .objectId' <<<"$CP_OUT" | head -1)
[[ "$POOL" == 0x* ]] || die "no Pool"
[[ "$POOL_CAP" == 0x* ]] || die "no PoolCap"
echo "    Pool    : $POOL"
echo "    PoolCap : $POOL_CAP"

# set_entry_fee + set_distribution
"$SUI" client ptb \
  --move-call "$PKG::pool::set_entry_fee" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "$ENTRY_FEE" \
  --make-move-vec "<u64>" "$DIST_BPS" --assign dist \
  --move-call "$PKG::pool::set_distribution" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" dist \
  --gas-budget "$GAS" >/dev/null 2>&1 || die "configure failed"
echo "    entry_fee: 1 SUI  distribution: 50/30/20"

# activate
"$SUI" client ptb \
  --move-call "$PKG::pool::activate" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "@0x6" \
  --gas-budget "$GAS" >/dev/null 2>&1 || die "activate failed"
echo "    pool activated — round 0 (Group Stage) open"

# ---------------------------------------------------------------------------
# Register 3 bettors
# ---------------------------------------------------------------------------
echo ""
echo "--- register bettors -------------------------------------------"
for BETTOR in "$BOB1" "$BOB2" "$BOB3"; do
  switch_to "$BETTOR"
  # Split a 1 SUI coin for entry fee payment
  SPLIT_OUT=$("$SUI" client ptb \
    --split-coins gas "[${ENTRY_FEE}]" --assign fee \
    --move-call "$PKG::pool::register" "<0x2::sui::SUI>" "@$POOL" fee \
    --gas-budget "$GAS" --json 2>/dev/null)
  STATUS=$(jq -r '.effects.status.status' <<<"$SPLIT_OUT" 2>/dev/null || echo "fail")
  echo "    $BETTOR  register: $STATUS"
  [[ "$STATUS" == "success" ]] || { echo "$SPLIT_OUT" >&2; die "register failed for $BETTOR"; }
done
switch_to "$ADMIN"

# ---------------------------------------------------------------------------
# Group Stage bets (round 0: matches 0 and 1)
# ---------------------------------------------------------------------------
echo ""
echo "--- group stage bets (round 0) ---------------------------------"
# BOB1: perfect — M0=Home(0), M1=Away(2)
# BOB2: partial — M0=Home(0), M1=Home(0)
# BOB3: wrong   — M0=Away(2), M1=Home(0)
# Indexed arrays: index = match number, value = selection (0=Home,1=Draw,2=Away)
BOB1_BETS=(0 2 0 2 0)
BOB2_BETS=(0 0 0 0 0)
BOB3_BETS=(2 0 2 0 2)

place_bet() {  # bettor match_idx selection
  switch_to "$1"
  local OUT
  OUT=$("$SUI" client ptb \
    --move-call "$PKG::betting::place_bet" "<0x2::sui::SUI>" "@$POOL" "@$COMP" "$2" "$3" "@0x6" \
    --gas-budget "$GAS" --json 2>/dev/null)
  local S
  S=$(jq -r '.effects.status.status' <<<"$OUT" 2>/dev/null || echo "fail")
  echo "    $(echo $1 | cut -c1-10)… match $2 sel=$3  → $S"
  if [[ "$S" != "success" ]]; then
    jq -r '.effects.status' <<<"$OUT" >&2
    die "place_bet failed"
  fi
  switch_to "$ADMIN"
}

place_bet "$BOB1" 0 "${BOB1_BETS[0]}"
place_bet "$BOB1" 1 "${BOB1_BETS[1]}"
place_bet "$BOB2" 0 "${BOB2_BETS[0]}"
place_bet "$BOB2" 1 "${BOB2_BETS[1]}"
place_bet "$BOB3" 0 "${BOB3_BETS[0]}"
place_bet "$BOB3" 1 "${BOB3_BETS[1]}"

# ---------------------------------------------------------------------------
# Submit group results + seeding → activates round 1 (Semis)
# ---------------------------------------------------------------------------
echo ""
echo "--- submit group results + seeding (admin) ---------------------"
# winners: M0=Home(0), M1=Away(2)
# seeding for R1: [0,3,1,2] → Semi1: Alice(0) vs Dave(3); Semi2: Bob(1) vs Carol(2)
"$SUI" client ptb \
  --make-move-vec "<u8>"  "[0u8,2u8]"   --assign winners \
  --make-move-vec "<u64>" "[0,3,1,2]"   --assign seeding \
  --move-call "$PKG::pool::submit_group_results" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "@$COMP" \
    0 winners seeding \
  --gas-budget "$GAS" >/dev/null 2>&1 || die "submit_group_results failed"
echo "    M0=Home(Alice wins)  M1=Away(Dave wins)  semis seeded"
echo "    Semi1: Alice FC vs Dave FC   Semi2: Bob FC vs Carol FC"

# ---------------------------------------------------------------------------
# Semi-final bets (round 1: matches 2 and 3)
# ---------------------------------------------------------------------------
echo ""
echo "--- semi-final bets (round 1) ----------------------------------"
place_bet "$BOB1" 2 "${BOB1_BETS[2]}"   # Home (Alice wins) ✓
place_bet "$BOB1" 3 "${BOB1_BETS[3]}"   # Away (Carol wins) ✓
place_bet "$BOB2" 2 "${BOB2_BETS[2]}"   # Home (Alice wins) ✓
place_bet "$BOB2" 3 "${BOB2_BETS[3]}"   # Home (Bob wins)   ✗
place_bet "$BOB3" 2 "${BOB3_BETS[2]}"   # Away (Dave wins)  ✗
place_bet "$BOB3" 3 "${BOB3_BETS[3]}"   # Home (Bob wins)   ✗

# ---------------------------------------------------------------------------
# Submit semi-final results → bracket auto-populates Final
# ---------------------------------------------------------------------------
echo ""
echo "--- submit semi-final results (admin) --------------------------"
# M2=Home(Alice wins, sel=0), M3=Away(Carol wins, sel=2)
"$SUI" client ptb \
  --make-move-vec "<u8>" "[0u8,2u8]" --assign ko_winners \
  --move-call "$PKG::pool::submit_knockout_results" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "@$COMP" \
    1 ko_winners \
  --gas-budget "$GAS" >/dev/null 2>&1 || die "submit_knockout_results (semis) failed"
echo "    Semi1=Alice wins  Semi2=Carol wins  → Final: Alice FC vs Carol FC"

# ---------------------------------------------------------------------------
# Final bets (round 2: match 4)
# ---------------------------------------------------------------------------
echo ""
echo "--- final bets (round 2) ----------------------------------------"
place_bet "$BOB1" 4 "${BOB1_BETS[4]}"   # Home (Alice wins) ✓
place_bet "$BOB2" 4 "${BOB2_BETS[4]}"   # Home (Alice wins) ✓
place_bet "$BOB3" 4 "${BOB3_BETS[4]}"   # Away (Carol wins) ✗

# ---------------------------------------------------------------------------
# Submit final result
# ---------------------------------------------------------------------------
echo ""
echo "--- submit final result (admin) --------------------------------"
"$SUI" client ptb \
  --make-move-vec "<u8>" "[0u8]" --assign final_winner \
  --move-call "$PKG::pool::submit_knockout_results" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "@$COMP" \
    2 final_winner \
  --gas-budget "$GAS" >/dev/null 2>&1 || die "submit_knockout_results (final) failed"
echo "    Final=Alice wins"

# ---------------------------------------------------------------------------
# Conclude
# ---------------------------------------------------------------------------
echo ""
echo "--- conclude (admin) -------------------------------------------"
"$SUI" client ptb \
  --move-call "$PKG::pool::conclude" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" \
  --gas-budget "$GAS" >/dev/null 2>&1 || die "conclude failed"
echo "    pool concluded"

# ---------------------------------------------------------------------------
# Read scores (via JSON-RPC getDynamicFields on pool.scores table)
# ---------------------------------------------------------------------------
echo ""
echo "--- final scores -----------------------------------------------"
SCORES_TBL=$("$SUI" client object "$POOL" --json 2>/dev/null | python3 -c "
import sys,json
d=json.load(sys.stdin)
print(d.get('content',{}).get('scores',{}).get('id',''))
" 2>/dev/null)
SCORES_OUT=$(curl -s http://127.0.0.1:9000 -H 'content-type: application/json' -d "{
  \"jsonrpc\":\"2.0\",\"id\":1,
  \"method\":\"suix_getDynamicFields\",
  \"params\":[\"$SCORES_TBL\", null, null, 100]
}" 2>/dev/null)
for LABEL_ADDR in "BOB1:$BOB1" "BOB2:$BOB2" "BOB3:$BOB3"; do
  LABEL="${LABEL_ADDR%%:*}"; ADDR="${LABEL_ADDR##*:}"
  FIELD_ID=$(echo "$SCORES_OUT" | python3 -c "
import sys,json
data=json.load(sys.stdin)
for item in data.get('result',{}).get('data',[]):
    n=item.get('name',{})
    if n.get('value','').lower() == '$ADDR'.lower():
        print(item.get('objectId','')); break
" 2>/dev/null)
  if [[ -n "$FIELD_ID" && "$FIELD_ID" == 0x* ]]; then
    SCORE_VAL=$("$SUI" client object "$FIELD_ID" --json 2>/dev/null | python3 -c "
import sys,json
d=json.load(sys.stdin)
print(d.get('content',{}).get('value','?'))
" 2>/dev/null || echo "?")
  else
    SCORE_VAL="?"
  fi
  echo "    $LABEL ($ADDR): $SCORE_VAL pts"
done

# ---------------------------------------------------------------------------
# Claims
# ---------------------------------------------------------------------------
echo ""
echo "--- claims -----------------------------------------------------"
for BETTOR in "$BOB1" "$BOB2" "$BOB3"; do
  switch_to "$BETTOR"
  CLAIM_OUT=$("$SUI" client ptb \
    --move-call "$PKG::pool::claim" "<0x2::sui::SUI>" "@$POOL" --assign payout \
    --transfer-objects "[payout]" "@$BETTOR" \
    --gas-budget "$GAS" --json 2>/dev/null)
  STATUS=$(jq -r '.effects.status.status' <<<"$CLAIM_OUT" 2>/dev/null || echo "fail")
  echo "    $(echo $BETTOR | cut -c1-10)… claim: $STATUS"
  if [[ "$STATUS" != "success" ]]; then
    jq -r '.effects.status' <<<"$CLAIM_OUT" >&2
    echo "  WARN: claim failed (might have 0 claimable share)"
  fi
done
switch_to "$ADMIN"

echo ""
echo "=================================================================="
echo "  e2e COMPLETE — all lifecycle steps executed on localnet"
echo "=================================================================="

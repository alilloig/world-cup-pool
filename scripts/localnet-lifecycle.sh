#!/usr/bin/env bash
#
# localnet-lifecycle.sh — Code Forge cycle C4 integration runner.
#
# Publishes the `world_cup_pool` package to a running localnet and PTB-drives the
# FULL competition lifecycle end-to-end (AC-001 .. AC-010), asserting on real
# on-chain state at every step. Exits 0 only if every assertion passes.
#
# Prerequisites (see scripts/ptb/README.md):
#   * sui CLI on PATH (tested with 1.69.2), jq
#   * a localnet RPC at http://127.0.0.1:9000 with a `localnet` env configured
#   * a faucet at http://127.0.0.1:9123 (POST /v1/gas)
#   * an active, funded address (the script funds extra addresses from the faucet)
#
# The script is idempotent: each run does a fresh `test-publish` (new package id),
# generates a fresh secondary participant address, and never relies on prior state.
#
set -euo pipefail

# ----------------------------------------------------------------------------
# Configuration
# ----------------------------------------------------------------------------
# Resolve the sui binary: honor an explicit SUI_BIN override, else prefer the
# one on PATH, falling back to ~/.local/bin/sui only if PATH has none.
if [[ -n "${SUI_BIN:-}" ]]; then
  SUI="$SUI_BIN"
elif command -v sui >/dev/null 2>&1; then
  SUI="$(command -v sui)"
else
  SUI="$HOME/.local/bin/sui"
fi
RPC="http://127.0.0.1:9000"
FAUCET="http://127.0.0.1:9123/v1/gas"
GAS_BUDGET=200000000          # 0.2 SUI ceiling per tx
PUBLISH_BUDGET=500000000      # publish is heavier
FEE=100000000                 # entry fee: 0.1 SUI in MIST
NT=18446744073709551615       # competition::no_team() sentinel (u64::MAX)
WINDOW_OFFSET_MS=3600000      # 1h: group kickoff far enough out that the bet window stays open
FINAL_OFFSET_MS=7200000       # 2h: final kickoff
PAST_OFFSET_MS=100000         # kickoff 100s in the past, for the closed-window rejection check
GROUP_WEIGHT=1                # points a correct group-stage bet is worth
FINAL_WEIGHT=13              # points a correct final (knockout) bet is worth

# ----------------------------------------------------------------------------
# Assertion harness
# ----------------------------------------------------------------------------
ASSERTIONS_PASSED=0
ASSERTIONS_TOTAL=0

fail() {
  echo ""
  echo "==================================================================="
  echo "FAIL: $*"
  echo "Assertions passed: ${ASSERTIONS_PASSED}/${ASSERTIONS_TOTAL}"
  echo "==================================================================="
  exit 1
}

# assert_eq <id> <label> <expected> <actual>
assert_eq() {
  local id="$1" label="$2" expected="$3" actual="$4"
  ASSERTIONS_TOTAL=$((ASSERTIONS_TOTAL + 1))
  if [[ "$expected" == "$actual" ]]; then
    ASSERTIONS_PASSED=$((ASSERTIONS_PASSED + 1))
    echo "[${id}] ${label}=${actual} expected=${expected} OK"
  else
    fail "[${id}] ${label}: expected=${expected} actual=${actual}"
  fi
}

# assert_true <id> <label> <condition-cmd...> — passes if cmd exits 0
assert_true() {
  local id="$1" label="$2"; shift 2
  ASSERTIONS_TOTAL=$((ASSERTIONS_TOTAL + 1))
  if "$@"; then
    ASSERTIONS_PASSED=$((ASSERTIONS_PASSED + 1))
    echo "[${id}] ${label} OK"
  else
    fail "[${id}] ${label}: condition failed ($*)"
  fi
}

le() { [[ "$1" -le "$2" ]]; }

# ----------------------------------------------------------------------------
# PTB / RPC helpers
# ----------------------------------------------------------------------------
WORK="$(mktemp -d)"
ADMIN=""   # populated in Phase 0; the trap restores it so an early exit never
           # leaves the user switched onto the throwaway BOB key.
cleanup() {
  rm -rf "$WORK"
  if [[ -n "$ADMIN" ]]; then
    "$SUI" client switch --address "$ADMIN" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# ptb_ok <outfile> <ptb args...> — run a ptb; require effects.status.status==success.
ptb_ok() {
  local out="$1"; shift
  "$SUI" client ptb "$@" --gas-budget "$GAS_BUDGET" --json >"$out" 2>"${out}.err" || true
  if ! jq -e '.effects.status.status == "success"' "$out" >/dev/null 2>&1; then
    echo "----- ptb FAILED (expected success) -----" >&2
    head -c 1500 "$out" >&2; echo >&2
    head -c 800 "${out}.err" >&2; echo >&2
    return 1
  fi
  return 0
}

# ptb_aborts <expected-code> <ptb args...> — run a ptb that is expected to abort
# with a SPECIFIC Move abort code. Returns 0 iff the tx did NOT succeed AND the
# failure is a Move abort carrying exactly <expected-code>.
#
# On a Move abort the sui 1.69.2 CLI ignores `--json` and prints a human string
# (to stdout) of the form:
#   Error executing transaction '<digest>': 2nd command aborted within function
#   '<pkg>::pool::set_distribution' at instruction 86 with code 4
# i.e. there is NO machine-readable JSON for the abort — the abort code is the
# integer after the literal "with code". We therefore: (1) treat the run as a
# success only if the output parses as JSON with status==success, else it failed;
# (2) require the failure text to carry the "aborted within function" signature
# (so a build/RPC error is NOT mistaken for a Move abort); (3) extract the code
# after "with code N". We assert BOTH the abort signature and the exact code, so
# a vacuous pass (any failure) cannot slip through.
ptb_aborts() {
  local want="$1"; shift
  local out="${WORK}/abort.json"
  "$SUI" client ptb "$@" --gas-budget "$GAS_BUDGET" --json >"$out" 2>"${out}.err" || true

  if jq -e '.effects.status.status == "success"' "$out" >/dev/null 2>&1; then
    echo "----- ptb UNEXPECTEDLY SUCCEEDED (expected abort code ${want}) -----" >&2
    head -c 800 "$out" >&2; echo >&2
    return 1
  fi

  # Combine stdout (where the CLI prints the abort line) + stderr.
  local err_text
  err_text="$(cat "$out" "${out}.err" 2>/dev/null)"

  # Require the Move-abort signature — guards against build/dependency/RPC errors
  # being silently accepted as a "Move abort".
  if ! grep -q 'aborted within function' <<<"$err_text"; then
    echo "----- ptb failed but NOT via a Move abort (expected code ${want}) -----" >&2
    head -c 800 <<<"$err_text" >&2; echo >&2
    return 1
  fi

  # Extract the code after "with code N".
  local got
  got="$(grep -oE 'with code [0-9]+' <<<"$err_text" | grep -oE '[0-9]+' | head -1)"

  if [[ "$got" != "$want" ]]; then
    echo "----- ptb aborted with WRONG code: got=${got:-<none>} want=${want} -----" >&2
    head -c 800 <<<"$err_text" >&2; echo >&2
    return 1
  fi
  return 0
}

# created_id <json> <type-substring> — first created objectId whose objectType contains the substring
created_id() {
  jq -r --arg t "$2" '.objectChanges[]? | select(.type=="created") | select(.objectType|contains($t)) | .objectId' "$1" | head -1
}

# clock_now_ms — current 0x6 clock timestamp in ms
clock_now_ms() {
  "$SUI" client object 0x6 --json 2>/dev/null | jq -r '(.content.fields.timestamp_ms // .content.timestamp_ms)'
}

# --- On-chain state readers -------------------------------------------------
# `sui client ptb --dev-inspect` does not emit machine-readable return values
# (it ignores --json and prints a human table), so we read state directly from
# object JSON instead. Pool struct fields are inlined; Table-backed maps
# (scores, payouts, slots) are dynamic fields under the table's UID, which we
# walk and match by key. Tables here hold at most a handful of entries.

# pool_field <pool-id> <field> — read a top-level Pool struct field as a number.
# Coerces u8-rendered-as-float (e.g. "0.0") to an integer.
pool_field() {
  "$SUI" client object "$1" --json 2>/dev/null \
    | jq -r --arg f "$2" '(.content.fields[$f] // .content[$f]) | if type=="number" then (.|floor|tostring) else tostring end'
}

# table_id <pool-id> <table-field> — the UID of a Table-typed Pool field.
table_id() {
  "$SUI" client object "$1" --json 2>/dev/null \
    | jq -r --arg f "$2" '(.content.fields[$f] // .content[$f]).id'
}

# _df_field_ids <table-id> — list the fieldId of every dynamic field under a Table.
_df_field_ids() {
  "$SUI" client dynamic-field "$1" --json 2>/dev/null \
    | jq -r '.dynamicFields[]?.fieldId'
}

# table_get <table-id> <key-as-json> — fetch the dynamic-field whose decoded
# `name` equals <key> and print its `value` (as a compact JSON scalar/struct).
# <key> is matched against the field object's `.content.name` via jq equality.
table_get() {
  local tid="$1" key="$2" fid
  for fid in $(_df_field_ids "$tid"); do
    local nm val
    nm="$("$SUI" client object "$fid" --json 2>/dev/null | jq -c '(.content.fields.name // .content.name)')"
    if [[ "$nm" == "$key" ]]; then
      "$SUI" client object "$fid" --json 2>/dev/null | jq -c '(.content.fields.value // .content.value)'
      return 0
    fi
  done
  echo ""   # not found
}

# score_of <pool-id> <addr> — participant's accrued score (0 if absent).
score_of() {
  local v; v="$(table_get "$(table_id "$1" scores)" "\"$2\"")"
  [[ -n "$v" && "$v" != "null" ]] && echo "$v" | tr -d '"' || echo 0
}

# payout_field <pool-id> <addr> <record-field> — read a ParticipantRecord field
# (score|rank|claimable|claimed) from the payouts table (empty if no record).
payout_field() {
  local v; v="$(table_get "$(table_id "$1" payouts)" "\"$2\"")"
  if [[ -z "$v" || "$v" == "null" ]]; then echo ""; return; fi
  echo "$v" | jq -r --arg f "$3" '.fields[$f] // .[$f] // empty' 2>/dev/null \
    || echo "$v" | jq -r --arg f "$3" '.[$f] // empty'
}

# slot_team <pool-id> <match-idx> <which> — populated team index at slot, or "".
# slots is a Table<u64, vector<u64>>; u64 keys render as quoted strings in JSON.
slot_team() {
  local v; v="$(table_get "$(table_id "$1" slots)" "\"$2\"")"
  [[ -z "$v" || "$v" == "null" ]] && { echo ""; return; }
  echo "$v" | jq -r --argjson w "$3" '.[$w]'
}

# round_status <pool-id> <round-idx> — mirrors pool::round_status: 0=Locked,
# 1=Open, 2=Resolved, computed from on-chain state + current_round.
round_status() {
  local state cur
  state="$(pool_field "$1" state)"
  cur="$(pool_field "$1" current_round)"
  if [[ "$state" == "0" ]]; then echo 0           # CONFIGURING -> Locked
  elif [[ "$2" -lt "$cur" ]]; then echo 2         # Resolved
  elif [[ "$2" -eq "$cur" ]]; then echo 1         # Open
  else echo 0; fi                                  # future -> Locked
}

# ----------------------------------------------------------------------------
# 0. Environment
# ----------------------------------------------------------------------------
echo "==================================================================="
echo "World Cup Pool — localnet lifecycle integration (cycle C4)"
echo "==================================================================="

[[ -x "$SUI" ]] || fail "sui binary not found at $SUI"
command -v jq >/dev/null || fail "jq not found"

"$SUI" client switch --env localnet >/dev/null 2>&1 || fail "could not switch to localnet env"
ADMIN="$("$SUI" client active-address)"
echo "Localnet RPC : $RPC"
echo "Admin address: $ADMIN"

# Fund admin if needed.
curl -s -X POST "$FAUCET" -H 'Content-Type: application/json' \
  -d "{\"FixedAmountRequest\":{\"recipient\":\"$ADMIN\"}}" >/dev/null 2>&1 || true

# ----------------------------------------------------------------------------
# Phase 1 — PUBLISH (AC-001 part 1)
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 1: publish package -------------------------------------"
PUB="${WORK}/publish.json"
# A unique ephemeral pubfile per run keeps the runner idempotent: every run gets a
# fresh package id and never reuses a recorded publication entry. The temp dir is
# cleaned up on exit, so nothing is written into the repo tree.
PUBFILE="${WORK}/pub.localnet.toml"
"$SUI" client test-publish --build-env testnet --pubfile-path "$PUBFILE" \
  --gas-budget "$PUBLISH_BUDGET" --json \
  >"$PUB" 2>"${PUB}.err" || true
jq -e '.effects.status.status == "success"' "$PUB" >/dev/null 2>&1 \
  || { head -c 1500 "$PUB"; echo; cat "${PUB}.err"; fail "publish failed"; }

PKG="$(jq -r '.objectChanges[]? | select(.type=="published") | .packageId' "$PUB")"
BOOKIE_CAP="$(created_id "$PUB" "::world_cup_pool::BookieCap")"
echo "package id  : $PKG"
echo "BookieCap   : $BOOKIE_CAP"
[[ "$PKG" == 0x* ]] || fail "no package id captured"
[[ "$BOOKIE_CAP" == 0x* ]] || fail "init did not mint a BookieCap"

# ----------------------------------------------------------------------------
# Phase 2 — BUILD + FREEZE Competition (AC-001) -> T-C4-01
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 2: create + freeze Competition -------------------------"
NOW="$(clock_now_ms)"
K0=$((NOW + WINDOW_OFFSET_MS))   # group kickoff (window open)
K1=$((NOW + FINAL_OFFSET_MS))    # final kickoff (window open)
echo "clock now=$NOW  group_kickoff=$K0  final_kickoff=$K1"

CC="${WORK}/competition.json"
ptb_ok "$CC" \
  --move-call "$PKG::competition::new_team" 'vector[84u8,48u8]'   --assign t0 \
  --move-call "$PKG::competition::new_team" 'vector[84u8,49u8]'   --assign t1 \
  --make-move-vec "<$PKG::competition::Team>" "[t0, t1]"          --assign teams \
  --move-call "$PKG::competition::new_round" 'vector[71u8]' false --assign r0 \
  --move-call "$PKG::competition::new_round" 'vector[70u8]' true  --assign r1 \
  --make-move-vec "<$PKG::competition::Round>" "[r0, r1]"         --assign rounds \
  --move-call "$PKG::competition::new_match" 0 0 1 "$K0" "$GROUP_WEIGHT" --assign m0 \
  --move-call "$PKG::competition::new_match" 1 "$NT" "$NT" "$K1" "$FINAL_WEIGHT" --assign m1 \
  --make-move-vec "<$PKG::competition::Match>" "[m0, m1]"         --assign matches \
  --make-move-vec "<$PKG::competition::BracketRef>" "[]"          --assign bracket \
  --move-call "$PKG::competition::create_competition" "@$BOOKIE_CAP" teams rounds matches bracket \
  || fail "create_competition ptb failed"

COMP="$(created_id "$CC" "::competition::Competition")"
echo "Competition : $COMP"
[[ "$COMP" == 0x* ]] || fail "no Competition created"

# T-C4-01: frozen (Immutable owner) + structural counts match the fixture.
COMP_JSON="${WORK}/comp_obj.json"
"$SUI" client object "$COMP" --json >"$COMP_JSON" 2>/dev/null
OWNER="$(jq -r '.owner | if type=="string" then . else (keys[0]) end' "$COMP_JSON")"
assert_eq "T-C4-01" "competition_owner" "Immutable" "$OWNER"
assert_eq "T-C4-01" "team_count"   2 "$(jq -r '(.content.fields.teams   // .content.teams)   | length' "$COMP_JSON")"
assert_eq "T-C4-01" "round_count"  2 "$(jq -r '(.content.fields.rounds  // .content.rounds)  | length' "$COMP_JSON")"
assert_eq "T-C4-01" "match_count"  2 "$(jq -r '(.content.fields.matches // .content.matches) | length' "$COMP_JSON")"
assert_eq "T-C4-01" "schema_version" 1 "$(jq -r '(.content.fields.version // .content.version)' "$COMP_JSON")"

# ----------------------------------------------------------------------------
# Phase 3 — CREATE POOL (AC-002) -> T-C4-02
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 3: create_pool<SUI> ------------------------------------"
CP="${WORK}/createpool.json"
ptb_ok "$CP" \
  --move-call "$PKG::pool::create_pool" "<0x2::sui::SUI>" "@$COMP" --assign cap \
  --move-call "0x2::tx_context::sender" --assign me \
  --transfer-objects "[cap]" me \
  || fail "create_pool ptb failed"

POOL="$(created_id "$CP" "::pool::Pool<")"
POOL_CAP="$(created_id "$CP" "::pool::PoolCap")"
echo "Pool        : $POOL"
echo "PoolCap     : $POOL_CAP"
[[ "$POOL" == 0x* ]] || fail "no Pool created"
[[ "$POOL_CAP" == 0x* ]] || fail "no PoolCap created"

# T-C4-02: Pool is Shared; PoolCap is address-owned by the admin.
POOL_OWNER="$(jq -r --arg id "$POOL" '.objectChanges[] | select(.objectId==$id) | .owner | if type=="string" then . else keys[0] end' "$CP")"
assert_eq "T-C4-02" "pool_owner" "Shared" "$POOL_OWNER"
CAP_OWNER_ADDR="$("$SUI" client object "$POOL_CAP" --json 2>/dev/null | jq -r '.owner.AddressOwner')"
assert_eq "T-C4-02" "poolcap_owner" "$ADMIN" "$CAP_OWNER_ADDR"

# ----------------------------------------------------------------------------
# Phase 4 — CONFIGURE (AC-003) -> T-C4-03 (set then locked-after-activate)
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 4: set_entry_fee + set_distribution --------------------"
ptb_ok "${WORK}/cfgfee.json" \
  --move-call "$PKG::pool::set_entry_fee" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" "$FEE" \
  || fail "set_entry_fee ptb failed"
ptb_ok "${WORK}/cfgdist.json" \
  --make-move-vec "<u64>" "[10000]" --assign dist \
  --move-call "$PKG::pool::set_distribution" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" dist \
  || fail "set_distribution ptb failed"

# Read back entry_fee via dev-inspect.
EF="$(pool_field "$POOL" entry_fee)"
assert_eq "T-C4-03" "entry_fee" "$FEE" "$EF"
DIST="$(jq -r '(.content.fields.distribution // .content.distribution) | join(",")' <<<"$("$SUI" client object "$POOL" --json 2>/dev/null)")"
assert_eq "T-C4-03" "distribution" "10000" "$DIST"

# ----------------------------------------------------------------------------
# Phase 5 — REGISTER participants (AC-004) -> T-C4-04
#   ALICE = admin (publisher), BOB = a freshly generated, faucet-funded address.
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 5: register two participants ---------------------------"

# ALICE (admin) registers.
ptb_ok "${WORK}/reg_alice.json" \
  --split-coins gas "[$FEE]" --assign fee \
  --move-call "$PKG::pool::register" "<0x2::sui::SUI>" "@$POOL" fee \
  || fail "ALICE register ptb failed"

# Create + fund BOB (a fresh, distinct key so it registers as a second participant).
BOB="$("$SUI" client new-address ed25519 "wcpbob$$" --json 2>/dev/null | jq -r '.address' 2>/dev/null || true)"
echo "BOB address : $BOB"
[[ "$BOB" == 0x* ]] || fail "could not create BOB address"
[[ "$BOB" != "$ADMIN" ]] || fail "BOB resolved to ADMIN — distinct key required"
# Fund BOB from the faucet (entry fee + gas).
for _ in 1 2; do
  curl -s -X POST "$FAUCET" -H 'Content-Type: application/json' \
    -d "{\"FixedAmountRequest\":{\"recipient\":\"$BOB\"}}" >/dev/null 2>&1 || true
done
# Wait until BOB has gas.
for _ in $(seq 1 20); do
  CNT="$("$SUI" client gas "$BOB" --json 2>/dev/null | jq 'length' 2>/dev/null || echo 0)"
  [[ "${CNT:-0}" -ge 1 ]] && break
done
[[ "${CNT:-0}" -ge 1 ]] || fail "BOB never received faucet gas"

# BOB registers (sender switched to BOB).
"$SUI" client switch --address "$BOB" >/dev/null 2>&1 || fail "could not switch to BOB"
ptb_ok "${WORK}/reg_bob.json" \
  --split-coins gas "[$FEE]" --assign fee \
  --move-call "$PKG::pool::register" "<0x2::sui::SUI>" "@$POOL" fee \
  || fail "BOB register ptb failed"
"$SUI" client switch --address "$ADMIN" >/dev/null 2>&1 || fail "could not switch back to ADMIN"

# T-C4-04: pot == 2*FEE and participant_count == 2.
POT="$(pool_field "$POOL" pot)"
PCOUNT="$(pool_field "$POOL" participant_count)"
assert_eq "T-C4-04" "pot_value"        "$((2 * FEE))" "$POT"
assert_eq "T-C4-04" "participant_count" 2             "$PCOUNT"

# ----------------------------------------------------------------------------
# Phase 6 — ACTIVATE (AC-005) -> T-C4-05
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 6: activate (opens round 0) ----------------------------"
ptb_ok "${WORK}/activate.json" \
  --move-call "$PKG::pool::activate" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" @0x6 \
  || fail "activate ptb failed"

STATE="$(pool_field "$POOL" state)"
assert_eq "T-C4-05" "pool_state" 1 "$STATE"   # 1 == STATE_ACTIVE
R0_STATUS="$(round_status "$POOL" 0)"
assert_eq "T-C4-05" "round0_status" 1 "$R0_STATUS"  # 1 == ROUND_OPEN

# ----------------------------------------------------------------------------
# Phase 7 — BET within window + closed-window rejection (AC-006) -> T-C4-06
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 7: place_bet (window open) -----------------------------"
# ALICE bets group match 0 HOME (correct), BOB bets group match 0 AWAY (wrong).
ptb_ok "${WORK}/bet_alice_g.json" \
  --move-call "$PKG::betting::place_bet" "<0x2::sui::SUI>" "@$POOL" "@$COMP" 0 0 @0x6 \
  || fail "ALICE group bet ptb failed"

"$SUI" client switch --address "$BOB" >/dev/null 2>&1
ptb_ok "${WORK}/bet_bob_g.json" \
  --move-call "$PKG::betting::place_bet" "<0x2::sui::SUI>" "@$POOL" "@$COMP" 0 2 @0x6 \
  || fail "BOB group bet ptb failed"
"$SUI" client switch --address "$ADMIN" >/dev/null 2>&1

# T-C4-06a: both group bets recorded (bets table now holds two entries), and
# ALICE's specific (who=ADMIN, match=0) BetKey is present with selection HOME(0).
BETS_SIZE="$("$SUI" client object "$POOL" --json 2>/dev/null | jq -r '(.content.fields.bets.fields.size // .content.bets.size)')"
assert_eq "T-C4-06" "bets_recorded" 2 "$BETS_SIZE"
ALICE_BET_SEL="$(table_get "$(table_id "$POOL" bets)" "{\"match_idx\":\"0\",\"who\":\"$ADMIN\"}")"
# u8 values render as e.g. "0.0" in object JSON; coerce to a plain integer.
ALICE_BET_SEL="$(jq -rn --argjson v "${ALICE_BET_SEL:-null}" '$v | if type=="number" then (.|floor) else . end' 2>/dev/null)"
assert_eq "T-C4-06" "alice_group_selection_home" 0 "$ALICE_BET_SEL"

# T-C4-06b: a bet on a CLOSED window is rejected. Build a throwaway competition
# whose group kickoff is already in the PAST, then a pool over it, and attempt a
# bet -> must abort (EWindowClosed). Proves the kickoff-60s lock boundary on
# real on-chain state without having to advance the live clock.
echo "    (closed-window rejection check)"
PAST_K=$((NOW - PAST_OFFSET_MS))
CC2="${WORK}/comp_past.json"
ptb_ok "$CC2" \
  --move-call "$PKG::competition::new_team" 'vector[80u8,48u8]' --assign t0 \
  --move-call "$PKG::competition::new_team" 'vector[80u8,49u8]' --assign t1 \
  --make-move-vec "<$PKG::competition::Team>" "[t0, t1]" --assign teams \
  --move-call "$PKG::competition::new_round" 'vector[71u8]' false --assign r0 \
  --make-move-vec "<$PKG::competition::Round>" "[r0]" --assign rounds \
  --move-call "$PKG::competition::new_match" 0 0 1 "$PAST_K" "$GROUP_WEIGHT" --assign m0 \
  --make-move-vec "<$PKG::competition::Match>" "[m0]" --assign matches \
  --make-move-vec "<$PKG::competition::BracketRef>" "[]" --assign bracket \
  --move-call "$PKG::competition::create_competition" "@$BOOKIE_CAP" teams rounds matches bracket \
  || fail "past-competition create ptb failed"
COMP2="$(created_id "$CC2" "::competition::Competition")"

CP2="${WORK}/pool_past.json"
ptb_ok "$CP2" \
  --move-call "$PKG::pool::create_pool" "<0x2::sui::SUI>" "@$COMP2" --assign cap2 \
  --move-call "0x2::tx_context::sender" --assign me2 \
  --transfer-objects "[cap2]" me2 \
  || fail "past-pool create ptb failed"
POOL2="$(created_id "$CP2" "::pool::Pool<")"
CAP2="$(created_id "$CP2" "::pool::PoolCap")"
ptb_ok "${WORK}/cfg2.json" \
  --move-call "$PKG::pool::set_entry_fee" "<0x2::sui::SUI>" "@$POOL2" "@$CAP2" 0 \
  --make-move-vec "<u64>" "[10000]" --assign d2 \
  --move-call "$PKG::pool::set_distribution" "<0x2::sui::SUI>" "@$POOL2" "@$CAP2" d2 \
  || fail "past-pool config ptb failed"
ptb_ok "${WORK}/act2.json" \
  --move-call "$PKG::pool::activate" "<0x2::sui::SUI>" "@$POOL2" "@$CAP2" @0x6 \
  || fail "past-pool activate ptb failed"
# Register ADMIN in pool2 with a zero-fee coin.
ptb_ok "${WORK}/reg2.json" \
  --split-coins gas "[0]" --assign z \
  --move-call "$PKG::pool::register" "<0x2::sui::SUI>" "@$POOL2" z \
  || fail "past-pool register ptb failed"
# Now the late bet must abort with EWindowClosed (104, from betting.move).
assert_true "T-C4-06" "late_bet_rejected_EWindowClosed_104" \
  ptb_aborts 104 --move-call "$PKG::betting::place_bet" "<0x2::sui::SUI>" "@$POOL2" "@$COMP2" 0 0 @0x6

# ----------------------------------------------------------------------------
# Re-check T-C4-03: config is LOCKED after activate (on the MAIN pool).
# A set_entry_fee after activate must abort (ENotConfiguring).
# ----------------------------------------------------------------------------
echo ""
echo "--- (AC-003) config locked after activate ------------------------"
# ENotConfiguring (2, from pool.move): the right cap, but the pool is past the
# CONFIGURING state.
assert_true "T-C4-03" "set_entry_fee_after_activate_rejected_ENotConfiguring_2" \
  ptb_aborts 2 --move-call "$PKG::pool::set_entry_fee" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" 12345

# ----------------------------------------------------------------------------
# Unauthorized-cap rejection (AC-003 access control) -> T-C4-11
# Using POOL2's PoolCap (CAP2) to privilege-op the MAIN pool must abort with
# EWrongCap (1, from pool.move). assert_configuring checks `cap.pool_id ==
# object::id(pool)` FIRST, so the wrong-cap path fires regardless of pool state.
# ----------------------------------------------------------------------------
echo ""
echo "--- (AC-003) privileged op rejects the WRONG cap -----------------"
assert_true "T-C4-11" "set_entry_fee_with_wrong_cap_rejected_EWrongCap_1" \
  ptb_aborts 1 --move-call "$PKG::pool::set_entry_fee" "<0x2::sui::SUI>" "@$POOL" "@$CAP2" 99999

# ----------------------------------------------------------------------------
# Phase 8 — SUBMIT GROUP results (AC-007) -> T-C4-07
#   winners=[HOME], seeding=[T0,T1] feeds the Final (match 1) slots.
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 8: submit_group_results --------------------------------"
ptb_ok "${WORK}/group.json" \
  --make-move-vec "<u8>"  "[0]"   --assign winners \
  --make-move-vec "<u64>" "[0, 1]" --assign seeding \
  --move-call "$PKG::pool::submit_group_results" "<0x2::sui::SUI>" \
      "@$POOL" "@$POOL_CAP" "@$COMP" 0 winners seeding \
  || fail "submit_group_results ptb failed"

# T-C4-07: Final (match 1) slots auto-populated to [T0, T1]; round 1 now Open.
SLOT_H="$(slot_team "$POOL" 1 0)"
SLOT_A="$(slot_team "$POOL" 1 1)"
assert_eq "T-C4-07" "final_home_slot" 0 "$SLOT_H"
assert_eq "T-C4-07" "final_away_slot" 1 "$SLOT_A"
R1_STATUS="$(round_status "$POOL" 1)"
assert_eq "T-C4-07" "round1_open_after_group" 1 "$R1_STATUS"  # ROUND_OPEN

# ALICE bets the Final (match 1) HOME (correct); BOB skips.
ptb_ok "${WORK}/bet_alice_f.json" \
  --move-call "$PKG::betting::place_bet" "<0x2::sui::SUI>" "@$POOL" "@$COMP" 1 0 @0x6 \
  || fail "ALICE final bet ptb failed"

# ----------------------------------------------------------------------------
# Phase 9 — SUBMIT KNOCKOUT results (AC-008 scoring) -> T-C4-08
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 9: submit_knockout_results -----------------------------"
ptb_ok "${WORK}/ko.json" \
  --make-move-vec "<u8>" "[0]" --assign kwinners \
  --move-call "$PKG::pool::submit_knockout_results" "<0x2::sui::SUI>" \
      "@$POOL" "@$POOL_CAP" "@$COMP" 1 kwinners \
  || fail "submit_knockout_results ptb failed"

# T-C4-08: weighted scores. ALICE = GROUP_WEIGHT + FINAL_WEIGHT; BOB = 0.
ALICE_SCORE="$(score_of "$POOL" "$ADMIN")"
BOB_SCORE="$(score_of "$POOL" "$BOB")"
EXPECTED_ALICE_SCORE=$((GROUP_WEIGHT + FINAL_WEIGHT))   # 14 = 1 + 13
assert_eq "T-C4-08" "alice_score" "$EXPECTED_ALICE_SCORE" "$ALICE_SCORE"
assert_eq "T-C4-08" "bob_score"    0 "$BOB_SCORE"

# ----------------------------------------------------------------------------
# Phase 10 — CONCLUDE + allocation invariants (AC-009) -> T-C4-09
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 10: conclude -------------------------------------------"
ptb_ok "${WORK}/conclude.json" \
  --move-call "$PKG::pool::conclude" "<0x2::sui::SUI>" "@$POOL" "@$POOL_CAP" \
  || fail "conclude ptb failed"

CONC_STATE="$(pool_field "$POOL" state)"
assert_eq "T-C4-09" "pool_state_concluded" 2 "$CONC_STATE"  # 2 == STATE_CONCLUDED

# Ranks: ALICE rank 1, BOB rank 2.
ALICE_RANK="$(payout_field "$POOL" "$ADMIN" rank)"
BOB_RANK="$(payout_field "$POOL" "$BOB" rank)"
assert_eq "T-C4-09" "alice_rank" 1 "$ALICE_RANK"
assert_eq "T-C4-09" "bob_rank"   2 "$BOB_RANK"

# Allocation invariant: sum(claimable_share) <= pot_value (never over-draws).
ALICE_SHARE="$(payout_field "$POOL" "$ADMIN" claimable)"
BOB_SHARE="$(payout_field "$POOL" "$BOB" claimable)"
POT_NOW="$(pool_field "$POOL" pot)"
SUM_SHARES=$((ALICE_SHARE + BOB_SHARE))
echo "    alice_share=$ALICE_SHARE bob_share=$BOB_SHARE sum=$SUM_SHARES pot=$POT_NOW"
assert_true "T-C4-09" "sum_shares_le_pot" le "$SUM_SHARES" "$POT_NOW"
# Single 100% tier over a 2-FEE pot: ALICE gets the whole pot, BOB nothing.
assert_eq "T-C4-09" "alice_share_full_pot" "$((2 * FEE))" "$ALICE_SHARE"
assert_eq "T-C4-09" "bob_share_zero"        0             "$BOB_SHARE"

# ----------------------------------------------------------------------------
# Phase 11 — CLAIM + double-claim rejection (AC-010) -> T-C4-10
# ----------------------------------------------------------------------------
echo ""
echo "--- Phase 11: claim ----------------------------------------------"
POT_BEFORE="$(pool_field "$POOL" pot)"

# ALICE claims; the returned Coin is transferred to her. Capture its value from
# objectChanges (a created/mutated Coin) — assert it equals her claimable share.
CLAIM="${WORK}/claim.json"
ptb_ok "$CLAIM" \
  --move-call "$PKG::pool::claim" "<0x2::sui::SUI>" "@$POOL" --assign prize \
  --move-call "0x2::tx_context::sender" --assign meC \
  --transfer-objects "[prize]" meC \
  || fail "claim ptb failed"

POT_AFTER="$(pool_field "$POOL" pot)"
CLAIMED_AMT=$((POT_BEFORE - POT_AFTER))
echo "    pot_before=$POT_BEFORE pot_after=$POT_AFTER claimed=$CLAIMED_AMT"
# T-C4-10: claimed coin value == claimable_share, and pot dropped by exactly that.
assert_eq "T-C4-10" "claimed_amount_eq_share" "$ALICE_SHARE" "$CLAIMED_AMT"
HAS_CLAIMED="$(payout_field "$POOL" "$ADMIN" claimed)"
assert_eq "T-C4-10" "alice_has_claimed" "true" "$HAS_CLAIMED"
# Total claimed never exceeds the pot.
assert_true "T-C4-10" "claimed_le_pot_before" le "$CLAIMED_AMT" "$POT_BEFORE"
# Second claim by ALICE must abort with EAlreadyClaimed (14, from pool.move).
assert_true "T-C4-10" "double_claim_rejected_EAlreadyClaimed_14" \
  ptb_aborts 14 --move-call "$PKG::pool::claim" "<0x2::sui::SUI>" "@$POOL" --assign p2 \
             --move-call "0x2::tx_context::sender" --assign s2 \
             --transfer-objects "[p2]" s2

# ----------------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------------
echo ""
echo "==================================================================="
echo "PASS — all ${ASSERTIONS_PASSED}/${ASSERTIONS_TOTAL} assertions passed"
echo "package id (this run): $PKG"
echo "==================================================================="
exit 0

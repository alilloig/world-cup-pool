/// Bet placement for a `Pool`, clock-gated against the competition schedule
/// (AC-005, AC-006).
///
/// A registered participant places exactly one bet per match while that match's
/// round window is open: a 1X2 selection (home / draw / away) for a group match,
/// or a winner-only selection (home / away) for a knockout match. The window for
/// a round closes exactly `WINDOW_CLOSE_LEAD_MS` (60_000 ms) before the earliest
/// kickoff among that round's matches, measured against the on-chain `Clock`.
///
/// RED-PHASE STUB (cycle C2 test-author). The function bodies here `abort
/// ENotImplemented` so the package compiles and the C2 tests fail at runtime.
/// The implementer replaces the bodies; the public signatures and the selection
/// / error constants below are the contract the tests rely on.
module world_cup_pool::betting;

use sui::clock::Clock;
use world_cup_pool::competition::Competition;
use world_cup_pool::pool::{Self, Pool};

// ===== Bet selection constants =====
//
// A 1X2 group bet uses all three; a knockout bet may only use HOME or AWAY
// (DRAW is rejected on knockout matches, AC-005).

/// Selection: the home / first team wins.
const SELECTION_HOME: u8 = 0;
/// Selection: the match is a draw (group matches only).
const SELECTION_DRAW: u8 = 1;
/// Selection: the away / second team wins.
const SELECTION_AWAY: u8 = 2;

/// Number of milliseconds before the earliest kickoff at which a round's
/// betting window closes (AC-006).
const WINDOW_CLOSE_LEAD_MS: u64 = 60_000;

// ===== Error constants =====

/// The caller is not a registered participant of the pool (AC-005).
const ENotRegistered: u64 = 100;
/// A bet already exists for this participant on this match (AC-005).
const EAlreadyBet: u64 = 101;
/// A draw selection was made on a knockout match (AC-005).
const EDrawOnKnockout: u64 = 102;
/// The selection value is not one of HOME / DRAW / AWAY (AC-005).
const EInvalidSelection: u64 = 103;
/// The bet was placed at or after the window close (first_kickoff - 60s),
/// or the round is not `Open` (AC-005, AC-006).
const EWindowClosed: u64 = 104;
/// The match's round is still `Locked` (teams not populated) (AC-006).
const ERoundLocked: u64 = 105;

// ===== Selection constant accessors (used by tests / frontend) =====

/// Selection sentinel for a home win.
public fun selection_home(): u8 {
    SELECTION_HOME
}

/// Selection sentinel for a draw (group matches only).
public fun selection_draw(): u8 {
    SELECTION_DRAW
}

/// Selection sentinel for an away win.
public fun selection_away(): u8 {
    SELECTION_AWAY
}

/// The window-close lead time in milliseconds (60_000).
public fun window_close_lead_ms(): u64 {
    WINDOW_CLOSE_LEAD_MS
}

// ===== Bet placement =====

/// Place a single bet on `match_idx` for the sender. Asserts the sender is a
/// registered participant, that the selection is legal for the match's round
/// kind (no DRAW on a knockout match), that the match's round is `Open` (not
/// `Locked`), that no bet already exists for this match, and that the clock is
/// strictly before (earliest_kickoff_in_round - 60_000 ms) (AC-005, AC-006).
public fun place_bet<T>(
    pool: &mut Pool<T>,
    competition: &Competition,
    match_idx: u64,
    selection: u8,
    clock: &Clock,
    ctx: &mut TxContext,
) {
    let who = ctx.sender();

    // Registration is the first gate (AC-005).
    assert!(pool.is_registered(who), ENotRegistered);

    // The selection must be a defined sentinel (AC-005).
    assert!(
        selection == SELECTION_HOME || selection == SELECTION_DRAW || selection == SELECTION_AWAY,
        EInvalidSelection,
    );

    // Knockout matches are winner-only: a DRAW is never legal on them. This is a
    // property of the match kind, so it is checked before round status — a DRAW
    // on a knockout match is rejected even if that round is still Locked (AC-005).
    let round_idx = competition.match_round(match_idx);
    let knockout = competition.round_is_knockout(round_idx);
    if (knockout) {
        assert!(selection != SELECTION_DRAW, EDrawOnKnockout);
    };

    // The round must be Open (its teams populated); a Locked round rejects bets
    // (AC-006).
    assert!(pool.round_status_internal(round_idx) == pool::round_open(), ERoundLocked);

    // One bet per match (AC-005).
    assert!(!pool.has_bet(who, match_idx), EAlreadyBet);

    // The window closes exactly WINDOW_CLOSE_LEAD_MS before the earliest kickoff
    // among this round's matches; a bet strictly before is accepted, at/after is
    // rejected (AC-006).
    let close_at = earliest_kickoff(competition, round_idx) - WINDOW_CLOSE_LEAD_MS;
    assert!(clock.timestamp_ms() < close_at, EWindowClosed);

    pool.record_bet(who, match_idx, selection);
}

/// The earliest kickoff timestamp (ms) among all matches in `round_idx`.
fun earliest_kickoff(competition: &Competition, round_idx: u64): u64 {
    let n = competition.match_count();
    let mut earliest = std::u64::max_value!();
    let mut i = 0;
    while (i < n) {
        if (competition.match_round(i) == round_idx) {
            let k = competition.match_kickoff_ms(i);
            if (k < earliest) {
                earliest = k;
            };
        };
        i = i + 1;
    };
    earliest
}

/// Whether `who` has placed a bet on `match_idx` in this pool (AC-005).
public fun has_bet<T>(pool: &Pool<T>, who: address, match_idx: u64): bool {
    pool.has_bet(who, match_idx)
}

/// The selection `who` bet on `match_idx`. Aborts if no such bet exists (AC-005).
public fun bet_selection<T>(pool: &Pool<T>, who: address, match_idx: u64): u8 {
    pool.bet_selection(who, match_idx)
}

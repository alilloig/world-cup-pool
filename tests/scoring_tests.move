/// Cycle C3 RED-phase tests: result submission, deterministic next-round
/// population, and weighted scoring (AC-007, AC-008).
///
/// These exercise the contract the implementer must satisfy for result
/// submission and scoring. They are RED until the `pool` result-submission /
/// scoring functions and the `scoring` math module are implemented.
///
/// =====================================================================
/// EXPECTED PUBLIC API SURFACE (the GREEN-phase contract)
/// =====================================================================
///
/// New module `sources/scoring.move` (pure scoring + allocation math; lives in
/// its own module per the spec's module split, called by `pool`):
///
///   /// Award weight for one match: returns `weight` iff `prediction` equals
///   /// the realised `outcome`, else 0. (AC-008)
///   public fun award(prediction: u8, outcome: u8, weight: u64): u64
///
///   /// Allocate `pot` across `distribution` (per-tier bps summing to 10_000)
///   /// given the participant `points` (parallel to a registered-address
///   /// vector). Returns a parallel vector of per-participant claimable
///   /// amounts. Ties within a tier split that tier's combined share equally;
///   /// the returned shares sum to <= pot (integer-division dust is the
///   /// difference and is NOT distributed). (AC-009)
///   public fun allocate(
///       pot: u64,
///       distribution: vector<u64>,
///       points: vector<u64>,
///   ): vector<u64>
///
/// Additions to `sources/pool.move`:
///
///   // --- error constants (public for #[expected_failure(abort_code=...)]) ---
///   const ERoundResolved: u64      // re-submit of an already-Resolved round
///   const ERoundNotOpen: u64       // submit for a round that is not Open (out-of-order)
///   const EBadResults: u64         // wrong match count / invalid winner value
///   const ENotAllResolved: u64     // conclude before every round Resolved
///   const ENotConcluded: u64       // claim before conclusion
///   const EAlreadyClaimed: u64     // double claim
///   const ENothingToClaim: u64     // claim by a non-winner (zero share)
///   // (EWrongCap / EWrongVersion already exist from C1/C2 and are reused.)
///
///   /// Submit results for GROUP round `round_idx`. `round_idx` MUST be the
///   /// currently-open round (`round_idx == current_round`, else ERoundNotOpen);
///   /// if that round is already Resolved the call aborts ERoundResolved
///   /// (write-once). `winners[i]` is the realised outcome (HOME/DRAW/AWAY) of
///   /// the round's i-th match (length must equal the round's match count, each
///   /// value <= SELECTION_AWAY, else EBadResults). `seeding` is the
///   /// admin-resolved ordered qualified-team list used to populate the FIRST
///   /// knockout round's slots in order. Scores every participant's bets on this
///   /// round by match weight, marks the round Resolved, advances current_round,
///   /// and opens the next round. Rejects a wrong cap with EWrongCap.
///   /// (AC-007, AC-008)
///   public fun submit_group_results<T>(
///       pool: &mut Pool<T>,
///       cap: &PoolCap,
///       competition: &Competition,
///       round_idx: u64,
///       winners: vector<u8>,
///       seeding: vector<u64>,
///       ctx: &mut TxContext,
///   )
///
///   /// Submit results for KNOCKOUT round `round_idx` (same round_idx / write-once
///   /// / cap guards as the group variant). `winners[i]` is the winner selection
///   /// (HOME/AWAY, no DRAW) of the round's i-th match. Scores participants,
///   /// marks the round Resolved, advances current_round, opens the next round,
///   /// and AUTO-POPULATES the next round's slots deterministically from the
///   /// submitted winners via the competition's bracket references
///   /// (winner-of-match-N feeds slot-S-of-match-M). (AC-007, AC-008)
///   public fun submit_knockout_results<T>(
///       pool: &mut Pool<T>,
///       cap: &PoolCap,
///       competition: &Competition,
///       round_idx: u64,
///       winners: vector<u8>,
///       ctx: &mut TxContext,
///   )
///
///   /// The team index populated into slot `which` (0=home,1=away) of
///   /// `match_idx`, as resolved by seeding / bracket auto-population. Aborts if
///   /// the slot is not yet populated. (AC-007)
///   public fun populated_slot<T>(p: &Pool<T>, match_idx: u64, which: u64): u64
///
///   /// The accrued total point score of `who` across all resolved rounds.
///   /// (AC-008)
///   public fun score_of<T>(p: &Pool<T>, who: address): u64
///
/// (The conclude / standings / claim API is documented and exercised in
/// `tests/payout_tests.move`.)
/// =====================================================================
#[test_only]
module world_cup_pool::scoring_tests;

use std::unit_test::assert_eq;
use sui::clock;
use sui::coin;
use sui::sui::SUI;
use sui::test_scenario;
use world_cup_pool::betting;
use world_cup_pool::competition::{Self, Competition};
use world_cup_pool::pool::{Self, Pool, PoolCap};

const CREATOR: address = @0xC0FFEE;
const ALICE: address = @0xA11CE;
const BOB: address = @0xB0B;
const OTHER: address = @0x07AE5;

const FEE: u64 = 100;

// ---- Schedule timestamps (kickoffs far apart so windows never collide) ----
const GROUP_KICKOFF_MS: u64 = 1_000_000;
const R32_KICKOFF_MS: u64 = 5_000_000;
const FINAL_KICKOFF_MS: u64 = 9_000_000;

// Window-open clock value: comfortably before every round's close.
const EARLY_MS: u64 = 100_000;

// Team indices.
const ARG: u64 = 0;
const FRA: u64 = 1;
const BRA: u64 = 2;
const ESP: u64 = 3;

// ===== Fixtures =====

/// Freeze a 3-round competition:
///   round 0  group     match 0 (ARG vs FRA, weight 1)
///   round 1  R32       match 1 (slots unpopulated, weight 2)
///   round 2  Final     match 2 (slots unpopulated, weight 13)
/// Bracket: winner of match 1 feeds slot 0 (home) of match 2.
fun freeze_competition(scenario: &mut test_scenario::Scenario) {
    let teams = vector[
        competition::new_team(b"Argentina"),
        competition::new_team(b"France"),
        competition::new_team(b"Brazil"),
        competition::new_team(b"Spain"),
    ];
    let rounds = vector[
        competition::new_round(b"Group", false),
        competition::new_round(b"R32", true),
        competition::new_round(b"Final", true),
    ];
    let nt = competition::no_team();
    let matches = vector[
        competition::new_match(0, ARG, FRA, GROUP_KICKOFF_MS, 1),
        competition::new_match(1, nt, nt, R32_KICKOFF_MS, 2),
        competition::new_match(2, nt, nt, FINAL_KICKOFF_MS, 13),
    ];
    // Winner of match 1 advances to slot 0 (home) of match 2.
    let bracket = vector[competition::new_bracket_ref(1, 2, 0)];
    competition::freeze_for_testing(teams, rounds, matches, bracket, scenario.ctx());
}

/// Create + configure + activate a pool over the frozen competition, leaving the
/// PoolCap with CREATOR and the pool Active with round 0 Open.
fun setup_active_pool(scenario: &mut test_scenario::Scenario, clock: &clock::Clock) {
    freeze_competition(scenario);
    scenario.next_tx(CREATOR);
    {
        let comp = scenario.take_immutable<Competition>();
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        test_scenario::return_immutable(comp);
        scenario.next_tx(CREATOR);
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[6_000, 4_000]);
        pool::activate<SUI>(&mut p, &cap, clock);
        test_scenario::return_shared(p);
        transfer::public_transfer(cap, CREATOR);
    };
    scenario.next_tx(CREATOR);
}

/// Register `who` paying exactly FEE.
fun register(scenario: &mut test_scenario::Scenario, who: address) {
    scenario.next_tx(who);
    let mut p = scenario.take_shared<Pool<SUI>>();
    let payment = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
    pool::register<SUI>(&mut p, payment, scenario.ctx());
    test_scenario::return_shared(p);
}

/// Place a bet from `who` on `match_idx` with `selection` against `clock`.
fun place(
    scenario: &mut test_scenario::Scenario,
    who: address,
    match_idx: u64,
    selection: u8,
    clock: &clock::Clock,
) {
    scenario.next_tx(who);
    let mut p = scenario.take_shared<Pool<SUI>>();
    let comp = scenario.take_immutable<Competition>();
    betting::place_bet<SUI>(&mut p, &comp, match_idx, selection, clock, scenario.ctx());
    test_scenario::return_immutable(comp);
    test_scenario::return_shared(p);
}

/// PoolCap-holder submits group results (`winners`, `seeding`) for `round_idx`.
fun submit_group(
    scenario: &mut test_scenario::Scenario,
    round_idx: u64,
    winners: vector<u8>,
    seeding: vector<u64>,
) {
    scenario.next_tx(CREATOR);
    let cap = scenario.take_from_sender<PoolCap>();
    let mut p = scenario.take_shared<Pool<SUI>>();
    let comp = scenario.take_immutable<Competition>();
    pool::submit_group_results<SUI>(&mut p, &cap, &comp, round_idx, winners, seeding, scenario.ctx());
    test_scenario::return_immutable(comp);
    test_scenario::return_shared(p);
    scenario.return_to_sender(cap);
}

/// PoolCap-holder submits knockout results (`winners`) for `round_idx`.
fun submit_knockout(scenario: &mut test_scenario::Scenario, round_idx: u64, winners: vector<u8>) {
    scenario.next_tx(CREATOR);
    let cap = scenario.take_from_sender<PoolCap>();
    let mut p = scenario.take_shared<Pool<SUI>>();
    let comp = scenario.take_immutable<Competition>();
    pool::submit_knockout_results<SUI>(&mut p, &cap, &comp, round_idx, winners, scenario.ctx());
    test_scenario::return_immutable(comp);
    test_scenario::return_shared(p);
    scenario.return_to_sender(cap);
}

// ===== AC-007: submission resolves the round and opens the next =====

/// T-023: submit_group_results on the open group round resolves round 0 and
/// opens round 1.
#[test]
fun submit_group_results_resolves_round_and_opens_next() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Resolve round 0 (one match): ARG win (HOME). Seed R32 with [ARG, FRA].
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG, FRA]);

    scenario.next_tx(CREATOR);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        assert_eq!(pool::round_status<SUI>(&p, 0), pool::round_resolved());
        assert_eq!(pool::current_round<SUI>(&p), 1);
        assert_eq!(pool::round_status<SUI>(&p, 1), pool::round_open());
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-024: group submission populates the first knockout round's slots in the
/// supplied seeding order.
#[test]
fun group_submission_seeds_first_knockout_round_slots() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Seed R32 match 1 with home=BRA, away=ESP (ordered seeding).
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[BRA, ESP]);

    scenario.next_tx(CREATOR);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        // Match 1 (the first knockout match) slots are now populated from seeding.
        assert_eq!(pool::populated_slot<SUI>(&p, 1, 0), BRA);
        assert_eq!(pool::populated_slot<SUI>(&p, 1, 1), ESP);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-025: re-submitting an already-Resolved round is rejected (write-once).
#[test]
#[expected_failure(abort_code = pool::ERoundResolved)]
fun resubmit_resolved_round_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG, FRA]);
    // Round 0 is now Resolved (current_round advanced to 1). Re-submitting for
    // round 0 targets an already-Resolved round -> ERoundResolved (write-once).
    submit_group(&mut scenario, 0, vector[betting::selection_away()], vector[ARG, FRA]);

    c.destroy_for_testing();
    scenario.end();
}

/// T-026: submitting with a PoolCap for a DIFFERENT pool is rejected.
#[test]
#[expected_failure(abort_code = pool::EWrongCap)]
fun submit_results_wrong_cap_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Capture the FIRST (target) pool's id so we can disambiguate it from the
    // second shared pool we are about to create.
    scenario.next_tx(CREATOR);
    let target_pool_id;
    {
        let p = scenario.take_shared<Pool<SUI>>();
        target_pool_id = object::id(&p);
        test_scenario::return_shared(p);
    };

    // Create a SECOND pool over the same frozen competition -> a foreign PoolCap
    // bound to a DIFFERENT pool id.
    scenario.next_tx(OTHER);
    {
        let comp = scenario.take_immutable<Competition>();
        let foreign_cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        test_scenario::return_immutable(comp);
        transfer::public_transfer(foreign_cap, OTHER);
    };

    // OTHER presents the foreign cap against the FIRST pool -> EWrongCap.
    scenario.next_tx(OTHER);
    {
        let foreign_cap = scenario.take_from_sender<PoolCap>();
        let mut p = test_scenario::take_shared_by_id<Pool<SUI>>(&scenario, target_pool_id);
        let comp = scenario.take_immutable<Competition>();
        pool::submit_group_results<SUI>(
            &mut p, &foreign_cap, &comp, 0, vector[betting::selection_home()], vector[ARG, FRA], scenario.ctx(),
        );
        test_scenario::return_immutable(comp);
        test_scenario::return_shared(p);
        scenario.return_to_sender(foreign_cap);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-027: submitting a later round before its prerequisite is resolved is
/// rejected (out-of-order). Round 1 is still Locked when round 0 is Open.
#[test]
#[expected_failure(abort_code = pool::ERoundNotOpen)]
fun submit_out_of_order_round_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Round 0 is the open round; round 1 is still Locked. Submitting knockout
    // results for round 1 (round_idx != current_round) targets a non-Open round.
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);

    c.destroy_for_testing();
    scenario.end();
}

/// T-028: a winners vector whose length != the round's match count is rejected.
#[test]
#[expected_failure(abort_code = pool::EBadResults)]
fun submit_results_wrong_match_count_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Round 0 has exactly one match; supplying two winners is malformed.
    submit_group(
        &mut scenario,
        0,
        vector[betting::selection_home(), betting::selection_away()],
        vector[ARG, FRA],
    );

    c.destroy_for_testing();
    scenario.end();
}

/// T-029: a winner value outside the legal selection set is rejected.
#[test]
#[expected_failure(abort_code = pool::EBadResults)]
fun submit_results_invalid_winner_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Selection value 3 is larger than SELECTION_AWAY (2) -> invalid winner.
    submit_group(&mut scenario, 0, vector[3u8], vector[ARG, FRA]);

    c.destroy_for_testing();
    scenario.end();
}

/// T-030: a pure knockout round auto-populates the NEXT round's slots from the
/// submitted winners via bracket references (no admin seeding).
#[test]
fun knockout_round_autopopulates_next_slots_from_winners() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Resolve round 0, seeding R32 (match 1) with home=BRA, away=ESP.
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[BRA, ESP]);

    // Now resolve round 1 (R32, match 1). Winner = HOME = BRA. Bracket ref says
    // winner of match 1 -> slot 0 (home) of match 2 (the Final).
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);

    scenario.next_tx(CREATOR);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        // Match 2 home slot now auto-populated with the match-1 winner (BRA).
        assert_eq!(pool::populated_slot<SUI>(&p, 2, 0), BRA);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

// ===== C3 remediation regression tests (security/correctness guards) =====

/// REG: a knockout submission containing a DRAW (1) winner is rejected. A DRAW
/// is nonsensical on a winner-only knockout match and would otherwise be
/// silently advanced as the AWAY team (correctness-1 / security-2, AC-007).
#[test]
#[expected_failure(abort_code = pool::EBadResults)]
fun knockout_draw_winner_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Resolve round 0 to open the R32 knockout round.
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG, FRA]);
    // Submit R32 (knockout) with a DRAW winner -> EBadResults.
    submit_knockout(&mut scenario, 1, vector[betting::selection_draw()]);

    c.destroy_for_testing();
    scenario.end();
}

/// REG: a wrong-length seeding for the first knockout round is rejected. Round 0
/// feeds a single-match R32 (expects exactly 2 seeds); supplying 1 is malformed
/// (security-2 / correctness-3, AC-007).
#[test]
#[expected_failure(abort_code = pool::EBadResults)]
fun group_seeding_wrong_length_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Next round (R32) has 1 match -> needs exactly 2 seeds; supply only 1.
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG]);

    c.destroy_for_testing();
    scenario.end();
}

/// REG: an out-of-range seeding value (>= team_count, not the no_team sentinel)
/// is rejected before any slot is written (security-2, AC-007).
#[test]
#[expected_failure(abort_code = pool::EBadResults)]
fun group_seeding_out_of_range_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // team_count is 4 (indices 0..3); seed index 99 is out of range.
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG, 99]);

    c.destroy_for_testing();
    scenario.end();
}

/// REG: applying the GROUP submitter to a knockout round is rejected. After
/// round 0 resolves, the open round 1 (R32) is a knockout round; the group
/// submitter must refuse it (security-3, AC-007).
#[test]
#[expected_failure(abort_code = pool::EWrongRoundKind)]
fun group_submitter_on_knockout_round_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Resolve round 0 so round 1 (knockout) becomes Open.
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG, FRA]);
    // Group submitter on the knockout round 1 -> EWrongRoundKind.
    submit_group(&mut scenario, 1, vector[betting::selection_home()], vector[]);

    c.destroy_for_testing();
    scenario.end();
}

/// REG: applying the KNOCKOUT submitter to the group round is rejected. Round 0
/// (the open round) is a group round; the knockout submitter must refuse it
/// (security-3, AC-007).
#[test]
#[expected_failure(abort_code = pool::EWrongRoundKind)]
fun knockout_submitter_on_group_round_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    // Knockout submitter on the open group round 0 -> EWrongRoundKind.
    submit_knockout(&mut scenario, 0, vector[betting::selection_home()]);

    c.destroy_for_testing();
    scenario.end();
}

/// REG: reading a slot that was never populated aborts with the typed
/// ESlotNotPopulated (not a bare magic 0) — idioms-1 / simplicity-5, AC-007.
#[test]
#[expected_failure(abort_code = pool::ESlotNotPopulated)]
fun unpopulated_slot_read_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());
    setup_active_pool(&mut scenario, &c);

    scenario.next_tx(CREATOR);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        // Match 2 (the Final) home slot has not been populated yet.
        let _t = pool::populated_slot<SUI>(&p, 2, 0);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-008: weighted scoring =====

/// T-031: correct predictions award each match's weight; total is their sum.
/// ALICE bets the eventual winner of the group match (w=1), the R32 match (w=2),
/// and the Final (w=13). Total = 16.
#[test]
fun correct_predictions_award_match_weights() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c);

    register(&mut scenario, ALICE);

    // Bet on group match 0: HOME (ARG). Will be the resolved outcome.
    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    // Resolve round 0: HOME wins; seed R32 match 1 = [ARG, FRA].
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG, FRA]);

    // Bet on R32 match 1: HOME. Will be the resolved outcome.
    place(&mut scenario, ALICE, 1, betting::selection_home(), &c);
    // Resolve round 1: HOME wins; bracket populates Final match 2 home slot.
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);

    // Bet on Final match 2: HOME. Will be the resolved outcome.
    place(&mut scenario, ALICE, 2, betting::selection_home(), &c);
    // Resolve round 2 (Final): HOME wins.
    submit_knockout(&mut scenario, 2, vector[betting::selection_home()]);

    scenario.next_tx(ALICE);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        // 1 (group) + 2 (R32) + 13 (Final) = 16.
        assert_eq!(pool::score_of<SUI>(&p, ALICE), 16);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-032: incorrect and absent predictions award zero. ALICE bets the WRONG
/// outcome on the group match and places no other bets -> total 0.
#[test]
fun incorrect_and_absent_predictions_award_zero() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c);

    register(&mut scenario, ALICE);

    // Bet AWAY on group match 0, but the resolved outcome will be HOME -> wrong.
    place(&mut scenario, ALICE, 0, betting::selection_away(), &c);
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[ARG, FRA]);

    // No bets on rounds 1 / 2 (absent). Resolve them so all rounds finish.
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);
    submit_knockout(&mut scenario, 2, vector[betting::selection_home()]);

    scenario.next_tx(ALICE);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        assert_eq!(pool::score_of<SUI>(&p, ALICE), 0);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-033: the full default weight schedule sums correctly. BOB predicts one
/// match per phase correctly across the schedule group=1,R32=2,R16=3,QF=5,SF=8,
/// Final=13 -> total 32. Uses a dedicated 6-round competition.
#[test]
fun full_weight_schedule_total_is_sum() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);

    // Freeze a 6-round competition, one match per round, default weights.
    freeze_full_schedule_competition(&mut scenario);
    scenario.next_tx(CREATOR);
    {
        let comp = scenario.take_immutable<Competition>();
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        test_scenario::return_immutable(comp);
        scenario.next_tx(CREATOR);
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        pool::activate<SUI>(&mut p, &cap, &c);
        test_scenario::return_shared(p);
        transfer::public_transfer(cap, CREATOR);
    };
    scenario.next_tx(CREATOR);

    register(&mut scenario, BOB);

    // Round 0 group (match 0). Bet HOME (the resolved outcome).
    place(&mut scenario, BOB, 0, betting::selection_home(), &c);
    submit_group(&mut scenario, 0, vector[betting::selection_home()], vector[0, 1]);

    // Rounds 1..5 are knockout; one match each (indices 1..5), all resolved HOME.
    let mut r = 1;
    while (r <= 5) {
        place(&mut scenario, BOB, r, betting::selection_home(), &c);
        submit_knockout(&mut scenario, r, vector[betting::selection_home()]);
        r = r + 1;
    };

    scenario.next_tx(BOB);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        // 1 + 2 + 3 + 5 + 8 + 13 = 32.
        assert_eq!(pool::score_of<SUI>(&p, BOB), 32);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// Freeze a 6-round single-match-per-round competition with the spec's default
/// weight schedule (group=1, R32=2, R16=3, QF=5, SF=8, Final=13). Each knockout
/// round's match references the previous match's winner into its home slot via a
/// bracket ref, and seeds the away slot from the group seeding for round 1.
fun freeze_full_schedule_competition(scenario: &mut test_scenario::Scenario) {
    let teams = vector[
        competition::new_team(b"T0"),
        competition::new_team(b"T1"),
        competition::new_team(b"T2"),
        competition::new_team(b"T3"),
    ];
    let rounds = vector[
        competition::new_round(b"Group", false),
        competition::new_round(b"R32", true),
        competition::new_round(b"R16", true),
        competition::new_round(b"QF", true),
        competition::new_round(b"SF", true),
        competition::new_round(b"Final", true),
    ];
    let nt = competition::no_team();
    // Match i belongs to round i; kickoffs spaced so windows never collide.
    let matches = vector[
        competition::new_match(0, 0, 1, 1_000_000, 1),
        competition::new_match(1, nt, nt, 2_000_000, 2),
        competition::new_match(2, nt, nt, 3_000_000, 3),
        competition::new_match(3, nt, nt, 4_000_000, 5),
        competition::new_match(4, nt, nt, 5_000_000, 8),
        competition::new_match(5, nt, nt, 6_000_000, 13),
    ];
    // Winner of match i feeds slot 0 (home) of match i+1 (for i in 1..4).
    let bracket = vector[
        competition::new_bracket_ref(1, 2, 0),
        competition::new_bracket_ref(2, 3, 0),
        competition::new_bracket_ref(3, 4, 0),
        competition::new_bracket_ref(4, 5, 0),
    ];
    competition::freeze_for_testing(teams, rounds, matches, bracket, scenario.ctx());
}

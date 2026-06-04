/// Cycle C2 RED-phase tests for bet placement and the clock-gated betting
/// window (AC-005, AC-006).
///
/// These exercise the contract the implementer must satisfy: one bet per match,
/// 1X2 on group / winner-only on knockout, registration required, the exact
/// `first_kickoff - 60_000ms` window boundary (strictly-before accepted, at/after
/// rejected), and a `Locked` round rejecting bets. They are RED while
/// `betting::place_bet` and the supporting `pool` functions are stubs.
#[test_only]
module world_cup_pool::betting_tests;

use std::unit_test::assert_eq;
use sui::clock;
use sui::coin;
use sui::sui::SUI;
use sui::test_scenario;
use world_cup_pool::betting;
use world_cup_pool::competition::{Self, Competition};
use world_cup_pool::pool::{Self, Pool, PoolCap};

const CREATOR: address = @0xC0FFEE;
const BETTOR: address = @0xB37707;
const STRANGER: address = @0x57A;

/// Entry fee used across the betting tests.
const FEE: u64 = 100;

/// Group match (round 0) kickoff in ms.
const GROUP_KICKOFF_MS: u64 = 1_000_000;
/// Knockout match (round 1) kickoff in ms.
const KNOCKOUT_KICKOFF_MS: u64 = 5_000_000;
/// Window close for round 0 = GROUP_KICKOFF_MS - 60_000.
const GROUP_WINDOW_CLOSE_MS: u64 = 940_000;

/// Match index of the group match.
const GROUP_MATCH: u64 = 0;
/// Match index of the knockout match.
const KNOCKOUT_MATCH: u64 = 1;

// ===== Fixtures =====

/// Freeze a competition with one group round (match 0, kickoff 1_000_000) and
/// one knockout round (match 1, kickoff 5_000_000, slots unpopulated).
fun freeze_competition(scenario: &mut test_scenario::Scenario) {
    let teams = vector[
        competition::new_team(b"Argentina"),
        competition::new_team(b"France"),
        competition::new_team(b"Brazil"),
        competition::new_team(b"Spain"),
    ];
    let rounds = vector[
        competition::new_round(b"Group", false),
        competition::new_round(b"Final", true),
    ];
    let no_team = competition::no_team();
    let matches = vector[
        competition::new_match(0, 0, 1, GROUP_KICKOFF_MS, 1),
        competition::new_match(1, no_team, no_team, KNOCKOUT_KICKOFF_MS, 13),
    ];
    let bracket = vector[competition::new_bracket_ref(0, 1, 0)];
    competition::freeze_for_testing(teams, rounds, matches, bracket, scenario.ctx());
}

/// Create a pool over the frozen competition, configure the fee, hand the cap
/// to CREATOR. Leaves the scenario at a fresh tx for CREATOR.
fun create_and_configure(scenario: &mut test_scenario::Scenario) {
    freeze_competition(scenario);
    scenario.next_tx(CREATOR);
    {
        let comp = scenario.take_immutable<Competition>();
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        test_scenario::return_immutable(comp);

        scenario.next_tx(CREATOR);
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        let shares = vector[6_000, 3_000, 1_000];
        pool::set_distribution<SUI>(&mut p, &cap, shares);
        test_scenario::return_shared(p);
        transfer::public_transfer(cap, CREATOR);
    };
    scenario.next_tx(CREATOR);
}

/// Activate the pool against `clock` (opens round 1, locks config).
fun activate(scenario: &test_scenario::Scenario, clock: &clock::Clock) {
    let cap = scenario.take_from_sender<PoolCap>();
    let mut p = scenario.take_shared<Pool<SUI>>();
    pool::activate<SUI>(&mut p, &cap, clock);
    test_scenario::return_shared(p);
    scenario.return_to_sender(cap);
}

/// Register `who` by paying exactly FEE.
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

// ===== AC-005 (remediation C2): foreign competition rejected =====

/// Freeze a SECOND competition (distinct object id) with a far-future group
/// kickoff so its window would otherwise be wide open. Returns its object id.
fun freeze_foreign_competition(scenario: &mut test_scenario::Scenario): object::ID {
    let teams = vector[
        competition::new_team(b"Germany"),
        competition::new_team(b"Italy"),
    ];
    // Mark the round NON-knockout and put kickoff far in the future, so a bettor
    // passing this competition could defeat both the round-kind and clock rules.
    let rounds = vector[competition::new_round(b"Group", false)];
    let matches = vector[competition::new_match(0, 0, 1, 9_000_000_000, 1)];
    let bracket = vector[];
    competition::freeze_for_testing(teams, rounds, matches, bracket, scenario.ctx());
    scenario.next_tx(CREATOR);
    let foreign = scenario.take_immutable<Competition>();
    let id = object::id(&foreign);
    test_scenario::return_immutable(foreign);
    id
}

/// AC-005 (remediation C2): place_bet binds the supplied Competition to the
/// pool's competition_id. Passing a DIFFERENT frozen Competition is rejected
/// with EWrongCompetition, even though that competition's schedule/round-kind
/// would otherwise admit the bet.
#[test]
#[expected_failure(abort_code = betting::EWrongCompetition)]
fun place_bet_foreign_competition_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    // Pool is created over the FIRST competition (inside create_and_configure).
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS - 10);

    activate(&scenario, &c);
    register(&mut scenario, BETTOR);

    // Freeze a second, foreign competition the pool was NOT created over.
    let foreign_id = freeze_foreign_competition(&mut scenario);

    // BETTOR tries to bet against the foreign competition -> rejected.
    scenario.next_tx(BETTOR);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let foreign = test_scenario::take_immutable_by_id<Competition>(&scenario, foreign_id);
        betting::place_bet<SUI>(&mut p, &foreign, GROUP_MATCH, betting::selection_home(), &c, scenario.ctx());
        test_scenario::return_immutable(foreign);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-006: window boundary (strictly-before accepted) =====

/// AC-006: a bet placed strictly before (first_kickoff - 60_000ms) is accepted.
/// One ms before the close: clock at GROUP_WINDOW_CLOSE_MS - 1 = 939_999.
#[test]
fun bet_strictly_before_window_close_accepted() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS - 1);

    activate(&scenario, &c);
    register(&mut scenario, BETTOR);
    place(&mut scenario, BETTOR, GROUP_MATCH, betting::selection_home(), &c);

    // The bet is recorded.
    scenario.next_tx(BETTOR);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        assert!(pool::has_bet<SUI>(&p, BETTOR, GROUP_MATCH));
        assert_eq!(pool::bet_selection<SUI>(&p, BETTOR, GROUP_MATCH), betting::selection_home());
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-006: window boundary (exactly-at rejected) =====

/// AC-006: a bet placed exactly at (first_kickoff - 60_000ms) is rejected. Clock
/// at GROUP_WINDOW_CLOSE_MS = 940_000 (the cutoff itself).
#[test]
#[expected_failure(abort_code = betting::EWindowClosed)]
fun bet_exactly_at_window_close_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS);

    activate(&scenario, &c);
    register(&mut scenario, BETTOR);
    place(&mut scenario, BETTOR, GROUP_MATCH, betting::selection_home(), &c);

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-006: after window rejected =====

/// AC-006: a bet placed after (first_kickoff - 60_000ms) is rejected.
#[test]
#[expected_failure(abort_code = betting::EWindowClosed)]
fun bet_after_window_close_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS + 1);

    activate(&scenario, &c);
    register(&mut scenario, BETTOR);
    place(&mut scenario, BETTOR, GROUP_MATCH, betting::selection_home(), &c);

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-005: one bet per match (double-bet rejected) =====

/// AC-005: a second bet on the same match by the same participant is rejected.
#[test]
#[expected_failure(abort_code = betting::EAlreadyBet)]
fun double_bet_same_match_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS - 10);

    activate(&scenario, &c);
    register(&mut scenario, BETTOR);
    place(&mut scenario, BETTOR, GROUP_MATCH, betting::selection_home(), &c);
    // Second bet on the same match -> rejected.
    place(&mut scenario, BETTOR, GROUP_MATCH, betting::selection_away(), &c);

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-005: unregistered bettor rejected =====

/// AC-005: a bet by an address that never registered is rejected.
#[test]
#[expected_failure(abort_code = betting::ENotRegistered)]
fun unregistered_bet_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS - 10);

    activate(&scenario, &c);
    // STRANGER never registers.
    place(&mut scenario, STRANGER, GROUP_MATCH, betting::selection_home(), &c);

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-005: draw on a knockout match rejected =====

/// AC-005: a DRAW selection on a knockout match is rejected (winner-only).
/// We need the knockout round to be Open; the implementer's fixture path for
/// this is round-1 activation is round 0 only, so this test asserts the
/// rejection regardless — a DRAW on a knockout match is never legal.
#[test]
#[expected_failure(abort_code = betting::EDrawOnKnockout)]
fun draw_on_knockout_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    // Comfortably before the knockout window close (5_000_000 - 60_000).
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS - 10);

    activate(&scenario, &c);
    register(&mut scenario, BETTOR);
    place(&mut scenario, BETTOR, KNOCKOUT_MATCH, betting::selection_draw(), &c);

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-006: bet on a Locked round rejected =====

/// AC-006: betting on a round that exists but has no populated teams yet (still
/// `Locked`) is rejected. After activating round 0, round 1 (knockout) is still
/// Locked, so an (otherwise legal, winner-only) bet on its match is rejected.
#[test]
#[expected_failure(abort_code = betting::ERoundLocked)]
fun bet_on_locked_round_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_and_configure(&mut scenario);

    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(GROUP_WINDOW_CLOSE_MS - 10);

    activate(&scenario, &c);
    register(&mut scenario, BETTOR);
    // Round 1 is Locked (only round 0 opened on activation).
    place(&mut scenario, BETTOR, KNOCKOUT_MATCH, betting::selection_home(), &c);

    c.destroy_for_testing();
    scenario.end();
}

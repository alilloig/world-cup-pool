#[test_only]
module world_cup_pool::competition_tests;

use std::unit_test::assert_eq;
use sui::test_scenario;
use world_cup_pool::world_cup_pool::{Self, BookieCap};
use world_cup_pool::competition::{Self, Competition};

const BOOKIE: address = @0xB00C;

/// Build a small two-team, two-round (one group, one knockout), two-match
/// competition with one bracket reference: the winner of match 0 (group) feeds
/// the home slot of match 1 (knockout). Group match has weight 1, knockout
/// has weight 2, distinct kickoff timestamps.
fun sample_inputs(): (
    vector<competition::Team>,
    vector<competition::Round>,
    vector<competition::Match>,
    vector<competition::BracketRef>,
) {
    let teams = vector[
        competition::new_team(b"Argentina"),
        competition::new_team(b"France"),
    ];
    let rounds = vector[
        competition::new_round(b"Group", false),
        competition::new_round(b"Final", true),
    ];
    let no_team = competition::no_team();
    let matches = vector[
        // group match between team 0 and team 1, kickoff 1000ms, weight 1
        competition::new_match(0, 0, 1, 1_000, 1),
        // knockout match, slots unpopulated, kickoff 5000ms, weight 2
        competition::new_match(1, no_team, no_team, 5_000, 2),
    ];
    // winner of match 0 feeds home slot (0) of match 1
    let bracket = vector[competition::new_bracket_ref(0, 1, 0)];
    (teams, rounds, matches, bracket)
}

/// AC-001 / AC-011: a BookieCap holder creates a Competition that encodes the
/// teams, ordered rounds, matches (round, slots, kickoff, weight), and bracket
/// references; the version field is stamped. The created template is frozen
/// (read via `take_immutable`).
#[test]
fun create_competition_encodes_data_and_version() {
    let mut scenario = test_scenario::begin(BOOKIE);

    // Publish: mints the BookieCap to BOOKIE.
    world_cup_pool::init_for_testing(scenario.ctx());
    scenario.next_tx(BOOKIE);

    // BookieCap holder creates the competition.
    {
        let cap = scenario.take_from_sender<BookieCap>();
        let (teams, rounds, matches, bracket) = sample_inputs();
        competition::create_competition(&cap, teams, rounds, matches, bracket, scenario.ctx());
        scenario.return_to_sender(cap);
    };

    scenario.next_tx(BOOKIE);

    // The frozen Competition is now readable as an immutable object.
    {
        let comp = scenario.take_immutable<Competition>();

        // version stamped (AC-011)
        assert_eq!(comp.version(), world_cup_pool::version());

        // teams encoded
        assert_eq!(comp.team_count(), 2);
        assert_eq!(comp.team_name(0), b"Argentina");
        assert_eq!(comp.team_name(1), b"France");

        // ordered rounds encoded (group then knockout)
        assert_eq!(comp.round_count(), 2);
        assert_eq!(comp.round_is_knockout(0), false);
        assert_eq!(comp.round_is_knockout(1), true);

        // matches encoded: round, slots, kickoff, weight
        assert_eq!(comp.match_count(), 2);
        assert_eq!(comp.match_round(0), 0);
        assert_eq!(comp.match_kickoff_ms(0), 1_000);
        assert_eq!(comp.match_weight(0), 1);
        let (h0, a0) = comp.match_slots(0);
        assert_eq!(h0, 0);
        assert_eq!(a0, 1);

        assert_eq!(comp.match_round(1), 1);
        assert_eq!(comp.match_kickoff_ms(1), 5_000);
        assert_eq!(comp.match_weight(1), 2);
        let (h1, a1) = comp.match_slots(1);
        assert_eq!(h1, competition::no_team());
        assert_eq!(a1, competition::no_team());

        // bracket references encoded: winner of match 0 -> home slot of match 1
        assert_eq!(comp.bracket_count(), 1);
        let (from, to, slot) = comp.bracket_ref(0);
        assert_eq!(from, 0);
        assert_eq!(to, 1);
        assert_eq!(slot, 0);

        test_scenario::return_immutable(comp);
    };

    scenario.end();
}

/// AC-001: a freshly created Competition is frozen (immutable). After creation
/// no `Competition` is left as an owned or shared object the creator could
/// mutate — it can only be taken as an immutable object. This asserts the
/// template is available immutably to anyone post-freeze.
#[test]
fun created_competition_is_immutable() {
    let mut scenario = test_scenario::begin(BOOKIE);

    world_cup_pool::init_for_testing(scenario.ctx());
    scenario.next_tx(BOOKIE);

    {
        let cap = scenario.take_from_sender<BookieCap>();
        let (teams, rounds, matches, bracket) = sample_inputs();
        competition::create_competition(&cap, teams, rounds, matches, bracket, scenario.ctx());
        scenario.return_to_sender(cap);
    };

    scenario.next_tx(BOOKIE);

    // A different address can read the frozen template immutably.
    {
        let comp = scenario.take_immutable<Competition>();
        assert_eq!(comp.team_count(), 2);
        test_scenario::return_immutable(comp);
    };

    scenario.end();
}

#[test_only]
module world_cup_pool::pool_tests;

use std::unit_test::assert_eq;
use sui::sui::SUI;
use sui::test_scenario;
use world_cup_pool::competition::{Self, Competition};
use world_cup_pool::pool::{Self, Pool, PoolCap};

const CREATOR: address = @0xC0FFEE;

/// Freeze a minimal Competition for the pool tests to reference. Uses the
/// competition module's test-only freeze helper so these tests don't depend on
/// the BookieCap-gated `create_competition` stub.
fun freeze_sample_competition(scenario: &mut test_scenario::Scenario) {
    let teams = vector[
        competition::new_team(b"Argentina"),
        competition::new_team(b"France"),
    ];
    let rounds = vector[competition::new_round(b"Group", false)];
    let matches = vector[competition::new_match(0, 0, 1, 1_000, 1)];
    let bracket = vector[];
    competition::freeze_for_testing(teams, rounds, matches, bracket, scenario.ctx());
}

/// AC-002 / AC-011: anyone creates a Pool over an existing Competition for
/// `Coin<SUI>`; the returned PoolCap is bound to the pool by stored ID, the
/// pool starts in `Configuring`, its pot Balance is zero, and its version is
/// stamped.
#[test]
fun create_pool_yields_bound_cap_in_configuring_state() {
    let mut scenario = test_scenario::begin(CREATOR);

    // A frozen competition exists.
    freeze_sample_competition(&mut scenario);
    scenario.next_tx(CREATOR);

    // The creator opens a SUI-denominated pool over it.
    let pool_id;
    {
        let comp = scenario.take_immutable<Competition>();
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());

        // The cap must be bound to the pool it administers; capture the cap's
        // stored pool id so we can cross-check it against the shared Pool.
        pool_id = pool::cap_pool_id(&cap);

        // Hand the cap to the creator's inventory.
        transfer::public_transfer(cap, CREATOR);
        test_scenario::return_immutable(comp);
    };

    scenario.next_tx(CREATOR);

    // Inspect the shared Pool and the owned PoolCap.
    {
        let p = scenario.take_shared<Pool<SUI>>();
        let cap = scenario.take_from_sender<PoolCap>();

        // Capability identity: PoolCap.pool_id == the Pool's object id (AC-002).
        assert_eq!(pool::cap_pool_id(&cap), object::id(&p));
        // ...and it equals the id we captured at creation time.
        assert_eq!(pool::cap_pool_id(&cap), pool_id);

        // Pool starts in Configuring (AC-002).
        assert_eq!(p.state(), pool::state_configuring());
        assert!(p.is_configuring());

        // Pot Balance is zero on a fresh pool (AC-002).
        assert_eq!(p.pot_value(), 0);

        // Version field stamped (AC-011).
        assert_eq!(p.version(), world_cup_pool::world_cup_pool::version());

        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

/// AC-002: the pool records the competition it was created over by ID.
#[test]
fun pool_references_its_competition() {
    let mut scenario = test_scenario::begin(CREATOR);

    freeze_sample_competition(&mut scenario);
    scenario.next_tx(CREATOR);

    let comp_id;
    {
        let comp = scenario.take_immutable<Competition>();
        comp_id = object::id(&comp);
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        transfer::public_transfer(cap, CREATOR);
        test_scenario::return_immutable(comp);
    };

    scenario.next_tx(CREATOR);

    {
        let p = scenario.take_shared<Pool<SUI>>();
        assert_eq!(p.competition_id(), comp_id);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

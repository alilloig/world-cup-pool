#[test_only]
module world_cup_pool::pool_tests;

use std::unit_test::assert_eq;
use sui::clock;
use sui::coin;
use sui::sui::SUI;
use sui::test_scenario;
use world_cup_pool::competition::{Self, Competition};
use world_cup_pool::pool::{Self, Pool, PoolCap};

const CREATOR: address = @0xC0FFEE;
const ALICE: address = @0xA11CE;
const BOB: address = @0xB0B;

/// Entry fee used across the C2 config/registration tests.
const FEE: u64 = 100;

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

// ===================================================================
// Cycle C2: configuration (AC-003) + registration (AC-004) RED tests
// ===================================================================

/// Create a SUI pool over a freshly frozen sample competition and hand the
/// PoolCap to CREATOR. Leaves the scenario on a fresh CREATOR tx with the shared
/// Pool and the owned PoolCap available.
fun create_pool_for_creator(scenario: &mut test_scenario::Scenario) {
    freeze_sample_competition(scenario);
    scenario.next_tx(CREATOR);
    {
        let comp = scenario.take_immutable<Competition>();
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        transfer::public_transfer(cap, CREATOR);
        test_scenario::return_immutable(comp);
    };
    scenario.next_tx(CREATOR);
}

// ----- AC-003: config settable only in Configuring -----

/// AC-003: while Configuring, the PoolCap holder sets the entry fee and a valid
/// N-tier bps distribution (shares sum to exactly 10_000); both are stored.
#[test]
fun configure_fee_and_distribution_in_configuring() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();

        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        let shares = vector[5_000, 3_000, 2_000];
        pool::set_distribution<SUI>(&mut p, &cap, shares);

        assert_eq!(pool::entry_fee<SUI>(&p), FEE);
        let stored = pool::distribution<SUI>(&p);
        assert_eq!(stored.length(), 3);
        assert_eq!(stored[0], 5_000);
        assert_eq!(stored[1], 3_000);
        assert_eq!(stored[2], 2_000);

        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

/// AC-003: a single-tier distribution of [10_000] is accepted (N == 1, the
/// lower bound of 1 <= N <= MAX_TIERS).
#[test]
fun single_tier_distribution_accepted() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();

        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        let stored = pool::distribution<SUI>(&p);
        assert_eq!(stored.length(), 1);
        assert_eq!(stored[0], 10_000);

        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

/// AC-003: a distribution whose bps shares do not sum to exactly 10_000 is
/// rejected.
#[test]
#[expected_failure(abort_code = pool::EBadDistribution)]
fun distribution_not_summing_to_10000_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        // 5000 + 3000 + 1000 = 9000 != 10000 -> rejected.
        pool::set_distribution<SUI>(&mut p, &cap, vector[5_000, 3_000, 1_000]);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

/// AC-003: a distribution with more than MAX_TIERS tiers is rejected. Build a
/// (MAX_TIERS + 1)-length vector that still sums to 10_000 so the only failing
/// invariant is the tier count.
#[test]
#[expected_failure(abort_code = pool::ETierCount)]
fun too_many_tiers_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();

        let n = pool::max_tiers() + 1;
        let mut shares = vector[];
        let mut i = 0;
        while (i < n - 1) {
            shares.push_back(1);
            i = i + 1;
        };
        // Last tier carries the remainder so the sum is exactly 10_000.
        shares.push_back(pool::total_bps() - (n - 1));
        pool::set_distribution<SUI>(&mut p, &cap, shares);

        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

/// AC-003: after the pool is activated (leaves Configuring), a later
/// set_entry_fee call is rejected.
#[test]
#[expected_failure(abort_code = pool::ENotConfiguring)]
fun set_fee_after_activation_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    let c = clock::create_for_testing(scenario.ctx());
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();

        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        // Activate: leaves Configuring and locks config.
        pool::activate<SUI>(&mut p, &cap, &c);
        // Post-lock config change -> rejected.
        pool::set_entry_fee<SUI>(&mut p, &cap, 200);

        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// AC-003: after activation, a later set_distribution call is rejected.
#[test]
#[expected_failure(abort_code = pool::ENotConfiguring)]
fun set_distribution_after_activation_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    let c = clock::create_for_testing(scenario.ctx());
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();

        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        pool::activate<SUI>(&mut p, &cap, &c);
        pool::set_distribution<SUI>(&mut p, &cap, vector[6_000, 4_000]);

        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// AC-006: activation opens round 1 (round 0 transitions Locked -> Open) and the
/// pool leaves Configuring.
#[test]
fun activation_opens_round_one_and_locks_config() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    let c = clock::create_for_testing(scenario.ctx());
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();

        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);

        // Before activation round 0 is Locked.
        assert_eq!(pool::round_status<SUI>(&p, 0), pool::round_locked());

        pool::activate<SUI>(&mut p, &cap, &c);

        // After activation: no longer Configuring, round 0 Open.
        assert!(!p.is_configuring());
        assert_eq!(pool::round_status<SUI>(&p, 0), pool::round_open());

        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

// ----- AC-004: registration -----

/// AC-004: a participant registers by paying exactly the entry fee; the fee is
/// escrowed into the pot, the participant count increments, and the address is
/// recorded as registered.
#[test]
fun register_pays_exact_fee_into_pot() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    let c = clock::create_for_testing(scenario.ctx());
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        pool::activate<SUI>(&mut p, &cap, &c);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    // ALICE registers paying exactly FEE.
    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let payment = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
        pool::register<SUI>(&mut p, payment, scenario.ctx());

        assert!(pool::is_registered<SUI>(&p, ALICE));
        assert_eq!(pool::participant_count<SUI>(&p), 1);
        // Pot now holds exactly the entry fee.
        assert_eq!(p.pot_value(), FEE);

        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// AC-004: the escrowed pot total always equals entry_fee * registered count.
/// Two distinct participants register; pot == 2 * FEE.
#[test]
fun pot_equals_fee_times_participants() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    let c = clock::create_for_testing(scenario.ctx());
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        pool::activate<SUI>(&mut p, &cap, &c);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let payment = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
        pool::register<SUI>(&mut p, payment, scenario.ctx());
        test_scenario::return_shared(p);
    };

    scenario.next_tx(BOB);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let payment = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
        pool::register<SUI>(&mut p, payment, scenario.ctx());

        assert_eq!(pool::participant_count<SUI>(&p), 2);
        assert_eq!(p.pot_value(), FEE * 2);

        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// AC-004: registering twice from the same address is rejected.
#[test]
#[expected_failure(abort_code = pool::EAlreadyRegistered)]
fun double_register_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    let c = clock::create_for_testing(scenario.ctx());
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        pool::activate<SUI>(&mut p, &cap, &c);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let first = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
        pool::register<SUI>(&mut p, first, scenario.ctx());
        test_scenario::return_shared(p);
    };

    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let second = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
        pool::register<SUI>(&mut p, second, scenario.ctx());
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// AC-004 (remediation C2): config is frozen once anyone has registered, so a
/// later set_entry_fee call is rejected — preserving the pot invariant
/// `pot == entry_fee * participant_count`. Here registration happens while the
/// pool is still Configuring (register has no state guard), so the rejection is
/// driven by the new ERegistrationStarted guard, not ENotConfiguring.
#[test]
#[expected_failure(abort_code = pool::ERegistrationStarted)]
fun set_fee_after_registration_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    // Configure the fee while Configuring.
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    // ALICE registers (still Configuring) paying exactly FEE.
    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let payment = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
        pool::register<SUI>(&mut p, payment, scenario.ctx());
        test_scenario::return_shared(p);
    };

    // Config is now frozen: changing the fee is rejected.
    scenario.next_tx(CREATOR);
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, 200);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

/// AC-004 (remediation C2): the same config-freeze applies to set_distribution
/// once a participant has registered.
#[test]
#[expected_failure(abort_code = pool::ERegistrationStarted)]
fun set_distribution_after_registration_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let payment = coin::mint_for_testing<SUI>(FEE, scenario.ctx());
        pool::register<SUI>(&mut p, payment, scenario.ctx());
        test_scenario::return_shared(p);
    };

    scenario.next_tx(CREATOR);
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_distribution<SUI>(&mut p, &cap, vector[6_000, 4_000]);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.end();
}

/// AC-004: a registration paying more than the entry fee is rejected (the fee
/// must be exact).
#[test]
#[expected_failure(abort_code = pool::EWrongFee)]
fun register_wrong_fee_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    create_pool_for_creator(&mut scenario);

    let c = clock::create_for_testing(scenario.ctx());
    {
        let cap = scenario.take_from_sender<PoolCap>();
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, vector[10_000]);
        pool::activate<SUI>(&mut p, &cap, &c);
        scenario.return_to_sender(cap);
        test_scenario::return_shared(p);
    };

    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        // Pays FEE + 1 -> not exact -> rejected.
        let overpay = coin::mint_for_testing<SUI>(FEE + 1, scenario.ctx());
        pool::register<SUI>(&mut p, overpay, scenario.ctx());
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

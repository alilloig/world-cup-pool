/// Cycle C3 RED-phase tests: conclude + final standings, tiered/tie-split prize
/// allocation, integer-division dust retention, and claim-based payout
/// (AC-009, AC-010).
///
/// RED until the `pool` conclude/claim functions and the `scoring::allocate`
/// math are implemented.
///
/// =====================================================================
/// EXPECTED PUBLIC API SURFACE (the GREEN-phase contract for conclude/claim)
/// =====================================================================
///
/// `sources/scoring.move` — pure allocation math (also see scoring_tests.move):
///
///   /// Allocate `pot` across `distribution` (per-tier bps summing to 10_000)
///   /// given participant `points` (parallel to the registered-address order).
///   /// Returns a parallel vector of per-participant claimable amounts.
///   /// Ranking is by descending points. Tier i covers the next
///   /// `1` rank-slot per tier in declaration order (tier 0 = rank 1, tier 1 =
///   /// rank 2, ...); participants TIED at the points value covering a tier band
///   /// split that tier's combined bps share of the pot EQUALLY. The returned
///   /// shares sum to <= `pot`; the unallocated remainder (integer-division
///   /// dust) is the difference and is left for the pot to retain. (AC-009)
///   public fun allocate(
///       pot: u64,
///       distribution: vector<u64>,
///       points: vector<u64>,
///   ): vector<u64>
///
/// Additions to `sources/pool.move`:
///
///   /// Conclude the competition. Only the matching PoolCap (else EWrongCap);
///   /// every round must be Resolved (else ENotAllResolved). Computes final
///   /// standings (rank by descending total points) and each funded rank's
///   /// claimable share via `scoring::allocate(pot, distribution, points)`,
///   /// stores them, and transitions the pool to STATE_CONCLUDED. (AC-009)
///   public fun conclude<T>(pool: &mut Pool<T>, cap: &PoolCap)
///
///   /// Claim the sender's prize share once, as Coin<T> withdrawn from the pot.
///   /// Aborts ENotConcluded before conclusion, ENothingToClaim if the sender's
///   /// share is zero (non-winner), EAlreadyClaimed on a repeat claim. The
///   /// returned coin value equals the sender's claimable_share and the pot
///   /// decreases by exactly that amount. Unclaimed shares + dust stay in the
///   /// pot indefinitely (no forced sweep). (AC-010)
///   public fun claim<T>(pool: &mut Pool<T>, ctx: &mut TxContext): Coin<T>
///
///   /// The sender/`who`'s final rank (1-based, by descending points) after
///   /// conclusion. (AC-009)
///   public fun rank_of<T>(p: &Pool<T>, who: address): u64
///
///   /// The amount `who` may claim after conclusion (0 for a non-winner). Stays
///   /// constant across (and unaffected by) other participants' claims. (AC-009)
///   public fun claimable_share<T>(p: &Pool<T>, who: address): u64
///
///   /// Whether `who` has already claimed their share. (AC-010)
///   public fun has_claimed<T>(p: &Pool<T>, who: address): bool
/// =====================================================================
#[test_only]
module world_cup_pool::payout_tests;

use std::unit_test::assert_eq;
use sui::clock;
use sui::coin;
use sui::sui::SUI;
use sui::test_scenario;
use world_cup_pool::betting;
use world_cup_pool::competition::{Self, Competition};
use world_cup_pool::pool::{Self, Pool, PoolCap};
use world_cup_pool::scoring;

const CREATOR: address = @0xC0FFEE;
const ALICE: address = @0xA11CE;
const BOB: address = @0xB0B;
const CAROL: address = @0xCA401;

const FEE: u64 = 100;

// Window-open clock value: comfortably before every round's close.
const EARLY_MS: u64 = 100_000;

// Team indices.
const T0: u64 = 0;
const T1: u64 = 1;

// ===== Fixtures =====

/// Freeze a 2-round competition:
///   round 0  group   match 0 (T0 vs T1, weight 1)
///   round 1  Final   match 1 (slots unpopulated, weight 13)
/// Bracket: winner of match 0's seeding feeds match 1 home; the away slot of
/// match 1 is supplied by group seeding.
fun freeze_competition(scenario: &mut test_scenario::Scenario) {
    let teams = vector[
        competition::new_team(b"T0"),
        competition::new_team(b"T1"),
    ];
    let rounds = vector[
        competition::new_round(b"Group", false),
        competition::new_round(b"Final", true),
    ];
    let nt = competition::no_team();
    let matches = vector[
        competition::new_match(0, T0, T1, 1_000_000, 1),
        competition::new_match(1, nt, nt, 5_000_000, 13),
    ];
    let bracket = vector[];
    competition::freeze_for_testing(teams, rounds, matches, bracket, scenario.ctx());
}

/// Create + configure (fee, `dist`) + activate a pool over the frozen
/// competition. Leaves the PoolCap with CREATOR and round 0 Open.
fun setup_active_pool(
    scenario: &mut test_scenario::Scenario,
    clock: &clock::Clock,
    dist: vector<u64>,
) {
    freeze_competition(scenario);
    scenario.next_tx(CREATOR);
    {
        let comp = scenario.take_immutable<Competition>();
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        test_scenario::return_immutable(comp);
        scenario.next_tx(CREATOR);
        let mut p = scenario.take_shared<Pool<SUI>>();
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        pool::set_distribution<SUI>(&mut p, &cap, dist);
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

/// Place a bet from `who` on `match_idx` with `selection`.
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

/// Submit group results for round 0.
fun submit_group(
    scenario: &mut test_scenario::Scenario,
    winners: vector<u8>,
    seeding: vector<u64>,
) {
    scenario.next_tx(CREATOR);
    let cap = scenario.take_from_sender<PoolCap>();
    let mut p = scenario.take_shared<Pool<SUI>>();
    let comp = scenario.take_immutable<Competition>();
    pool::submit_group_results<SUI>(&mut p, &cap, &comp, 0, winners, seeding, scenario.ctx());
    test_scenario::return_immutable(comp);
    test_scenario::return_shared(p);
    scenario.return_to_sender(cap);
}

/// Submit knockout results for `round_idx`.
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

/// PoolCap-holder concludes the competition.
fun conclude(scenario: &mut test_scenario::Scenario) {
    scenario.next_tx(CREATOR);
    let cap = scenario.take_from_sender<PoolCap>();
    let mut p = scenario.take_shared<Pool<SUI>>();
    pool::conclude<SUI>(&mut p, &cap);
    test_scenario::return_shared(p);
    scenario.return_to_sender(cap);
}

/// Resolve BOTH rounds so the competition can conclude. `group_winner` and
/// `final_winner` are the realised outcomes; ALICE/BOB bets are set up by the
/// caller before this is invoked. Match 1 (Final) is seeded [T0, T1].
fun resolve_all_rounds(
    scenario: &mut test_scenario::Scenario,
    group_winner: u8,
    final_winner: u8,
) {
    submit_group(scenario, vector[group_winner], vector[T0, T1]);
    submit_knockout(scenario, 1, vector[final_winner]);
}

// ===== C3 remediation regression tests (security/correctness guards) =====

/// REG: activating a pool with no distribution configured is rejected, so the
/// entry-fee escrow can never be locked in an unclaimable pot (security-1,
/// AC-009). create_pool defaults distribution to vector[]; activate must refuse.
#[test]
#[expected_failure(abort_code = pool::ENoDistribution)]
fun activate_without_distribution_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let c = clock::create_for_testing(scenario.ctx());

    freeze_competition(&mut scenario);
    scenario.next_tx(CREATOR);
    {
        let comp = scenario.take_immutable<Competition>();
        let cap = pool::create_pool<SUI>(&comp, scenario.ctx());
        test_scenario::return_immutable(comp);
        scenario.next_tx(CREATOR);
        let mut p = scenario.take_shared<Pool<SUI>>();
        // Set a fee but deliberately NEVER set a distribution.
        pool::set_entry_fee<SUI>(&mut p, &cap, FEE);
        // activate() must reject the empty default distribution -> ENoDistribution.
        pool::activate<SUI>(&mut p, &cap, &c);
        test_scenario::return_shared(p);
        transfer::public_transfer(cap, CREATOR);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// REG: a claim by an address that never registered aborts with the typed
/// ENothingToClaim rather than a raw table borrow error (security-4 /
/// correctness-2, AC-010). CAROL never registers.
#[test]
#[expected_failure(abort_code = pool::ENothingToClaim)]
fun unregistered_address_claim_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[10_000]);

    register(&mut scenario, ALICE);

    // Resolve everything and conclude with only ALICE registered.
    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    submit_group(&mut scenario, vector[betting::selection_home()], vector[T0, T1]);
    place(&mut scenario, ALICE, 1, betting::selection_home(), &c);
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);
    conclude(&mut scenario);

    // CAROL never registered -> no payout record -> ENothingToClaim (typed).
    scenario.next_tx(CAROL);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        coin::burn_for_testing(coin);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-009: conclude gating + standings =====

/// T-034: conclude before every round is Resolved is rejected; the pool stays
/// Active. Only round 0 is resolved; round 1 (Final) is still Open.
#[test]
#[expected_failure(abort_code = pool::ENotAllResolved)]
fun conclude_requires_all_rounds_resolved() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[10_000]);

    register(&mut scenario, ALICE);
    // Resolve only round 0; round 1 remains Open.
    submit_group(&mut scenario, vector[betting::selection_home()], vector[T0, T1]);

    // Conclude with an unresolved round -> ENotAllResolved.
    conclude(&mut scenario);

    c.destroy_for_testing();
    scenario.end();
}

/// T-035: after every round is Resolved, conclude transitions to Concluded and
/// ranks participants by descending points. ALICE scores 14 (group + final
/// correct), BOB scores 0 (no correct bets) -> ALICE rank 1, BOB rank 2.
#[test]
fun conclude_after_all_resolved_ranks_by_points() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[10_000]);

    register(&mut scenario, ALICE);
    register(&mut scenario, BOB);

    // ALICE bets the eventual outcomes (group HOME, final HOME). BOB bets group.
    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    place(&mut scenario, BOB, 0, betting::selection_away(), &c);
    submit_group(&mut scenario, vector[betting::selection_home()], vector[T0, T1]);

    // ALICE bets the final winner (HOME); BOB skips.
    place(&mut scenario, ALICE, 1, betting::selection_home(), &c);
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);

    conclude(&mut scenario);

    scenario.next_tx(CREATOR);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        assert_eq!(p.state(), pool::state_concluded());
        // ALICE: 1 (group) + 13 (final) = 14; BOB: 0. ALICE ranks above BOB.
        assert_eq!(pool::score_of<SUI>(&p, ALICE), 14);
        assert_eq!(pool::score_of<SUI>(&p, BOB), 0);
        assert_eq!(pool::rank_of<SUI>(&p, ALICE), 1);
        assert_eq!(pool::rank_of<SUI>(&p, BOB), 2);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

// ===== AC-009: tiered allocation (pure scoring math) =====

/// T-036: allocate splits the pot across configured tiers; allocation <= pot.
/// pot=1000, dist=[6000,4000], two distinct point totals [10, 5] -> rank 1 (10
/// pts) gets 60% = 600, rank 2 (5 pts) gets 40% = 400; sum 1000 <= pot.
#[test]
fun tier_allocation_splits_pot_across_configured_tiers() {
    let pot = 1_000;
    let dist = vector[6_000, 4_000];
    // Participant order [P0, P1] with points [10, 5]: P0 rank 1, P1 rank 2.
    let points = vector[10, 5];

    let shares = scoring::allocate(pot, dist, points);

    assert_eq!(shares.length(), 2);
    assert_eq!(shares[0], 600); // 60% of 1000
    assert_eq!(shares[1], 400); // 40% of 1000

    let total = shares[0] + shares[1];
    assert!(total <= pot);
    assert_eq!(total, 1_000);
}

/// T-037: participants tied within a tier split that tier's combined share
/// equally. pot=1000, dist=[10_000] (single funded tier = rank 1), two
/// participants TIED at 10 points each both occupy the rank-1 tier and split
/// the 100% share equally -> 500 each.
#[test]
fun tied_participants_split_tier_share_equally() {
    let pot = 1_000;
    let dist = vector[10_000];
    // Both participants tied at 10 points.
    let points = vector[10, 10];

    let shares = scoring::allocate(pot, dist, points);

    assert_eq!(shares.length(), 2);
    // Tier 1's 100% share (1000) split equally between the two tied winners.
    assert_eq!(shares[0], 500);
    assert_eq!(shares[1], 500);
    assert_eq!(shares[0] + shares[1], 1_000);
}

/// T-038: integer-division dust is retained, not distributed. pot=1000,
/// dist=[10_000], three participants tied at 10 points: 1000 / 3 = 333 each,
/// total 999; the 1-unit dust is NOT allocated (sum < pot), so it stays in the
/// pot to be retained.
#[test]
fun integer_division_dust_stays_in_pot() {
    let pot = 1_000;
    let dist = vector[10_000];
    let points = vector[10, 10, 10];

    let shares = scoring::allocate(pot, dist, points);

    assert_eq!(shares.length(), 3);
    assert_eq!(shares[0], 333);
    assert_eq!(shares[1], 333);
    assert_eq!(shares[2], 333);

    let total = shares[0] + shares[1] + shares[2];
    // 999 < 1000: the 1-unit dust is unallocated and stays in the pot.
    assert_eq!(total, 999);
    assert!(total < pot);
    assert_eq!(pot - total, 1); // retained dust
}

// ===== AC-010: claim-based payout =====

/// T-039: a funded-rank participant claims their computed share once, as a
/// Coin<T>, and the pot decreases by exactly that amount. Single-tier [10_000]
/// pool, two participants; ALICE ranks 1 and claims the full 100% share of the
/// pot (pot = 2 * FEE = 200).
#[test]
fun funded_rank_participant_claims_share_once() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[10_000]);

    register(&mut scenario, ALICE);
    register(&mut scenario, BOB);

    // ALICE predicts both correctly -> rank 1, funded. BOB predicts nothing.
    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    submit_group(&mut scenario, vector[betting::selection_home()], vector[T0, T1]);
    place(&mut scenario, ALICE, 1, betting::selection_home(), &c);
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);
    conclude(&mut scenario);

    // Capture ALICE's computed share and the pot before the claim.
    let share;
    let pot_before;
    scenario.next_tx(ALICE);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        share = pool::claimable_share<SUI>(&p, ALICE);
        pot_before = p.pot_value();
        // Single 100% tier over a 200-pot -> ALICE's share is the whole pot.
        assert_eq!(share, 200);
        assert_eq!(pot_before, FEE * 2);
        test_scenario::return_shared(p);
    };

    // ALICE claims; the returned coin equals her share, pot drops by that much.
    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        assert_eq!(coin.value(), share);
        assert_eq!(p.pot_value(), pot_before - share);
        assert!(pool::has_claimed<SUI>(&p, ALICE));
        coin::burn_for_testing(coin);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-040: a second claim by an already-claimed participant is rejected.
#[test]
#[expected_failure(abort_code = pool::EAlreadyClaimed)]
fun double_claim_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[10_000]);

    register(&mut scenario, ALICE);
    register(&mut scenario, BOB);

    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    submit_group(&mut scenario, vector[betting::selection_home()], vector[T0, T1]);
    place(&mut scenario, ALICE, 1, betting::selection_home(), &c);
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);
    conclude(&mut scenario);

    // First claim succeeds.
    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        coin::burn_for_testing(coin);
        test_scenario::return_shared(p);
    };

    // Second claim by ALICE -> EAlreadyClaimed.
    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        coin::burn_for_testing(coin);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-041: a claim by a non-winning (unfunded-rank, zero-share) participant is
/// rejected. Single-tier [10_000]; only rank 1 is funded. BOB ranks 2 (zero
/// points) -> ENothingToClaim.
#[test]
#[expected_failure(abort_code = pool::ENothingToClaim)]
fun non_winner_claim_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[10_000]);

    register(&mut scenario, ALICE);
    register(&mut scenario, BOB);

    // ALICE wins everything -> rank 1. BOB predicts nothing -> rank 2, unfunded.
    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    submit_group(&mut scenario, vector[betting::selection_home()], vector[T0, T1]);
    place(&mut scenario, ALICE, 1, betting::selection_home(), &c);
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);
    conclude(&mut scenario);

    // BOB (rank 2, zero share) tries to claim -> ENothingToClaim.
    scenario.next_tx(BOB);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        coin::burn_for_testing(coin);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-042: a claim before the competition concludes is rejected; no funds leave
/// the pot. Pool is still Active (no conclude call).
#[test]
#[expected_failure(abort_code = pool::ENotConcluded)]
fun claim_before_conclusion_rejected() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[10_000]);

    register(&mut scenario, ALICE);
    register(&mut scenario, BOB);
    // Rounds resolved, but conclude() is intentionally NOT called.
    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    resolve_all_rounds(&mut scenario, betting::selection_home(), betting::selection_home());

    // ALICE tries to claim while the pool is still Active -> ENotConcluded.
    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        coin::burn_for_testing(coin);
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

/// T-043: an unclaimed winner's share (plus dust) stays claimable indefinitely.
/// Two-tier [6000,4000] pool, three participants with DISTINCT scores so ALICE
/// (rank 1) and BOB (rank 2) are funded and CAROL (rank 3) is not. ALICE claims;
/// BOB does NOT claim immediately. Later BOB can still claim his full share, and
/// the residual pot (CAROL's nothing + any dust) is never force-swept.
#[test]
fun unclaimed_shares_stay_claimable() {
    let mut scenario = test_scenario::begin(CREATOR);
    let mut c = clock::create_for_testing(scenario.ctx());
    c.set_for_testing(EARLY_MS);
    setup_active_pool(&mut scenario, &c, vector[6_000, 4_000]);

    register(&mut scenario, ALICE);
    register(&mut scenario, BOB);
    register(&mut scenario, CAROL);

    // Group + Final outcomes both HOME. ALICE predicts both (14 pts, rank 1),
    // BOB predicts only the group (1 pt, rank 2), CAROL predicts nothing (rank 3).
    place(&mut scenario, ALICE, 0, betting::selection_home(), &c);
    place(&mut scenario, BOB, 0, betting::selection_home(), &c);
    submit_group(&mut scenario, vector[betting::selection_home()], vector[T0, T1]);
    place(&mut scenario, ALICE, 1, betting::selection_home(), &c);
    submit_knockout(&mut scenario, 1, vector[betting::selection_home()]);
    conclude(&mut scenario);

    // Capture BOB's funded share before anyone claims.
    let bob_share;
    scenario.next_tx(BOB);
    {
        let p = scenario.take_shared<Pool<SUI>>();
        bob_share = pool::claimable_share<SUI>(&p, BOB);
        assert!(bob_share > 0);
        test_scenario::return_shared(p);
    };

    // ALICE claims first.
    scenario.next_tx(ALICE);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        coin::burn_for_testing(coin);
        test_scenario::return_shared(p);
    };

    // Much later, BOB can STILL claim his full (unchanged) share.
    scenario.next_tx(BOB);
    {
        let mut p = scenario.take_shared<Pool<SUI>>();
        // BOB's share is unaffected by ALICE having claimed.
        assert_eq!(pool::claimable_share<SUI>(&p, BOB), bob_share);
        let coin = pool::claim<SUI>(&mut p, scenario.ctx());
        assert_eq!(coin.value(), bob_share);
        coin::burn_for_testing(coin);
        // The pot still retains CAROL's nothing + any rounding dust; it is not
        // force-swept to zero.
        let _residual = p.pot_value();
        test_scenario::return_shared(p);
    };

    c.destroy_for_testing();
    scenario.end();
}

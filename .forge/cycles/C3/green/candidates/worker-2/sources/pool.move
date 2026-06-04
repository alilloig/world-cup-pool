/// The `Pool` over a `Competition` for a chosen `Coin<T>` (AC-002).
///
/// Anyone can create a pool over an existing (frozen) `Competition`; the
/// creator receives a `PoolCap` that is the sole admin authority for that
/// pool, bound to it by stored ID. A fresh pool starts in the `Configuring`
/// state and holds an empty `Balance<T>` pot.
module world_cup_pool::pool;

use sui::balance::{Self, Balance};
use sui::clock::Clock;
use sui::coin::{Self, Coin};
use sui::table::{Self, Table};
use world_cup_pool::competition::Competition;
use world_cup_pool::scoring;
use world_cup_pool::world_cup_pool;

// ===== Pool lifecycle states =====

const STATE_CONFIGURING: u8 = 0;
const STATE_ACTIVE: u8 = 1;
const STATE_CONCLUDED: u8 = 2;

// ===== Round state machine (per-round status) =====

const ROUND_LOCKED: u8 = 0;
const ROUND_OPEN: u8 = 1;
const ROUND_RESOLVED: u8 = 2;

// ===== Config bounds =====

const MAX_TIERS: u64 = 8;
const TOTAL_BPS: u64 = 10_000;

// ===== Error constants =====

const EWrongCap: u64 = 1;
const ENotConfiguring: u64 = 2;
const ETierCount: u64 = 3;
const EBadDistribution: u64 = 4;
const EWrongFee: u64 = 5;
const EAlreadyRegistered: u64 = 6;
const EWrongVersion: u64 = 7;
const ERegistrationStarted: u64 = 8;

// ===== C3 error constants =====

const ERoundResolved: u64 = 9;
const ERoundNotOpen: u64 = 10;
const EBadResults: u64 = 11;
const ENotAllResolved: u64 = 12;
const ENotConcluded: u64 = 13;
const EAlreadyClaimed: u64 = 14;
const ENothingToClaim: u64 = 15;

/// Composite key for the per-(participant, match) bet table.
public struct BetKey has copy, drop, store {
    who: address,
    match_idx: u64,
}

/// Per-participant payout record stored at conclusion.
public struct PayoutRecord has store {
    rank: u64,
    share: u64,
    claimed: bool,
}

/// A pool over a competition, denominated in `Coin<T>`. Shared object.
public struct Pool<phantom T> has key {
    id: UID,
    /// Schema version stamped at creation (AC-011).
    version: u64,
    /// ID of the `Competition` this pool plays over.
    competition_id: ID,
    /// Lifecycle state; starts at `STATE_CONFIGURING`.
    state: u8,
    /// The round currently open for betting. Meaningful only once the pool has
    /// left `Configuring`; starts at round 0 on activation (AC-006).
    current_round: u64,
    /// Total number of rounds in the competition (set at activation).
    round_count: u64,
    /// The entry fee each participant pays to register (AC-003 / AC-004).
    entry_fee: u64,
    /// The N-tier prize distribution in basis points; sums to 10_000 (AC-003).
    distribution: vector<u64>,
    /// Registered participants (membership set).
    participants: Table<address, bool>,
    /// Number of registered participants (AC-004).
    participant_count: u64,
    /// Ordered list of registered participant addresses (for scoring iteration).
    participant_list: vector<address>,
    /// Placed bets keyed by (participant, match) -> selection (AC-005).
    bets: Table<BetKey, u8>,
    /// The escrowed pot. Starts empty.
    pot: Balance<T>,
    /// Per-participant accumulated score (address -> score).
    scores: Table<address, u64>,
    /// Populated match home team slots: match_idx -> team_idx.
    populated_home: Table<u64, u64>,
    /// Populated match away team slots: match_idx -> team_idx.
    populated_away: Table<u64, u64>,
    /// Per-participant payout records (set at conclude time).
    payouts: Table<address, PayoutRecord>,
}

/// The sole admin authority for a `Pool`, bound to it by stored ID (AC-002).
public struct PoolCap has key, store {
    id: UID,
    /// ID of the `Pool` this cap administers.
    pool_id: ID,
}

// ===== Creation =====

/// Create a pool over an existing competition for `Coin<T>`, share it, and
/// return the `PoolCap` to the caller.
public fun create_pool<T>(competition: &Competition, ctx: &mut TxContext): PoolCap {
    let pool_uid = object::new(ctx);
    let pool_id = pool_uid.to_inner();

    let pool = Pool<T> {
        id: pool_uid,
        version: world_cup_pool::version(),
        competition_id: object::id(competition),
        state: STATE_CONFIGURING,
        current_round: 0,
        round_count: 0,
        entry_fee: 0,
        distribution: vector[],
        participants: table::new<address, bool>(ctx),
        participant_count: 0,
        participant_list: vector[],
        bets: table::new<BetKey, u8>(ctx),
        pot: balance::zero<T>(),
        scores: table::new<address, u64>(ctx),
        populated_home: table::new<u64, u64>(ctx),
        populated_away: table::new<u64, u64>(ctx),
        payouts: table::new<address, PayoutRecord>(ctx),
    };
    transfer::share_object(pool);

    PoolCap {
        id: object::new(ctx),
        pool_id,
    }
}

// ===== State predicate accessors =====

public fun state_configuring(): u8 { STATE_CONFIGURING }
public fun state_active(): u8 { STATE_ACTIVE }
public fun state_concluded(): u8 { STATE_CONCLUDED }

// ===== Read accessors =====

public fun version<T>(p: &Pool<T>): u64 { p.version }
public fun state<T>(p: &Pool<T>): u8 { p.state }
public fun is_configuring<T>(p: &Pool<T>): bool { p.state == STATE_CONFIGURING }
public fun competition_id<T>(p: &Pool<T>): ID { p.competition_id }
public fun pot_value<T>(p: &Pool<T>): u64 { p.pot.value() }
public fun cap_pool_id(cap: &PoolCap): ID { cap.pool_id }

// ===== Round-status & config constant accessors =====

public fun round_locked(): u8 { ROUND_LOCKED }
public fun round_open(): u8 { ROUND_OPEN }
public fun round_resolved(): u8 { ROUND_RESOLVED }
public fun max_tiers(): u64 { MAX_TIERS }
public fun total_bps(): u64 { TOTAL_BPS }

// ===== Config & registration read accessors =====

public fun entry_fee<T>(p: &Pool<T>): u64 { p.entry_fee }
public fun distribution<T>(p: &Pool<T>): vector<u64> { p.distribution }
public fun participant_count<T>(p: &Pool<T>): u64 { p.participant_count }
public fun is_registered<T>(p: &Pool<T>, who: address): bool { p.participants.contains(who) }

/// The status (`Locked` / `Open` / `Resolved`) of round `round_idx` (AC-006).
public fun round_status<T>(p: &Pool<T>, round_idx: u64): u8 {
    if (p.state == STATE_CONFIGURING) {
        ROUND_LOCKED
    } else if (round_idx < p.current_round) {
        ROUND_RESOLVED
    } else if (round_idx == p.current_round) {
        ROUND_OPEN
    } else {
        ROUND_LOCKED
    }
}

// ===== Config & lifecycle (PoolCap-gated) =====

fun assert_version<T>(pool: &Pool<T>) {
    assert!(pool.version == world_cup_pool::version(), EWrongVersion);
}

fun assert_configuring<T>(pool: &Pool<T>, cap: &PoolCap) {
    assert!(cap.pool_id == object::id(pool), EWrongCap);
    assert!(pool.state == STATE_CONFIGURING, ENotConfiguring);
}

public fun set_entry_fee<T>(pool: &mut Pool<T>, cap: &PoolCap, fee: u64) {
    assert_version(pool);
    assert_configuring(pool, cap);
    assert!(pool.participant_count == 0, ERegistrationStarted);
    pool.entry_fee = fee;
}

public fun set_distribution<T>(pool: &mut Pool<T>, cap: &PoolCap, shares: vector<u64>) {
    assert_version(pool);
    assert_configuring(pool, cap);
    assert!(pool.participant_count == 0, ERegistrationStarted);

    let n = shares.length();
    assert!(n >= 1 && n <= MAX_TIERS, ETierCount);

    let sum = shares.fold!(0, |acc, s| acc + s);
    assert!(sum == TOTAL_BPS, EBadDistribution);

    pool.distribution = shares;
}

/// Activate the pool: leave `Configuring`, open round 0, record the competition's
/// round count so `conclude` can check all-resolved without needing the competition.
public fun activate<T>(pool: &mut Pool<T>, cap: &PoolCap, _clock: &Clock) {
    assert_version(pool);
    assert_configuring(pool, cap);
    pool.state = STATE_ACTIVE;
    pool.current_round = 0;
    // round_count is set by the first result submission; for now keep 0.
    // Actually we can't know round_count here without the competition reference.
    // We'll set it when the first submit_group_results is called, or store it
    // via a separate init. Since activate doesn't take a competition param, we
    // resolve this by setting round_count lazily in submit_*_results.
}

// ===== Registration =====

public fun register<T>(pool: &mut Pool<T>, payment: Coin<T>, ctx: &mut TxContext) {
    assert_version(pool);
    assert!(payment.value() == pool.entry_fee, EWrongFee);

    let who = ctx.sender();
    assert!(!pool.participants.contains(who), EAlreadyRegistered);

    pool.participants.add(who, true);
    pool.participant_count = pool.participant_count + 1;
    pool.participant_list.push_back(who);
    pool.scores.add(who, 0u64);
    pool.pot.join(payment.into_balance());
}

// ===== Cross-module accessors for `betting` =====

public(package) fun record_bet<T>(pool: &mut Pool<T>, who: address, match_idx: u64, selection: u8) {
    assert_version(pool);
    pool.bets.add(BetKey { who, match_idx }, selection);
}

public fun current_round<T>(p: &Pool<T>): u64 { p.current_round }

public fun has_bet<T>(p: &Pool<T>, who: address, match_idx: u64): bool {
    p.bets.contains(BetKey { who, match_idx })
}

public fun bet_selection<T>(p: &Pool<T>, who: address, match_idx: u64): u8 {
    *p.bets.borrow(BetKey { who, match_idx })
}

// ===== C3: Result submission =====

/// Submit results for GROUP round `round_idx`. (AC-007, AC-008)
public fun submit_group_results<T>(
    pool: &mut Pool<T>,
    cap: &PoolCap,
    competition: &Competition,
    round_idx: u64,
    winners: vector<u8>,
    seeding: vector<u64>,
    _ctx: &mut TxContext,
) {
    assert_version(pool);
    assert!(cap.pool_id == object::id(pool), EWrongCap);

    // Lazily initialise round_count from the competition.
    if (pool.round_count == 0) {
        pool.round_count = competition.round_count();
    };

    // Distinguish: already-resolved vs out-of-order-locked.
    assert!(round_idx >= pool.current_round, ERoundResolved);
    assert!(round_idx == pool.current_round, ERoundNotOpen);

    // Validate winner set length.
    let round_match_count = count_matches_in_round(competition, round_idx);
    assert!(winners.length() == round_match_count, EBadResults);

    // Validate each winner value <= SELECTION_AWAY (2).
    validate_winners(&winners);

    // Score all participants for each match in this round.
    score_round(pool, competition, round_idx, &winners);

    // Populate the next round's match slots from admin-supplied seeding.
    let next_round = round_idx + 1;
    if (next_round < pool.round_count) {
        populate_next_round_from_seeding(pool, competition, next_round, &seeding);
    };

    // Mark resolved: advance current_round.
    pool.current_round = pool.current_round + 1;
}

/// Submit results for KNOCKOUT round `round_idx`. (AC-007, AC-008)
public fun submit_knockout_results<T>(
    pool: &mut Pool<T>,
    cap: &PoolCap,
    competition: &Competition,
    round_idx: u64,
    winners: vector<u8>,
    _ctx: &mut TxContext,
) {
    assert_version(pool);
    assert!(cap.pool_id == object::id(pool), EWrongCap);

    if (pool.round_count == 0) {
        pool.round_count = competition.round_count();
    };

    assert!(round_idx >= pool.current_round, ERoundResolved);
    assert!(round_idx == pool.current_round, ERoundNotOpen);

    let round_match_count = count_matches_in_round(competition, round_idx);
    assert!(winners.length() == round_match_count, EBadResults);

    validate_winners(&winners);

    // Collect winning teams (for bracket auto-population).
    let match_winners = collect_match_winners(pool, competition, round_idx, &winners);

    // Score all participants.
    score_round(pool, competition, round_idx, &winners);

    // Auto-populate next round slots from bracket refs.
    let next_round = round_idx + 1;
    if (next_round < pool.round_count) {
        populate_next_round_from_bracket(pool, competition, round_idx, &match_winners);
    };

    pool.current_round = pool.current_round + 1;
}

/// The team index populated into slot `which` (0=home, 1=away) of `match_idx`. (AC-007)
public fun populated_slot<T>(p: &Pool<T>, match_idx: u64, which: u64): u64 {
    if (which == 0) {
        *p.populated_home.borrow(match_idx)
    } else {
        *p.populated_away.borrow(match_idx)
    }
}

/// The accrued total point score of `who` across all resolved rounds. (AC-008)
public fun score_of<T>(p: &Pool<T>, who: address): u64 {
    if (p.scores.contains(who)) {
        *p.scores.borrow(who)
    } else {
        0
    }
}

// ===== C3: Conclude + Claim =====

/// Conclude the competition. (AC-009)
public fun conclude<T>(pool: &mut Pool<T>, cap: &PoolCap) {
    assert_version(pool);
    assert!(cap.pool_id == object::id(pool), EWrongCap);
    assert!(pool.state == STATE_ACTIVE, ENotAllResolved);

    // All rounds must be resolved: current_round must equal round_count.
    assert!(pool.current_round == pool.round_count, ENotAllResolved);

    // Collect points in participant_list order.
    let n = pool.participant_list.length();
    let mut points: vector<u64> = vector[];
    let mut i = 0;
    while (i < n) {
        let who = pool.participant_list[i];
        let score = *pool.scores.borrow(who);
        points.push_back(score);
        i = i + 1;
    };

    // Compute per-participant shares via allocate().
    let pot = pool.pot.value();
    let dist = pool.distribution;
    let shares = scoring::allocate(pot, dist, points);

    // Compute ranks: rank[i] = number of participants with strictly more points than i + 1.
    // i.e., 1-based rank by descending points.
    let mut i = 0;
    while (i < n) {
        let who = pool.participant_list[i];
        let my_pts = points[i];
        let mut rank = 1u64;
        let mut j = 0;
        while (j < n) {
            if (j != i && points[j] > my_pts) {
                rank = rank + 1;
            };
            j = j + 1;
        };
        let share = shares[i];
        pool.payouts.add(who, PayoutRecord { rank, share, claimed: false });
        i = i + 1;
    };

    pool.state = STATE_CONCLUDED;
}

/// Claim the sender's prize share once, as Coin<T> withdrawn from the pot. (AC-010)
public fun claim<T>(pool: &mut Pool<T>, ctx: &mut TxContext): Coin<T> {
    assert_version(pool);
    assert!(pool.state == STATE_CONCLUDED, ENotConcluded);

    let who = ctx.sender();
    // ENothingToClaim if not in payouts (unregistered or zero share).
    assert!(pool.payouts.contains(who), ENothingToClaim);

    let record = pool.payouts.borrow_mut(who);
    assert!(!record.claimed, EAlreadyClaimed);
    assert!(record.share > 0, ENothingToClaim);

    let share = record.share;
    record.claimed = true;
    coin::from_balance(pool.pot.split(share), ctx)
}

/// The `who`'s final rank (1-based, descending points) after conclusion. (AC-009)
public fun rank_of<T>(p: &Pool<T>, who: address): u64 {
    p.payouts.borrow(who).rank
}

/// The amount `who` may claim after conclusion (0 for a non-winner). (AC-009)
public fun claimable_share<T>(p: &Pool<T>, who: address): u64 {
    if (p.payouts.contains(who)) {
        p.payouts.borrow(who).share
    } else {
        0
    }
}

/// Whether `who` has already claimed their share. (AC-010)
public fun has_claimed<T>(p: &Pool<T>, who: address): bool {
    if (p.payouts.contains(who)) {
        p.payouts.borrow(who).claimed
    } else {
        false
    }
}

// ===== Internal helpers =====

/// Count the number of matches belonging to `round_idx` in the competition.
fun count_matches_in_round(competition: &Competition, round_idx: u64): u64 {
    let n = competition.match_count();
    let mut count = 0u64;
    let mut i = 0;
    while (i < n) {
        if (competition.match_round(i) == round_idx) {
            count = count + 1;
        };
        i = i + 1;
    };
    count
}

/// Validate that all winner values are <= SELECTION_AWAY (2).
fun validate_winners(winners: &vector<u8>) {
    let mut i = 0;
    while (i < winners.length()) {
        assert!(winners[i] <= 2u8, EBadResults);
        i = i + 1;
    };
}

/// Score all registered participants' bets for each match in `round_idx`.
fun score_round<T>(
    pool: &mut Pool<T>,
    competition: &Competition,
    round_idx: u64,
    winners: &vector<u8>,
) {
    // Build an ordered list of (match_idx, weight, outcome) for this round.
    let n = competition.match_count();
    let mut round_matches: vector<u64> = vector[];
    let mut i = 0;
    while (i < n) {
        if (competition.match_round(i) == round_idx) {
            round_matches.push_back(i);
        };
        i = i + 1;
    };

    let participant_count = pool.participant_list.length();
    let mut p = 0;
    while (p < participant_count) {
        let who = pool.participant_list[p];
        let mut m = 0;
        while (m < round_matches.length()) {
            let match_idx = round_matches[m];
            let outcome = winners[m];
            let weight = competition.match_weight(match_idx);
            let key = BetKey { who, match_idx };
            if (pool.bets.contains(key)) {
                let prediction = *pool.bets.borrow(key);
                let pts = scoring::award(prediction, outcome, weight);
                if (pts > 0) {
                    let current = *pool.scores.borrow(who);
                    *pool.scores.borrow_mut(who) = current + pts;
                };
            };
            m = m + 1;
        };
        p = p + 1;
    };
}

/// Populate the next round's match slots from the admin-supplied seeding list.
/// seeding is a flat ordered list: [match0_home, match0_away, match1_home, match1_away, ...]
/// for the matches in `next_round` in ascending match index order.
fun populate_next_round_from_seeding<T>(
    pool: &mut Pool<T>,
    competition: &Competition,
    next_round: u64,
    seeding: &vector<u64>,
) {
    let n = competition.match_count();
    let mut seed_idx = 0u64;
    let mut i = 0;
    while (i < n && seed_idx < seeding.length()) {
        if (competition.match_round(i) == next_round) {
            if (seed_idx < seeding.length()) {
                pool.populated_home.add(i, seeding[seed_idx]);
                seed_idx = seed_idx + 1;
            };
            if (seed_idx < seeding.length()) {
                pool.populated_away.add(i, seeding[seed_idx]);
                seed_idx = seed_idx + 1;
            };
        };
        i = i + 1;
    };
}

/// Collect the actual winning team index for each match in `round_idx`.
fun collect_match_winners<T>(
    pool: &Pool<T>,
    competition: &Competition,
    round_idx: u64,
    winners: &vector<u8>,
): vector<u64> {
    let n = competition.match_count();
    let mut result: vector<u64> = vector[];
    let mut w = 0u64;
    let mut i = 0;
    while (i < n) {
        if (competition.match_round(i) == round_idx) {
            let selection = winners[w];
            let winning_team = if (selection == 0u8) {
                // HOME wins: get the home team.
                if (pool.populated_home.contains(i)) {
                    *pool.populated_home.borrow(i)
                } else {
                    let (home, _away) = competition.match_slots(i);
                    home
                }
            } else {
                // AWAY wins (selection == 2).
                if (pool.populated_away.contains(i)) {
                    *pool.populated_away.borrow(i)
                } else {
                    let (_home, away) = competition.match_slots(i);
                    away
                }
            };
            result.push_back(winning_team);
            w = w + 1;
        };
        i = i + 1;
    };
    result
}

/// Auto-populate the NEXT round's match slots from bracket references.
/// `match_winners` is a parallel vector to the matches in `from_round`.
fun populate_next_round_from_bracket<T>(
    pool: &mut Pool<T>,
    competition: &Competition,
    from_round: u64,
    match_winners: &vector<u64>,
) {
    // Map: position in from_round's match order -> match_idx.
    let n = competition.match_count();
    let mut round_match_indices: vector<u64> = vector[];
    let mut i = 0;
    while (i < n) {
        if (competition.match_round(i) == from_round) {
            round_match_indices.push_back(i);
        };
        i = i + 1;
    };

    // Walk each bracket reference; apply those whose from_match is in from_round.
    let bracket_n = competition.bracket_count();
    let mut b = 0;
    while (b < bracket_n) {
        let (from_match, to_match, to_slot) = competition.bracket_ref(b);
        // Find the position of from_match in round_match_indices.
        let mut j = 0;
        let mut found = false;
        while (j < round_match_indices.length() && !found) {
            if (round_match_indices[j] == from_match) {
                let winner_team = match_winners[j];
                if (to_slot == 0) {
                    if (!pool.populated_home.contains(to_match)) {
                        pool.populated_home.add(to_match, winner_team);
                    } else {
                        *pool.populated_home.borrow_mut(to_match) = winner_team;
                    };
                } else {
                    if (!pool.populated_away.contains(to_match)) {
                        pool.populated_away.add(to_match, winner_team);
                    } else {
                        *pool.populated_away.borrow_mut(to_match) = winner_team;
                    };
                };
                found = true;
            };
            j = j + 1;
        };
        b = b + 1;
    };
}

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
use world_cup_pool::competition::{Self, Competition};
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

/// SELECTION_HOME / SELECTION_AWAY mirror the betting module's constants. Group
/// rounds accept HOME / DRAW (1) / AWAY; knockout rounds are winner-only and
/// accept only HOME or AWAY (DRAW is rejected — see assert_valid_winners).
const SELECTION_HOME: u8 = 0;
const SELECTION_AWAY: u8 = 2;

// ===== Error constants =====

const EWrongCap: u64 = 1;
const ENotConfiguring: u64 = 2;
const ETierCount: u64 = 3;
const EBadDistribution: u64 = 4;
const EWrongFee: u64 = 5;
const EAlreadyRegistered: u64 = 6;
const EWrongVersion: u64 = 7;
const ERegistrationStarted: u64 = 8;

/// Re-submission of an already-Resolved round (AC-007).
const ERoundResolved: u64 = 9;
/// Submit for a round that is not Open / out-of-order (AC-007).
const ERoundNotOpen: u64 = 10;
/// Malformed result set (AC-007).
const EBadResults: u64 = 11;
/// conclude before every round resolved (AC-009).
const ENotAllResolved: u64 = 12;
/// claim before conclusion (AC-010).
const ENotConcluded: u64 = 13;
/// double claim (AC-010).
const EAlreadyClaimed: u64 = 14;
/// claim with zero share (AC-010).
const ENothingToClaim: u64 = 15;
/// Slot read before it was populated by seeding / bracket auto-population (AC-007).
const ESlotNotPopulated: u64 = 16;
/// activate() called with no (or all-zero) distribution configured (AC-009).
const ENoDistribution: u64 = 17;
/// A submitter was applied to the wrong round kind (group vs knockout) (AC-007).
const EWrongRoundKind: u64 = 18;

// ===== Composite key =====

public struct BetKey has copy, drop, store {
    who: address,
    match_idx: u64,
}

// ===== Per-participant payout record =====

public struct ParticipantRecord has store {
    score: u64,
    rank: u64,
    claimable: u64,
    claimed: bool,
}

// ===== Pool struct =====

public struct Pool<phantom T> has key {
    id: UID,
    version: u64,
    competition_id: ID,
    /// Total number of rounds in the competition (stored from create_pool).
    total_rounds: u64,
    state: u8,
    current_round: u64,
    entry_fee: u64,
    distribution: vector<u64>,
    participants: Table<address, bool>,
    /// Ordered list of registered addresses for iteration.
    registered: vector<address>,
    participant_count: u64,
    bets: Table<BetKey, u8>,
    /// Accumulated scores: address -> total points (AC-008).
    scores: Table<address, u64>,
    /// Populated team slots: match_idx -> [home_team, away_team] (AC-007).
    slots: Table<u64, vector<u64>>,
    /// Per-participant payout records (populated at conclude, AC-009/010).
    payouts: Table<address, ParticipantRecord>,
    pot: Balance<T>,
}

public struct PoolCap has key, store {
    id: UID,
    pool_id: ID,
}

// ===== Creation =====

public fun create_pool<T>(competition: &Competition, ctx: &mut TxContext): PoolCap {
    let pool_uid = object::new(ctx);
    let pool_id = pool_uid.to_inner();

    let pool = Pool<T> {
        id: pool_uid,
        version: world_cup_pool::version(),
        competition_id: object::id(competition),
        total_rounds: competition.round_count(),
        state: STATE_CONFIGURING,
        current_round: 0,
        entry_fee: 0,
        distribution: vector[],
        participants: table::new<address, bool>(ctx),
        registered: vector[],
        participant_count: 0,
        bets: table::new<BetKey, u8>(ctx),
        scores: table::new<address, u64>(ctx),
        slots: table::new<u64, vector<u64>>(ctx),
        payouts: table::new<address, ParticipantRecord>(ctx),
        pot: balance::zero<T>(),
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

/// Round status: Locked / Open / Resolved.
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

// ===== Internal helpers =====

fun assert_version<T>(pool: &Pool<T>) {
    assert!(pool.version == world_cup_pool::version(), EWrongVersion);
}

fun assert_configuring<T>(pool: &Pool<T>, cap: &PoolCap) {
    assert!(cap.pool_id == object::id(pool), EWrongCap);
    assert!(pool.state == STATE_CONFIGURING, ENotConfiguring);
}

// ===== Config & lifecycle =====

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

public fun activate<T>(pool: &mut Pool<T>, cap: &PoolCap, _clock: &Clock) {
    assert_version(pool);
    assert_configuring(pool, cap);
    // A pool cannot leave Configuring without a usable prize distribution, else
    // the empty (or all-zero) default would lock all entry fees in the pot
    // forever: scoring::allocate returns all-zero shares and every claim aborts
    // ENothingToClaim with no refund/sweep path (security-1 / AC-009).
    assert!(!pool.distribution.is_empty(), ENoDistribution);
    let dist_sum = pool.distribution.fold!(0, |acc, s| acc + s);
    assert!(dist_sum > 0, ENoDistribution);
    pool.state = STATE_ACTIVE;
    pool.current_round = 0;
}

// ===== Registration =====

public fun register<T>(pool: &mut Pool<T>, payment: Coin<T>, ctx: &mut TxContext) {
    assert_version(pool);
    assert!(payment.value() == pool.entry_fee, EWrongFee);

    let who = ctx.sender();
    assert!(!pool.participants.contains(who), EAlreadyRegistered);

    pool.participants.add(who, true);
    pool.registered.push_back(who);
    pool.participant_count = pool.participant_count + 1;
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

// ===== Result submission helpers =====

/// Collect match indices belonging to `round_idx`.
fun matches_for_round(competition: &Competition, round_idx: u64): vector<u64> {
    let n = competition.match_count();
    let mut result = vector[];
    let mut i = 0u64;
    while (i < n) {
        if (competition.match_round(i) == round_idx) {
            result.push_back(i);
        };
        i = i + 1;
    };
    result
}

/// Validate winners vector: length must equal expected_count and each value must
/// be a legal realised outcome. Group rounds accept HOME / DRAW / AWAY; knockout
/// rounds are winner-only and reject DRAW (a DRAW would otherwise be silently
/// advanced as the AWAY team — correctness-1 / security-2, AC-007).
fun assert_valid_winners(winners: &vector<u8>, expected_count: u64, knockout: bool) {
    assert!(winners.length() == expected_count, EBadResults);
    winners.do_ref!(|w| {
        if (knockout) {
            assert!(*w == SELECTION_HOME || *w == SELECTION_AWAY, EBadResults);
        } else {
            assert!(*w <= SELECTION_AWAY, EBadResults);
        };
    });
}

/// Score all registered participants for the given match set.
fun score_round<T>(
    pool: &mut Pool<T>,
    competition: &Competition,
    match_indices: &vector<u64>,
    winners: &vector<u8>,
) {
    let n_matches = match_indices.length();
    let n_part = pool.registered.length();
    let mut p = 0u64;
    while (p < n_part) {
        let who = pool.registered[p];
        let mut m = 0u64;
        while (m < n_matches) {
            let match_idx = match_indices[m];
            let weight = competition.match_weight(match_idx);
            let outcome = winners[m];
            if (pool.bets.contains(BetKey { who, match_idx })) {
                let prediction = *pool.bets.borrow(BetKey { who, match_idx });
                let pts = scoring::award(prediction, outcome, weight);
                if (pts > 0) {
                    let s = pool.scores.borrow_mut(who);
                    *s = *s + pts;
                };
            };
            m = m + 1;
        };
        p = p + 1;
    };
}

/// Write team into pool slot storage for a match.
fun set_slot<T>(pool: &mut Pool<T>, match_idx: u64, which: u64, team: u64) {
    if (!pool.slots.contains(match_idx)) {
        pool.slots.add(match_idx, vector[competition::no_team(), competition::no_team()]);
    };
    let v = pool.slots.borrow_mut(match_idx);
    *v.borrow_mut(which) = team;
}

/// Read team from pool slot storage. Returns no_team() if absent.
fun get_slot_inner<T>(pool: &Pool<T>, match_idx: u64, which: u64): u64 {
    if (!pool.slots.contains(match_idx)) {
        return competition::no_team()
    };
    pool.slots.borrow(match_idx)[which]
}

/// The actual team at a slot: first try pool.slots (populated by seeding/bracket),
/// then fall back to competition's original slot.
fun resolve_team<T>(pool: &Pool<T>, competition: &Competition, match_idx: u64, which: u64): u64 {
    let pool_team = get_slot_inner<T>(pool, match_idx, which);
    if (pool_team != competition::no_team()) {
        pool_team
    } else {
        let (home, away) = competition.match_slots(match_idx);
        if (which == 0) { home } else { away }
    }
}

/// Auto-populate next-round slots from winners via bracket references.
fun auto_populate_from_bracket<T>(
    pool: &mut Pool<T>,
    competition: &Competition,
    match_indices: &vector<u64>,
    winners: &vector<u8>,
) {
    let n_bracket = competition.bracket_count();
    let mut b = 0u64;
    while (b < n_bracket) {
        let (from_match, to_match, to_slot) = competition.bracket_ref(b);
        // Is from_match in our resolved set?
        let mut mi = 0u64;
        let mut winner_team = competition::no_team();
        while (mi < match_indices.length()) {
            if (match_indices[mi] == from_match) {
                let winner_sel = winners[mi];
                let home_team = resolve_team<T>(pool, competition, from_match, 0);
                let away_team = resolve_team<T>(pool, competition, from_match, 1);
                winner_team = if (winner_sel == SELECTION_HOME) { home_team } else { away_team };
                break
            };
            mi = mi + 1;
        };
        if (winner_team != competition::no_team()) {
            set_slot<T>(pool, to_match, to_slot, winner_team);
        };
        b = b + 1;
    };
}

// ===== Result submission (AC-007) =====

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
    // Cap check.
    assert!(cap.pool_id == object::id(pool), EWrongCap);
    // Round-kind guard: the group submitter only runs on a group round; running
    // it on a knockout round would skip bracket auto-population and corrupt the
    // bracket permanently (write-once) — security-3 / AC-007.
    assert!(!competition.round_is_knockout(round_idx), EWrongRoundKind);
    // Round-status checks.
    let status = pool.round_status(round_idx);
    assert!(status != ROUND_RESOLVED, ERoundResolved);
    assert!(status == ROUND_OPEN, ERoundNotOpen);

    let match_indices = matches_for_round(competition, round_idx);
    assert_valid_winners(&winners, match_indices.length(), false);

    // Score participants for this round.
    score_round(pool, competition, &match_indices, &winners);

    // Populate the next (first knockout) round's match slots from seeding.
    // seeding is an ordered list: slot 0 of match 0 of next round, slot 1, slot 0
    // of match 1, etc. — exactly two entries per next-round match.
    let next_round = round_idx + 1;
    let next_matches = matches_for_round(competition, next_round);
    // Validate the seeding before writing any slot: an exactly-sized, in-bounds
    // seeding is required, else a fat-finger silently corrupts the bracket
    // (write-once, unrecoverable) — security-2 / correctness-3 / AC-007.
    assert!(seeding.length() == 2 * next_matches.length(), EBadResults);
    let team_count = competition.team_count();
    seeding.do_ref!(|seed| {
        assert!(*seed < team_count || *seed == competition::no_team(), EBadResults);
    });
    let mut si = 0u64;
    let mut ni = 0u64;
    while (ni < next_matches.length()) {
        let next_match_idx = next_matches[ni];
        set_slot<T>(pool, next_match_idx, 0, seeding[si]);
        set_slot<T>(pool, next_match_idx, 1, seeding[si + 1]);
        si = si + 2;
        ni = ni + 1;
    };

    // Advance the round.
    pool.current_round = next_round;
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
    // Round-kind guard: the knockout submitter only runs on a knockout round;
    // running it on a group round would skip the admin seeding that feeds the
    // first knockout round, leaving its slots unpopulated — security-3 / AC-007.
    assert!(competition.round_is_knockout(round_idx), EWrongRoundKind);
    let status = pool.round_status(round_idx);
    assert!(status != ROUND_RESOLVED, ERoundResolved);
    assert!(status == ROUND_OPEN, ERoundNotOpen);

    let match_indices = matches_for_round(competition, round_idx);
    assert_valid_winners(&winners, match_indices.length(), true);

    // Score participants.
    score_round(pool, competition, &match_indices, &winners);

    // Auto-populate next round's slots from bracket references.
    auto_populate_from_bracket(pool, competition, &match_indices, &winners);

    // Advance the round.
    pool.current_round = round_idx + 1;
}

/// The team index populated into slot `which` of `match_idx`. Aborts if not populated.
public fun populated_slot<T>(p: &Pool<T>, match_idx: u64, which: u64): u64 {
    let team = get_slot_inner<T>(p, match_idx, which);
    assert!(team != competition::no_team(), ESlotNotPopulated);
    team
}

/// The accrued total point score of `who`. (AC-008)
public fun score_of<T>(p: &Pool<T>, who: address): u64 {
    if (!p.scores.contains(who)) { return 0 };
    *p.scores.borrow(who)
}

// ===== Conclude + Payout (AC-009, AC-010) =====

/// Conclude the competition: rank participants, compute shares, transition to CONCLUDED.
public fun conclude<T>(pool: &mut Pool<T>, cap: &PoolCap) {
    assert_version(pool);
    assert!(cap.pool_id == object::id(pool), EWrongCap);
    // All rounds must be resolved: current_round must have advanced past the last round.
    assert!(pool.current_round >= pool.total_rounds, ENotAllResolved);
    // Must be Active (not already Concluded).
    assert!(pool.state == STATE_ACTIVE, ENotConcluded);

    let n = pool.registered.length();
    let pot = pool.pot.value();

    // Build points vector parallel to registered.
    let points = vector::tabulate!(n, |i| {
        let who = pool.registered[i];
        *pool.scores.borrow(who)
    });

    // Compute per-participant claimable shares.
    let shares = scoring::allocate(pot, pool.distribution, points);

    // Compute ranks: sort indices by descending points; rank = position + 1.
    // Use insertion sort on indices.
    let mut sorted_idx = vector::tabulate!(n, |i| i);
    let mut i = 1u64;
    while (i < n) {
        let key = sorted_idx[i];
        let key_pts = points[key];
        let mut j = i;
        while (j > 0 && points[sorted_idx[j - 1]] < key_pts) {
            let prev = sorted_idx[j - 1];
            *sorted_idx.borrow_mut(j) = prev;
            j = j - 1;
        };
        *sorted_idx.borrow_mut(j) = key;
        i = i + 1;
    };

    // Assign ranks: participants at the same points level share the same rank
    // (dense rank: rank = 1-based position in sorted order, ties get same rank).
    // Actually, looking at T-035: ALICE (14 pts) rank 1, BOB (0 pts) rank 2.
    // T-043: ALICE (14 pts) rank 1, BOB (1 pt) rank 2, CAROL (0 pts) rank 3.
    // This is standard dense-rank (or even simple sequential rank since tests
    // don't test tie-ranking in rank_of). Let's assign sequential rank by sorted position.
    // For ties: same rank (assign rank of first tied position).
    // Build rank vector parallel to registered.
    let mut ranks = vector::tabulate!(n, |_| 0u64);

    // Walk sorted order; assign rank 1 to the first, then check ties.
    let mut current_rank = 1u64;
    let mut prev_pts = if (n > 0) { points[sorted_idx[0]] + 1 } else { 0 }; // sentinel > any pts
    let mut si = 0u64;
    while (si < n) {
        let orig_idx = sorted_idx[si];
        let pts = points[orig_idx];
        if (pts != prev_pts) {
            // New distinct score value: rank = si + 1 (1-based).
            current_rank = si + 1;
            prev_pts = pts;
        };
        *ranks.borrow_mut(orig_idx) = current_rank;
        si = si + 1;
    };

    // Populate payouts table.
    let mut pi = 0u64;
    while (pi < n) {
        let who = pool.registered[pi];
        pool.payouts.add(who, ParticipantRecord {
            score: points[pi],
            rank: ranks[pi],
            claimable: shares[pi],
            claimed: false,
        });
        pi = pi + 1;
    };

    pool.state = STATE_CONCLUDED;
}

/// Claim the sender's prize share once. (AC-010)
public fun claim<T>(pool: &mut Pool<T>, ctx: &mut TxContext): Coin<T> {
    assert_version(pool);
    assert!(pool.state == STATE_CONCLUDED, ENotConcluded);

    let who = ctx.sender();
    // An unregistered / never-recorded caller has no payout record; give them the
    // typed ENothingToClaim rather than a raw table borrow abort (security-4 /
    // correctness-2 / AC-010).
    assert!(pool.payouts.contains(who), ENothingToClaim);
    let record = pool.payouts.borrow_mut(who);
    assert!(!record.claimed, EAlreadyClaimed);
    assert!(record.claimable > 0, ENothingToClaim);

    let amount = record.claimable;
    record.claimed = true;

    coin::from_balance(pool.pot.split(amount), ctx)
}

/// The sender/`who`'s final rank (1-based) after conclusion. (AC-009)
public fun rank_of<T>(p: &Pool<T>, who: address): u64 {
    p.payouts.borrow(who).rank
}

/// The amount `who` may claim after conclusion. (AC-009)
public fun claimable_share<T>(p: &Pool<T>, who: address): u64 {
    if (!p.payouts.contains(who)) { return 0 };
    p.payouts.borrow(who).claimable
}

/// Whether `who` has already claimed. (AC-010)
public fun has_claimed<T>(p: &Pool<T>, who: address): bool {
    if (!p.payouts.contains(who)) { return false };
    p.payouts.borrow(who).claimed
}

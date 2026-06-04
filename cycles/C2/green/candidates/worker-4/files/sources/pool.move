/// The `Pool` over a `Competition` for a chosen `Coin<T>` (AC-002).
///
/// Anyone can create a pool over an existing (frozen) `Competition`; the
/// creator receives a `PoolCap` that is the sole admin authority for that
/// pool, bound to it by stored ID. A fresh pool starts in the `Configuring`
/// state and holds an empty `Balance<T>` pot.
module world_cup_pool::pool;

use sui::balance::{Self, Balance};
use sui::clock::Clock;
use sui::coin::Coin;
use sui::table::{Self, Table};
use world_cup_pool::competition::Competition;
use world_cup_pool::world_cup_pool;

// ===== Pool lifecycle states =====

/// The pool is being configured (entry fee / prize tiers not yet locked) and
/// round 1 has not been activated. This is the only state in which config is
/// mutable (enforced in cycle C2).
const STATE_CONFIGURING: u8 = 0;
/// Round(s) active — betting in progress.
const STATE_ACTIVE: u8 = 1;
/// Competition concluded — payout claimable.
const STATE_CONCLUDED: u8 = 2;

// ===== Round state machine (per-round status) =====

/// The round's prerequisite is not yet resolved / its team slots are not yet
/// populated. Bets are rejected (AC-006).
const ROUND_LOCKED: u8 = 0;
/// The round is open for betting (subject to the clock window gate, AC-006).
const ROUND_OPEN: u8 = 1;
/// The round's results have been submitted (write-once, cycle C3).
const ROUND_RESOLVED: u8 = 2;

// ===== Config bounds =====

/// Upper bound on the number of prize tiers in a distribution (AC-003).
const MAX_TIERS: u64 = 8;
/// Basis points denominator; tier shares must sum to exactly this (AC-003).
const TOTAL_BPS: u64 = 10_000;

// ===== Error constants =====

/// The presented `PoolCap` does not administer this `Pool` (AC-003).
const EWrongCap: u64 = 1;
/// A config-mutating call was made after the pool left `Configuring` (AC-003).
const ENotConfiguring: u64 = 2;
/// The number of tiers is outside 1..=MAX_TIERS (AC-003).
const ETierCount: u64 = 3;
/// The tier shares do not sum to exactly 10_000 bps (AC-003).
const EBadDistribution: u64 = 4;
/// The registration payment is not exactly the entry fee (AC-004).
const EWrongFee: u64 = 5;
/// The sender is already registered (AC-004).
const EAlreadyRegistered: u64 = 6;
/// A mutating call was made against a pool whose stamped `version` does not
/// match the current package version (AC-011 upgrade guard).
const EWrongVersion: u64 = 7;
/// A config-mutating call was made after registration started; config is frozen
/// once anyone has registered so the pot invariant holds (AC-004).
const ERegistrationStarted: u64 = 8;

/// Composite key for the per-(participant, match) bet table.
public struct BetKey has copy, drop, store {
    who: address,
    match_idx: u64,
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
    /// The entry fee each participant pays to register (AC-003 / AC-004).
    entry_fee: u64,
    /// The N-tier prize distribution in basis points; sums to 10_000 (AC-003).
    distribution: vector<u64>,
    /// Registered participants (membership set).
    participants: Table<address, bool>,
    /// Number of registered participants (AC-004).
    participant_count: u64,
    /// Placed bets keyed by (participant, match) -> selection (AC-005).
    bets: Table<BetKey, u8>,
    /// The escrowed pot. Starts empty.
    pot: Balance<T>,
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
        entry_fee: 0,
        distribution: vector[],
        participants: table::new<address, bool>(ctx),
        participant_count: 0,
        bets: table::new<BetKey, u8>(ctx),
        pot: balance::zero<T>(),
    };
    transfer::share_object(pool);

    PoolCap {
        id: object::new(ctx),
        pool_id,
    }
}

// ===== State predicate accessors =====

/// State sentinel for `Configuring`.
public fun state_configuring(): u8 {
    STATE_CONFIGURING
}

/// State sentinel for `Active`.
public fun state_active(): u8 {
    STATE_ACTIVE
}

/// State sentinel for `Concluded`.
public fun state_concluded(): u8 {
    STATE_CONCLUDED
}

// ===== Read accessors =====

/// Schema version of this pool.
public fun version<T>(p: &Pool<T>): u64 {
    p.version
}

/// The lifecycle state of the pool.
public fun state<T>(p: &Pool<T>): u8 {
    p.state
}

/// True iff the pool is in the `Configuring` state.
public fun is_configuring<T>(p: &Pool<T>): bool {
    p.state == STATE_CONFIGURING
}

/// The competition ID this pool plays over.
public fun competition_id<T>(p: &Pool<T>): ID {
    p.competition_id
}

/// The current pot balance value.
public fun pot_value<T>(p: &Pool<T>): u64 {
    p.pot.value()
}

/// The pool ID a `PoolCap` is bound to.
public fun cap_pool_id(cap: &PoolCap): ID {
    cap.pool_id
}

// ===== Round-status & config constant accessors =====

/// Round-status sentinel for `Locked`.
public fun round_locked(): u8 {
    ROUND_LOCKED
}

/// Round-status sentinel for `Open`.
public fun round_open(): u8 {
    ROUND_OPEN
}

/// Round-status sentinel for `Resolved`.
public fun round_resolved(): u8 {
    ROUND_RESOLVED
}

/// Maximum number of prize tiers (AC-003).
public fun max_tiers(): u64 {
    MAX_TIERS
}

/// Basis-points denominator tier shares must sum to (AC-003).
public fun total_bps(): u64 {
    TOTAL_BPS
}

// ===== Config & registration read accessors =====

/// The configured entry fee.
public fun entry_fee<T>(p: &Pool<T>): u64 {
    p.entry_fee
}

/// The configured prize distribution (per-tier basis points).
public fun distribution<T>(p: &Pool<T>): vector<u64> {
    p.distribution
}

/// The number of registered participants (AC-004).
public fun participant_count<T>(p: &Pool<T>): u64 {
    p.participant_count
}

/// Whether `who` is registered in this pool (AC-004).
public fun is_registered<T>(p: &Pool<T>, who: address): bool {
    p.participants.contains(who)
}

/// The status (`Locked` / `Open` / `Resolved`) of round `round_idx` (AC-006).
///
/// While `Configuring` every round is `Locked`. Once activated, the round
/// currently in play is `Open`, earlier rounds are `Resolved`, and later
/// rounds are `Locked` (their team slots are not yet populated).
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

/// Assert the pool's stamped schema version matches the current package
/// version. Guards every shared-object mutator so a post-upgrade caller can
/// never drive an old-schema pool through new logic (AC-011).
fun assert_version<T>(pool: &Pool<T>) {
    assert!(pool.version == world_cup_pool::version(), EWrongVersion);
}

/// Assert `cap` administers `pool` and the pool is still `Configuring`.
fun assert_configuring<T>(pool: &Pool<T>, cap: &PoolCap) {
    assert!(cap.pool_id == object::id(pool), EWrongCap);
    assert!(pool.state == STATE_CONFIGURING, ENotConfiguring);
}

/// Set the entry fee. Allowed only while `Configuring`, only by the matching
/// `PoolCap` (AC-003).
public fun set_entry_fee<T>(pool: &mut Pool<T>, cap: &PoolCap, fee: u64) {
    assert_version(pool);
    assert_configuring(pool, cap);
    // Freeze config once anyone has registered so the pot invariant
    // `pot == entry_fee * participant_count` always holds (AC-004).
    assert!(pool.participant_count == 0, ERegistrationStarted);
    pool.entry_fee = fee;
}

/// Set the N-tier prize distribution as per-tier basis points. Allowed only
/// while `Configuring`, only by the matching `PoolCap`; requires
/// `1 <= N <= MAX_TIERS` and `sum(shares) == 10_000` (AC-003).
public fun set_distribution<T>(pool: &mut Pool<T>, cap: &PoolCap, shares: vector<u64>) {
    assert_version(pool);
    assert_configuring(pool, cap);
    // Freeze config once anyone has registered (AC-004; see set_entry_fee).
    assert!(pool.participant_count == 0, ERegistrationStarted);

    let n = shares.length();
    assert!(n >= 1 && n <= MAX_TIERS, ETierCount);

    let sum = shares.fold!(0, |acc, s| acc + s);
    assert!(sum == TOTAL_BPS, EBadDistribution);

    pool.distribution = shares;
}

/// Activate the pool: leave `Configuring` (locking config), and open round 1's
/// betting window. Only by the matching `PoolCap`, only while `Configuring`
/// (AC-003, AC-006).
public fun activate<T>(pool: &mut Pool<T>, cap: &PoolCap, _clock: &Clock) {
    assert_version(pool);
    assert_configuring(pool, cap);
    pool.state = STATE_ACTIVE;
    pool.current_round = 0;
}

// ===== Registration =====

/// Register the sender by paying exactly the entry fee in `Coin<T>`; the fee is
/// escrowed into the pot. Rejects a non-exact payment and a double registration
/// (AC-004).
public fun register<T>(pool: &mut Pool<T>, payment: Coin<T>, ctx: &mut TxContext) {
    assert_version(pool);
    assert!(payment.value() == pool.entry_fee, EWrongFee);

    let who = ctx.sender();
    assert!(!pool.participants.contains(who), EAlreadyRegistered);

    pool.participants.add(who, true);
    pool.participant_count = pool.participant_count + 1;
    pool.pot.join(payment.into_balance());
}

// ===== Cross-module accessors for `betting` =====

/// Record a bet for `who` on `match_idx`. Used by the `betting` module after it
/// has validated registration, the window, and the selection. Provided here so
/// bet state lives in the `Pool` (the shared collection of record).
public(package) fun record_bet<T>(pool: &mut Pool<T>, who: address, match_idx: u64, selection: u8) {
    assert_version(pool);
    pool.bets.add(BetKey { who, match_idx }, selection);
}

/// The round currently open for betting (meaningful only once activated).
public fun current_round<T>(p: &Pool<T>): u64 {
    p.current_round
}

/// Whether `who` already has a bet on `match_idx`.
public fun has_bet<T>(p: &Pool<T>, who: address, match_idx: u64): bool {
    p.bets.contains(BetKey { who, match_idx })
}

/// The selection `who` bet on `match_idx`. Aborts if absent.
public fun bet_selection<T>(p: &Pool<T>, who: address, match_idx: u64): u8 {
    *p.bets.borrow(BetKey { who, match_idx })
}

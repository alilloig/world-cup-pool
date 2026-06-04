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
use sui::vec_map::{Self, VecMap};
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

/// A pool over a competition, denominated in `Coin<T>`. Shared object.
public struct Pool<phantom T> has key {
    id: UID,
    /// Schema version stamped at creation (AC-011).
    version: u64,
    /// ID of the `Competition` this pool plays over.
    competition_id: ID,
    /// Lifecycle state; starts at `STATE_CONFIGURING`.
    state: u8,
    /// The escrowed pot. Starts empty.
    pot: Balance<T>,
    /// Entry fee in `Coin<T>` units, settable only while `Configuring` (AC-003).
    entry_fee: u64,
    /// Per-tier prize distribution in basis points; sums to 10_000 (AC-003).
    distribution: vector<u64>,
    /// Registered participant set; key presence == registered (AC-004).
    participants: Table<address, bool>,
    /// Count of registered participants; equals `participants` size (AC-004).
    participant_count: u64,
    /// Per-round status, indexed by round. Indices beyond the vector length are
    /// implicitly `ROUND_LOCKED` (rounds open lazily as they are activated /
    /// resolved). Empty while `Configuring` (AC-006).
    round_statuses: vector<u8>,
    /// Placed bets: bettor address -> (match_idx -> selection) (AC-005).
    bets: Table<address, VecMap<u64, u8>>,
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
        pot: balance::zero<T>(),
        entry_fee: 0,
        distribution: vector[],
        participants: table::new(ctx),
        participant_count: 0,
        round_statuses: vector[],
        bets: table::new(ctx),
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

/// The configured entry fee. Zero until set while `Configuring` (AC-003).
public fun entry_fee<T>(p: &Pool<T>): u64 {
    p.entry_fee
}

/// The configured prize distribution (per-tier basis points). Empty until set
/// while `Configuring` (AC-003).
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

/// The status (`Locked` / `Open` / `Resolved`) of round `round_idx`. Rounds with
/// no recorded status (not yet opened) are `Locked` (AC-006).
public fun round_status<T>(p: &Pool<T>, round_idx: u64): u8 {
    if (round_idx < p.round_statuses.length()) {
        p.round_statuses[round_idx]
    } else {
        ROUND_LOCKED
    }
}

// ===== Config & lifecycle (PoolCap-gated) =====

/// Assert that `cap` administers `pool` (bound by stored ID) (AC-002).
fun assert_cap<T>(pool: &Pool<T>, cap: &PoolCap) {
    assert!(cap.pool_id == object::id(pool), EWrongCap);
}

/// Set the entry fee. Allowed only while `Configuring`, only by the matching
/// `PoolCap` (AC-003).
public fun set_entry_fee<T>(pool: &mut Pool<T>, cap: &PoolCap, fee: u64) {
    assert_cap(pool, cap);
    assert!(pool.state == STATE_CONFIGURING, ENotConfiguring);
    pool.entry_fee = fee;
}

/// Set the N-tier prize distribution as per-tier basis points. Allowed only
/// while `Configuring`, only by the matching `PoolCap`; requires
/// `1 <= N <= MAX_TIERS` and `sum(shares) == 10_000` (AC-003).
public fun set_distribution<T>(pool: &mut Pool<T>, cap: &PoolCap, shares: vector<u64>) {
    assert_cap(pool, cap);
    assert!(pool.state == STATE_CONFIGURING, ENotConfiguring);
    let n = shares.length();
    assert!(n >= 1 && n <= MAX_TIERS, ETierCount);
    let sum = shares.fold!(0, |acc, s| acc + s);
    assert!(sum == TOTAL_BPS, EBadDistribution);
    pool.distribution = shares;
}

/// Activate the pool: leave `Configuring` (locking config), and open round 0's
/// betting window. Round 1+ remain `Locked` until their prerequisites resolve.
/// Only by the matching `PoolCap`, only while `Configuring` (AC-003, AC-006).
public fun activate<T>(pool: &mut Pool<T>, cap: &PoolCap, _clock: &Clock) {
    assert_cap(pool, cap);
    assert!(pool.state == STATE_CONFIGURING, ENotConfiguring);
    pool.state = STATE_ACTIVE;
    // Round 0 opens; subsequent rounds stay implicitly Locked (AC-006).
    pool.round_statuses.push_back(ROUND_OPEN);
}

// ===== Registration =====

/// Register the sender by paying exactly the entry fee in `Coin<T>`; the fee is
/// escrowed into the pot. Rejects a non-exact payment and a double registration
/// (AC-004).
public fun register<T>(pool: &mut Pool<T>, payment: Coin<T>, ctx: &mut TxContext) {
    assert!(payment.value() == pool.entry_fee, EWrongFee);
    let who = ctx.sender();
    assert!(!pool.participants.contains(who), EAlreadyRegistered);
    pool.participants.add(who, true);
    pool.participant_count = pool.participant_count + 1;
    pool.pot.join(payment.into_balance());
}

// ===== Cross-module accessors for `betting` =====

/// The status of a round, exposed package-internally so `betting` can gate on it
/// (AC-006).
public(package) fun round_status_internal<T>(pool: &Pool<T>, round_idx: u64): u8 {
    round_status(pool, round_idx)
}

/// Record a bet for `who` on `match_idx`. Used by the `betting` module after it
/// has validated registration, the window, and the selection. Provided here so
/// bet state lives in the `Pool` (the shared collection of record) (AC-005).
public(package) fun record_bet<T>(pool: &mut Pool<T>, who: address, match_idx: u64, selection: u8) {
    if (!pool.bets.contains(who)) {
        pool.bets.add(who, vec_map::empty());
    };
    let entries = pool.bets.borrow_mut(who);
    entries.insert(match_idx, selection);
}

/// Whether `who` already has a bet on `match_idx` (AC-005).
public fun has_bet<T>(p: &Pool<T>, who: address, match_idx: u64): bool {
    p.bets.contains(who) && p.bets.borrow(who).contains(&match_idx)
}

/// The selection `who` bet on `match_idx`. Aborts if absent (AC-005).
public fun bet_selection<T>(p: &Pool<T>, who: address, match_idx: u64): u8 {
    *p.bets.borrow(who).get(&match_idx)
}

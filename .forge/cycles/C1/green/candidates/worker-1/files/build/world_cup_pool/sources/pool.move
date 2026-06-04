/// The `Pool` over a `Competition` for a chosen `Coin<T>` (AC-002).
///
/// Anyone can create a pool over an existing (frozen) `Competition`; the
/// creator receives a `PoolCap` that is the sole admin authority for that
/// pool, bound to it by stored ID. A fresh pool starts in the `Configuring`
/// state and holds an empty `Balance<T>` pot.
module world_cup_pool::pool;

use sui::balance::{Self, Balance};
use world_cup_pool::competition::Competition;
use world_cup_pool::world_cup_pool;

/// Stub body marker — see root module's matching constant.
const ENotImplemented: u64 = 0;

// ===== Pool lifecycle states =====

/// The pool is being configured (entry fee / prize tiers not yet locked) and
/// round 1 has not been activated. This is the only state in which config is
/// mutable (enforced in cycle C2).
const STATE_CONFIGURING: u8 = 0;
/// Round(s) active — betting in progress.
const STATE_ACTIVE: u8 = 1;
/// Competition concluded — payout claimable.
const STATE_CONCLUDED: u8 = 2;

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
    let pool_id = object::uid_to_inner(&pool_uid);
    let pool = Pool<T> {
        id: pool_uid,
        version: world_cup_pool::version(),
        competition_id: object::id(competition),
        state: STATE_CONFIGURING,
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

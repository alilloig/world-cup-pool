/// Root module for the World Cup Office Pool package.
///
/// Owns the package version constant, the One-Time-Witness used to evidence
/// package authorship, the `BookieCap` (authority to author competition
/// templates), and the package-wide error constants shared by the other
/// modules.
module world_cup_pool::world_cup_pool;

/// Current on-chain schema version. `Competition` and `Pool` stamp this into
/// their `version` field at creation so a future upgrade can migrate safely.
const VERSION: u64 = 1;

// ===== Shared error constants =====
// (Cycle C1 only uses a subset; later cycles reuse the namespace.)

/// A stub function body has not been implemented yet. Used during the red
/// phase so the package compiles but every behavior fails until an
/// implementer fills the body in.
#[allow(unused_const)]
const ENotImplemented: u64 = 0;

/// The capability presented does not match the target object by stored ID.
#[allow(unused_const)]
const EWrongCap: u64 = 1;

/// One-Time-Witness for the package. Drop-only, no fields, no generics,
/// named after the module in uppercase.
public struct WORLD_CUP_POOL has drop {}

/// Capability proving the right to author `Competition` templates.
public struct BookieCap has key, store {
    id: UID,
}

/// Module initializer: runs exactly once at publish, mints the singleton
/// `BookieCap` to the publisher.
fun init(_otw: WORLD_CUP_POOL, ctx: &mut TxContext) {
    transfer::transfer(BookieCap { id: object::new(ctx) }, ctx.sender());
}

/// The package schema version. Other modules stamp this into their objects.
public fun version(): u64 {
    VERSION
}

// ===== Test-only helpers =====

#[test_only]
/// Drive the module initializer from a test (the publisher is the tx sender).
public fun init_for_testing(ctx: &mut TxContext) {
    init(WORLD_CUP_POOL {}, ctx)
}

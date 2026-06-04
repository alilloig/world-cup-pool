/// The immutable `Competition` template: teams, ordered phases/rounds,
/// matches (round, team slots, kickoff timestamp, point weight), and the
/// knockout bracket references ("winner of match N feeds slot S of match M").
///
/// A `Competition` is created by a `BookieCap` holder and frozen via
/// `transfer::freeze_object`, making it a reusable, write-never template that
/// pools reference by ID (AC-001).
module world_cup_pool::competition;

use world_cup_pool::world_cup_pool::{Self, BookieCap};

/// Stub body marker — see root module's matching constant.
const ENotImplemented: u64 = 0;

/// A team that can be referenced by matches (by index into the teams vector).
public struct Team has store, copy, drop {
    /// Human-readable team name (e.g. "Argentina").
    name: vector<u8>,
}

/// An ordered phase/round of the competition (e.g. group stage, R32, Final).
public struct Round has store, copy, drop {
    /// Human-readable round name.
    name: vector<u8>,
    /// True if this round is a knockout round (winner-only), false for group.
    knockout: bool,
}

/// A single match within a round.
///
/// Team slots are indices into the competition `teams` vector. A slot value of
/// `NO_TEAM` means the slot is not yet populated (a knockout slot that will be
/// filled later from bracket references / seeding).
public struct Match has store, copy, drop {
    /// Index into the `rounds` vector this match belongs to.
    round: u64,
    /// Index of the home/first team slot, or `NO_TEAM` if unpopulated.
    home_slot: u64,
    /// Index of the away/second team slot, or `NO_TEAM` if unpopulated.
    away_slot: u64,
    /// Kickoff timestamp in epoch milliseconds.
    kickoff_ms: u64,
    /// Point weight awarded for a correct prediction of this match.
    weight: u64,
}

/// A knockout bracket reference: the winner of `from_match` feeds the
/// `to_slot` (0 = home, 1 = away) of `to_match`.
public struct BracketRef has store, copy, drop {
    /// Index into `matches` of the source match whose winner advances.
    from_match: u64,
    /// Index into `matches` of the destination match to populate.
    to_match: u64,
    /// Which slot of the destination match: 0 = home, 1 = away.
    to_slot: u64,
}

/// The immutable competition template.
public struct Competition has key {
    id: UID,
    /// Schema version stamped at creation (AC-011).
    version: u64,
    teams: vector<Team>,
    rounds: vector<Round>,
    matches: vector<Match>,
    bracket: vector<BracketRef>,
}

/// Sentinel for an unpopulated team slot.
const NO_TEAM: u64 = 0xFFFF_FFFF_FFFF_FFFF;

// ===== Plain-data constructors (no authority required) =====

/// Construct a `Team`.
public fun new_team(name: vector<u8>): Team {
    Team { name }
}

/// Construct a `Round`.
public fun new_round(name: vector<u8>, knockout: bool): Round {
    Round { name, knockout }
}

/// Construct a `Match`.
public fun new_match(
    round: u64,
    home_slot: u64,
    away_slot: u64,
    kickoff_ms: u64,
    weight: u64,
): Match {
    Match { round, home_slot, away_slot, kickoff_ms, weight }
}

/// Construct a `BracketRef`.
public fun new_bracket_ref(from_match: u64, to_match: u64, to_slot: u64): BracketRef {
    BracketRef { from_match, to_match, to_slot }
}

/// Sentinel value used for an unpopulated team slot.
public fun no_team(): u64 {
    NO_TEAM
}

// ===== Authority-gated creation (BookieCap holder only) =====

/// Create the immutable `Competition` template from its component data and
/// freeze it. Only callable by a `BookieCap` holder.
public fun create_competition(
    _cap: &BookieCap,
    teams: vector<Team>,
    rounds: vector<Round>,
    matches: vector<Match>,
    bracket: vector<BracketRef>,
    ctx: &mut TxContext,
) {
    let competition = Competition {
        id: object::new(ctx),
        version: world_cup_pool::version(),
        teams,
        rounds,
        matches,
        bracket,
    };
    transfer::freeze_object(competition);
}

// ===== Read accessors =====

/// Schema version of this competition.
public fun version(c: &Competition): u64 {
    c.version
}

/// Number of teams.
public fun team_count(c: &Competition): u64 {
    c.teams.length()
}

/// Number of ordered rounds.
public fun round_count(c: &Competition): u64 {
    c.rounds.length()
}

/// Number of matches.
public fun match_count(c: &Competition): u64 {
    c.matches.length()
}

/// Number of knockout bracket references.
public fun bracket_count(c: &Competition): u64 {
    c.bracket.length()
}

/// Name of the team at `idx`.
public fun team_name(c: &Competition, idx: u64): vector<u8> {
    c.teams[idx].name
}

/// Whether the round at `idx` is a knockout round.
public fun round_is_knockout(c: &Competition, idx: u64): bool {
    c.rounds[idx].knockout
}

/// The round index a match belongs to.
public fun match_round(c: &Competition, idx: u64): u64 {
    c.matches[idx].round
}

/// The kickoff timestamp (ms) of a match.
public fun match_kickoff_ms(c: &Competition, idx: u64): u64 {
    c.matches[idx].kickoff_ms
}

/// The point weight of a match.
public fun match_weight(c: &Competition, idx: u64): u64 {
    c.matches[idx].weight
}

/// The (home, away) team slots of a match.
public fun match_slots(c: &Competition, idx: u64): (u64, u64) {
    let m = &c.matches[idx];
    (m.home_slot, m.away_slot)
}

/// The (from_match, to_match, to_slot) of a bracket reference.
public fun bracket_ref(c: &Competition, idx: u64): (u64, u64, u64) {
    let b = &c.bracket[idx];
    (b.from_match, b.to_match, b.to_slot)
}

// ===== Test-only helpers =====

#[test_only]
/// Assemble and freeze a `Competition` directly, bypassing the BookieCap-gated
/// `create_competition` so that downstream modules (e.g. pool tests) have a
/// real frozen template to reference without depending on the red-phase stub.
public fun freeze_for_testing(
    teams: vector<Team>,
    rounds: vector<Round>,
    matches: vector<Match>,
    bracket: vector<BracketRef>,
    ctx: &mut TxContext,
) {
    transfer::freeze_object(Competition {
        id: object::new(ctx),
        version: world_cup_pool::version(),
        teams,
        rounds,
        matches,
        bracket,
    })
}

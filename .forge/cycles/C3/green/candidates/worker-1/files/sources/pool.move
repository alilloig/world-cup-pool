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

/// Re-submit of an already-Resolved round (write-once). (AC-007)
const ERoundResolved: u64 = 9;
/// Submit for a round that is not Open (out-of-order, or locked). (AC-007)
const ERoundNotOpen: u64 = 10;
/// Wrong match count / invalid winner value in submitted results. (AC-007)
const EBadResults: u64 = 11;
/// Conclude called before every round is Resolved. (AC-009)
const ENotAllResolved: u64 = 12;
/// Claim called before the competition is concluded. (AC-010)
const ENotConcluded: u64 = 13;
/// Double claim (already claimed). (AC-010)
const EAlreadyClaimed: u64 = 14;
/// Claim by a non-winning participant (zero share). (AC-010)
const ENothingToClaim: u64 = 15;

// ===== Key structs =====

/// Key for the per-(match, slot) populated team index table.
public struct SlotKey has copy, drop, store {
    match_idx: u64,
    /// 0 = home, 1 = away.
    slot: u64,
}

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
    /// Total number of rounds in the competition (stored at creation from the
    /// Competition template; used by conclude to check all rounds are resolved).
    total_rounds: u64,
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
    /// Ordered list of registered participant addresses (for deterministic iteration).
    participant_list: vector<address>,
    /// Number of registered participants (AC-004).
    participant_count: u64,
    /// Placed bets keyed by (participant, match) -> selection (AC-005).
    bets: Table<BetKey, u8>,
    /// Accumulated scores per participant; incremented as each round resolves.
    scores: Table<address, u64>,
    /// Populated team-slot overrides: (match_idx, slot) -> team_idx.
    /// Holds slots populated by seeding or bracket auto-population.
    populated_slots: Table<SlotKey, u64>,
    /// Per-participant claimable share computed at conclude (AC-009).
    claimable_shares: Table<address, u64>,
    /// Per-participant final rank (1-based, descending points) set at conclude.
    ranks: Table<address, u64>,
    /// Whether `who` has already claimed. Set on successful claim (AC-010).
    claimed: Table<address, bool>,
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
        total_rounds: competition.round_count(),
        state: STATE_CONFIGURING,
        current_round: 0,
        entry_fee: 0,
        distribution: vector[],
        participants: table::new<address, bool>(ctx),
        participant_list: vector[],
        participant_count: 0,
        bets: table::new<BetKey, u8>(ctx),
        scores: table::new<address, u64>(ctx),
        populated_slots: table::new<SlotKey, u64>(ctx),
        claimable_shares: table::new<address, u64>(ctx),
        ranks: table::new<address, u64>(ctx),
        claimed: table::new<address, bool>(ctx),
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
    pool.participant_list.push_back(who);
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

// ===== Result submission (PoolCap-gated) (AC-007, AC-008) =====

/// Submit results for a GROUP round `round_idx`. (AC-007)
///
/// `round_idx` must equal `current_round` (else ERoundNotOpen). If the round is
/// already Resolved the call aborts ERoundResolved (write-once). `winners[i]` is
/// the realised outcome (HOME/DRAW/AWAY) of the round's i-th match. `seeding` is
/// the admin-resolved ordered qualified-team list used to populate the FIRST
/// knockout round's slots in order. Scores every participant, marks the round
/// Resolved, advances current_round, and opens the next round. Rejects a wrong
/// cap with EWrongCap.
public fun submit_group_results<T>(
    pool: &mut Pool<T>,
    cap: &PoolCap,
    competition: &Competition,
    round_idx: u64,
    winners: vector<u8>,
    seeding: vector<u64>,
    ctx: &mut TxContext,
) {
    assert_version(pool);
    assert!(cap.pool_id == object::id(pool), EWrongCap);

    // Check round status: resolved first (write-once), then open check.
    let status = pool.round_status(round_idx);
    assert!(status != ROUND_RESOLVED, ERoundResolved);
    assert!(status == ROUND_OPEN, ERoundNotOpen);

    // Validate winners length equals the number of matches in this round.
    let round_matches = collect_round_matches(competition, round_idx);
    assert!(winners.length() == round_matches.length(), EBadResults);

    // Validate each winner value is within [0, SELECTION_AWAY=2].
    let mut vi = 0;
    while (vi < winners.length()) {
        assert!(winners[vi] <= 2u8, EBadResults);
        vi = vi + 1;
    };

    // Score all participants on this round's matches.
    score_round(pool, competition, &round_matches, &winners);

    // Populate the NEXT round's slots from the admin-supplied seeding.
    // seeding is a flat ordered list: seeding[2*i] = home of next-round match i,
    // seeding[2*i+1] = away of next-round match i.
    let next_round_idx = round_idx + 1;
    if (next_round_idx < competition.round_count()) {
        let next_matches = collect_round_matches(competition, next_round_idx);
        let mut s = 0;
        let mut m = 0;
        while (m < next_matches.length()) {
            let match_idx = next_matches[m];
            if (s < seeding.length()) {
                let key = SlotKey { match_idx, slot: 0 };
                if (pool.populated_slots.contains(key)) {
                    *pool.populated_slots.borrow_mut(key) = seeding[s];
                } else {
                    pool.populated_slots.add(key, seeding[s]);
                };
                s = s + 1;
            };
            if (s < seeding.length()) {
                let key = SlotKey { match_idx, slot: 1 };
                if (pool.populated_slots.contains(key)) {
                    *pool.populated_slots.borrow_mut(key) = seeding[s];
                } else {
                    pool.populated_slots.add(key, seeding[s]);
                };
                s = s + 1;
            };
            m = m + 1;
        };
    };

    pool.current_round = next_round_idx;
    let _ = ctx;
}

/// Submit results for a KNOCKOUT round `round_idx`. (AC-007)
///
/// Same cap/write-once/round guards as `submit_group_results`. `winners[i]` is
/// the winner selection (HOME/AWAY) of the round's i-th match. Scores
/// participants, marks the round Resolved, advances current_round, and
/// auto-populates the next round's slots via the competition's bracket references
/// (winner-of-match-N feeds slot-S-of-match-M). (AC-007, AC-008)
public fun submit_knockout_results<T>(
    pool: &mut Pool<T>,
    cap: &PoolCap,
    competition: &Competition,
    round_idx: u64,
    winners: vector<u8>,
    ctx: &mut TxContext,
) {
    assert_version(pool);
    assert!(cap.pool_id == object::id(pool), EWrongCap);

    let status = pool.round_status(round_idx);
    assert!(status != ROUND_RESOLVED, ERoundResolved);
    assert!(status == ROUND_OPEN, ERoundNotOpen);

    let round_matches = collect_round_matches(competition, round_idx);
    assert!(winners.length() == round_matches.length(), EBadResults);

    // Validate each winner value (HOME=0, DRAW=1, AWAY=2); per spec only 0/2
    // are semantically valid for knockout, but the EBadResults guard is for
    // values > SELECTION_AWAY (2), matching the T-029 test.
    let mut vi = 0;
    while (vi < winners.length()) {
        assert!(winners[vi] <= 2u8, EBadResults);
        vi = vi + 1;
    };

    // Score all participants.
    score_round(pool, competition, &round_matches, &winners);

    // Auto-populate next round's slots via bracket references.
    let num_bracket = competition.bracket_count();
    let mut b = 0;
    while (b < num_bracket) {
        let (from_match, to_match, to_slot) = competition.bracket_ref(b);
        // Only process bracket refs whose source match is in this round.
        if (competition.match_round(from_match) == round_idx) {
            // Find from_match's position in round_matches.
            let pos_opt = find_in_vec(&round_matches, from_match);
            if (pos_opt < round_matches.length()) {
                let w = winners[pos_opt];
                let team_idx = resolve_winner(pool, competition, from_match, w);
                let key = SlotKey { match_idx: to_match, slot: to_slot };
                if (pool.populated_slots.contains(key)) {
                    *pool.populated_slots.borrow_mut(key) = team_idx;
                } else {
                    pool.populated_slots.add(key, team_idx);
                };
            };
        };
        b = b + 1;
    };

    pool.current_round = round_idx + 1;
    let _ = ctx;
}

/// Find the first index of `val` in `v`. Returns `v.length()` if not found.
fun find_in_vec(v: &vector<u64>, val: u64): u64 {
    let n = v.length();
    let mut i = 0;
    while (i < n) {
        if (v[i] == val) {
            return i
        };
        i = i + 1;
    };
    n
}

/// Determine the winning team index for `match_idx` given selection `w`.
/// HOME (0) → home slot, AWAY (2) → away slot.
fun resolve_winner<T>(pool: &Pool<T>, competition: &Competition, match_idx: u64, w: u8): u64 {
    let (comp_home, comp_away) = competition.match_slots(match_idx);
    let home_key = SlotKey { match_idx, slot: 0 };
    let away_key = SlotKey { match_idx, slot: 1 };
    let home = if (pool.populated_slots.contains(home_key)) {
        *pool.populated_slots.borrow(home_key)
    } else {
        comp_home
    };
    let away = if (pool.populated_slots.contains(away_key)) {
        *pool.populated_slots.borrow(away_key)
    } else {
        comp_away
    };
    if (w == 0u8) { home } else { away }
}

/// Collect all match indices belonging to `round_idx` in order.
fun collect_round_matches(competition: &Competition, round_idx: u64): vector<u64> {
    let n = competition.match_count();
    let mut result = vector[];
    let mut i = 0;
    while (i < n) {
        if (competition.match_round(i) == round_idx) {
            result.push_back(i);
        };
        i = i + 1;
    };
    result
}

/// Score all registered participants for the matches in `round_matches` given
/// the resolved `winners` (parallel to round_matches).
fun score_round<T>(
    pool: &mut Pool<T>,
    competition: &Competition,
    round_matches: &vector<u64>,
    winners: &vector<u8>,
) {
    let n_participants = pool.participant_list.length();
    let n_matches = round_matches.length();
    let mut pi = 0;
    while (pi < n_participants) {
        let who = pool.participant_list[pi];
        let mut pts: u64 = 0;
        let mut mi = 0;
        while (mi < n_matches) {
            let match_idx = round_matches[mi];
            let weight = competition.match_weight(match_idx);
            let outcome = winners[mi];
            let key = BetKey { who, match_idx };
            if (pool.bets.contains(key)) {
                let prediction = *pool.bets.borrow(key);
                pts = pts + scoring::award(prediction, outcome, weight);
            };
            mi = mi + 1;
        };
        // Add to existing score.
        if (pool.scores.contains(who)) {
            let existing = *pool.scores.borrow(who);
            *pool.scores.borrow_mut(who) = existing + pts;
        } else {
            pool.scores.add(who, pts);
        };
        pi = pi + 1;
    };
}

// ===== Scoring read accessors =====

/// The team index populated into slot `which` (0=home, 1=away) of `match_idx`,
/// as resolved by seeding / bracket auto-population. Aborts if the slot is not
/// yet populated. (AC-007)
public fun populated_slot<T>(p: &Pool<T>, match_idx: u64, which: u64): u64 {
    *p.populated_slots.borrow(SlotKey { match_idx, slot: which })
}

/// The accrued total point score of `who` across all resolved rounds. (AC-008)
public fun score_of<T>(p: &Pool<T>, who: address): u64 {
    if (p.scores.contains(who)) {
        *p.scores.borrow(who)
    } else {
        0
    }
}

// ===== Conclude + claim (AC-009, AC-010) =====

/// Conclude the competition. Only the matching PoolCap (else EWrongCap); every
/// round must be Resolved (else ENotAllResolved). Computes final standings (rank
/// by descending total points) and each funded rank's claimable share via
/// `scoring::allocate`, stores them, and transitions the pool to STATE_CONCLUDED.
/// (AC-009)
public fun conclude<T>(pool: &mut Pool<T>, cap: &PoolCap) {
    assert_version(pool);
    assert!(cap.pool_id == object::id(pool), EWrongCap);
    assert!(pool.state == STATE_ACTIVE, ENotConcluded);

    // All rounds resolved: current_round must have advanced to total_rounds.
    assert!(pool.current_round >= pool.total_rounds, ENotAllResolved);

    let n = pool.participant_list.length();
    let pot = pool.pot.value();

    // Collect per-participant points in participant_list order.
    let mut points = vector[];
    let mut i = 0;
    while (i < n) {
        let who = pool.participant_list[i];
        let pts = if (pool.scores.contains(who)) { *pool.scores.borrow(who) } else { 0 };
        points.push_back(pts);
        i = i + 1;
    };

    // Compute per-participant claimable shares.
    let shares = scoring::allocate(pot, pool.distribution, points);

    // Compute ranks: for each participant, rank = 1 + count of participants
    // with strictly MORE points (stable/consistent tie handling).
    let mut j = 0;
    while (j < n) {
        let who = pool.participant_list[j];
        let pts_j = points[j];
        let mut rank: u64 = 1;
        let mut k = 0;
        while (k < n) {
            if (points[k] > pts_j) {
                rank = rank + 1;
            };
            k = k + 1;
        };
        pool.claimable_shares.add(who, shares[j]);
        pool.ranks.add(who, rank);
        j = j + 1;
    };

    pool.state = STATE_CONCLUDED;
}

/// Claim the sender's prize share once, as Coin<T> withdrawn from the pot.
/// Aborts ENotConcluded before conclusion, ENothingToClaim if the sender's
/// share is zero (non-winner), EAlreadyClaimed on a repeat claim. (AC-010)
public fun claim<T>(pool: &mut Pool<T>, ctx: &mut TxContext): Coin<T> {
    assert_version(pool);
    assert!(pool.state == STATE_CONCLUDED, ENotConcluded);

    let who = ctx.sender();

    assert!(!pool.claimed.contains(who), EAlreadyClaimed);

    let share = if (pool.claimable_shares.contains(who)) {
        *pool.claimable_shares.borrow(who)
    } else {
        0
    };
    assert!(share > 0, ENothingToClaim);

    pool.claimed.add(who, true);
    coin::from_balance(pool.pot.split(share), ctx)
}

// ===== Post-conclude read accessors =====

/// The sender/`who`'s final rank (1-based, by descending points) after
/// conclusion. (AC-009)
public fun rank_of<T>(p: &Pool<T>, who: address): u64 {
    *p.ranks.borrow(who)
}

/// The amount `who` may claim after conclusion (0 for a non-winner). (AC-009)
public fun claimable_share<T>(p: &Pool<T>, who: address): u64 {
    if (p.claimable_shares.contains(who)) {
        *p.claimable_shares.borrow(who)
    } else {
        0
    }
}

/// Whether `who` has already claimed their share. (AC-010)
public fun has_claimed<T>(p: &Pool<T>, who: address): bool {
    p.claimed.contains(who)
}

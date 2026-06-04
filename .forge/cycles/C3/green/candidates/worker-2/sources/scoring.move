/// Pure scoring and prize-allocation math (AC-008, AC-009).
///
/// This module is stateless — it takes plain numbers and returns plain numbers.
/// The `pool` module calls it after scoring all predictions and when concluding.
module world_cup_pool::scoring;

// ===== Weighted prediction award =====

/// Award `weight` points if `prediction` matches the realised `outcome`,
/// otherwise zero. (AC-008)
public fun award(prediction: u8, outcome: u8, weight: u64): u64 {
    if (prediction == outcome) { weight } else { 0 }
}

// ===== Tiered prize allocation =====

/// Allocate `pot` across `distribution` (per-tier basis points, summing to
/// 10_000) given participant `points` (parallel to the registered-address
/// vector). Returns a parallel vector of per-participant claimable amounts.
///
/// Ranking: descending points. Tier `i` (0-based) corresponds to rank `i+1`
/// (1-based). Participants tied at the same points value that span a tier
/// boundary share all of those tiers' combined bps equally.
///
/// The returned shares sum to ≤ `pot`; integer-division dust (the difference)
/// is NOT distributed and is left for the pot to retain. (AC-009)
public fun allocate(
    pot: u64,
    distribution: vector<u64>,
    points: vector<u64>,
): vector<u64> {
    let n = points.length();
    if (n == 0) {
        return vector[]
    };
    let tier_count = distribution.length();

    // --- Build a sorted index: indices of participants in descending points order.
    // Simple insertion sort (small N expected).
    let mut order: vector<u64> = vector[];
    let mut i = 0;
    while (i < n) {
        order.push_back(i);
        i = i + 1;
    };
    // Bubble sort by descending points (stable enough for equal ties).
    let mut i = 0;
    while (i < n) {
        let mut j = i + 1;
        while (j < n) {
            let a = order[i];
            let b = order[j];
            if (points[a] < points[b]) {
                // swap
                *order.borrow_mut(i) = b;
                *order.borrow_mut(j) = a;
            };
            j = j + 1;
        };
        i = i + 1;
    };

    // --- Assign shares to participants via tier→rank-slot assignment.
    // shares[k] = amount participant k (in original points[] order) will receive.
    let mut shares: vector<u64> = vector[];
    let mut k = 0;
    while (k < n) {
        shares.push_back(0u64);
        k = k + 1;
    };

    // Walk through tiers; for each tier, find the band of participants tied at
    // that rank position's points value, spanning any consecutive tiers they
    // cover, and split the combined bps equally.
    //
    // rank_cursor: the current position in the sorted order (0-based).
    let mut rank_cursor: u64 = 0;

    let mut tier = 0;
    while (tier < tier_count && rank_cursor < n) {
        // The participant at rank_cursor occupies this tier's rank slot.
        let anchor_points = points[order[rank_cursor]];

        // Find how many consecutive participants are tied at anchor_points.
        let mut tie_end = rank_cursor;
        while (tie_end < n && points[order[tie_end]] == anchor_points) {
            tie_end = tie_end + 1;
        };
        let tie_count = tie_end - rank_cursor; // >= 1

        // Find how many consecutive tiers this tie group consumes.
        // A tie group of size `tie_count` starting at tier `tier` spans tiers
        // [tier, tier + tie_count - 1] (but capped at tier_count - 1).
        //
        // More precisely: we sum the bps of all tiers [tier .. tier+tie_count-1]
        // (the tiers that would have been individually occupied) and split
        // equally among the tied participants.
        let tier_span = if (tier + tie_count <= tier_count) {
            tie_count
        } else {
            tier_count - tier
        };

        // Sum the bps for the spanned tiers.
        let mut combined_bps: u64 = 0;
        let mut t = tier;
        while (t < tier + tier_span) {
            combined_bps = combined_bps + distribution[t];
            t = t + 1;
        };

        // Per-tier bps amount = pot * combined_bps / 10_000, then split by tie_count.
        // Use integer division; dust stays in pot.
        let tier_amount = pot * combined_bps / 10_000;
        let per_person = tier_amount / tie_count;

        // Assign to each tied participant.
        let mut p = rank_cursor;
        while (p < tie_end) {
            let idx = order[p];
            *shares.borrow_mut(idx) = per_person;
            p = p + 1;
        };

        // Advance tier by the number of tiers consumed.
        tier = tier + tier_span;
        // Advance rank cursor past this tie group.
        rank_cursor = tie_end;
    };

    shares
}

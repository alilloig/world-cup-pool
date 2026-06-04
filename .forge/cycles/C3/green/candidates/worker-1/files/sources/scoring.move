/// Pure scoring + allocation math for the World Cup Pool (AC-008, AC-009).
///
/// This module is stateless; it is called by `pool` during result submission
/// (to tally points) and `conclude` (to compute per-participant claimable shares).
module world_cup_pool::scoring;

// ===== Award =====

/// Award the point weight for a single match prediction.
/// Returns `weight` iff `prediction == outcome`, else 0. (AC-008)
public fun award(prediction: u8, outcome: u8, weight: u64): u64 {
    if (prediction == outcome) { weight } else { 0 }
}

// ===== Allocate =====

/// Allocate `pot` across the configured `distribution` (per-tier basis points,
/// summing to 10_000) given participant `points` (parallel to the
/// registered-address vector).
///
/// Ranking is by descending points. Tier i covers the next rank-slot in
/// declaration order (tier 0 = rank 1, tier 1 = rank 2, …). Participants TIED
/// at the points value that spans a tier boundary split that tier's combined bps
/// share equally (integer-division remainder is NOT allocated — it is left as
/// dust for the pot to retain). The returned shares vector is parallel to
/// `points` (same indices). The sum of all returned shares is ≤ `pot`. (AC-009)
public fun allocate(
    pot: u64,
    distribution: vector<u64>,
    points: vector<u64>,
): vector<u64> {
    let n = points.length();
    let num_tiers = distribution.length();

    // Output: per-participant claimable amount (parallel to `points`).
    let mut shares = vector::tabulate!(n, |_| 0u64);

    if (n == 0 || num_tiers == 0 || pot == 0) {
        return shares
    };

    // Step 1: build a sorted-descending index array by points.
    // Simple insertion sort (N is small in practice).
    let mut sorted_indices = vector::tabulate!(n, |i| i);
    let mut i = 1;
    while (i < n) {
        let key_idx = sorted_indices[i];
        let key_pts = points[key_idx];
        let mut j = i;
        while (j > 0 && points[sorted_indices[j - 1]] < key_pts) {
            let prev = sorted_indices[j - 1];
            *sorted_indices.borrow_mut(j) = prev;
            j = j - 1;
        };
        *sorted_indices.borrow_mut(j) = key_idx;
        i = i + 1;
    };

    // Step 2: assign tiers in rank order.
    // `rank` is the 0-based position in the sorted order (0 = highest scorer).
    // For each tier t (0-based), the "canonical" rank slot is t.
    // If multiple participants tie at the same point value and their ranks
    // straddle one or more tier boundaries, those tiers are pooled and split.

    let mut rank: u64 = 0;
    let mut tier: u64 = 0;

    while (rank < n && tier < num_tiers) {
        // The point value at this rank determines the tie group.
        let tie_pts = points[sorted_indices[rank]];

        // Count how many consecutive participants share `tie_pts`.
        let mut tie_count: u64 = 0;
        let mut k = rank;
        while (k < n && points[sorted_indices[k]] == tie_pts) {
            tie_count = tie_count + 1;
            k = k + 1;
        };

        // Pool bps for all tiers that fall within [tier, tiers_end).
        // Only tiers from `tier` up to min(rank+tie_count, num_tiers) are
        // relevant — participants past rank num_tiers-1 get nothing.
        let tiers_start = tier;
        let tiers_end = if (rank + tie_count < num_tiers) {
            rank + tie_count
        } else {
            num_tiers
        };

        let mut pooled_bps: u64 = 0;
        let mut t = tiers_start;
        while (t < tiers_end) {
            pooled_bps = pooled_bps + distribution[t];
            t = t + 1;
        };

        // Compute each tied participant's share = (pot * pooled_bps) / (10_000 * tie_count).
        // Integer division — the remainder is dust and stays in the pot.
        let pooled_amount = (pot * pooled_bps) / 10_000;
        let per_participant = pooled_amount / tie_count;

        // Assign this share to each tied participant.
        let mut p = rank;
        while (p < rank + tie_count) {
            *shares.borrow_mut(sorted_indices[p]) = per_participant;
            p = p + 1;
        };

        // Advance rank past the entire tie group; advance tier past the slots consumed.
        rank = rank + tie_count;
        tier = tiers_end;
    };

    shares
}

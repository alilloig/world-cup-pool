/// Pure scoring and prize-allocation math for the World Cup Pool (AC-008, AC-009).
///
/// This module contains no Sui objects; it is called by `pool` to compute per-
/// participant point awards and to allocate the prize pot across tiers.
module world_cup_pool::scoring;

// ===== Scoring =====

/// Award the point weight for one match: returns `weight` if `prediction`
/// matches the realised `outcome`, else 0. (AC-008)
public fun award(prediction: u8, outcome: u8, weight: u64): u64 {
    if (prediction == outcome) { weight } else { 0 }
}

// ===== Allocation =====

/// Allocate `pot` across `distribution` (per-tier bps, each entry = one rank-
/// slot in declaration order) given participant `points` (parallel to the
/// registered-address vector). Returns a parallel vector of per-participant
/// claimable amounts. sum(result) <= pot; the unallocated remainder (integer-
/// division dust) is NOT distributed. (AC-009)
///
/// Rules:
///   - Rank participants by descending points.
///   - Tier i covers rank-slot i (0-based): tier 0 = 1st place, tier 1 = 2nd, …
///   - When N participants tie at the same points value, they collectively occupy
///     N rank-slots.  The bps of all rank-slots they span that have a funded tier
///     entry are summed into a "combined share" which is then divided equally
///     among all N tied participants (integer division; dust not distributed).
///   - Participants whose rank falls beyond the distribution length get 0.
public fun allocate(
    pot: u64,
    distribution: vector<u64>,
    points: vector<u64>,
): vector<u64> {
    let n = points.length();
    // Result vector, initially all zeros.
    let mut shares = vector::tabulate!(n, |_| 0u64);

    if (n == 0 || distribution.length() == 0 || pot == 0) {
        return shares
    };

    // --- Build an indirect sort: sorted_idx[i] = original index of the
    //     i-th highest scorer (descending). Use insertion sort (n is small). ---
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

    let tier_count = distribution.length();

    // --- Walk through sorted participants in tie-groups. ---
    // `rank_slot` = next tier index (0-based rank position).
    let mut rank_slot = 0u64;
    let mut sorted_pos = 0u64;

    while (sorted_pos < n && rank_slot < tier_count) {
        let cur_pts = points[sorted_idx[sorted_pos]];

        // Count how many participants share cur_pts (the tie group).
        let mut tie_count = 0u64;
        let mut k = sorted_pos;
        while (k < n && points[sorted_idx[k]] == cur_pts) {
            tie_count = tie_count + 1;
            k = k + 1;
        };

        // The tie group occupies rank-slots [rank_slot, rank_slot + tie_count).
        // Slots within the funded tier range: [rank_slot, min(rank_slot+tie_count, tier_count)).
        let end_slot = if (rank_slot + tie_count < tier_count) {
            rank_slot + tie_count
        } else {
            tier_count
        };

        // Sum bps of all funded rank-slots this tie group spans.
        let mut combined_bps = 0u64;
        let mut s = rank_slot;
        while (s < end_slot) {
            combined_bps = combined_bps + distribution[s];
            s = s + 1;
        };

        // Total prize for this tie group, then split equally among all tie_count
        // participants (including those spilling beyond the funded range — they
        // reduce everyone's share via the equal split, but per T-037 we do divide
        // among ALL tie_count participants regardless).
        let total_share = (((pot as u128) * (combined_bps as u128)) / 10_000u128) as u64;
        let per_participant = total_share / tie_count;

        // Assign the (same) per_participant amount to every tied participant.
        let mut t = sorted_pos;
        while (t < sorted_pos + tie_count) {
            *shares.borrow_mut(sorted_idx[t]) = per_participant;
            t = t + 1;
        };

        rank_slot = rank_slot + tie_count;
        sorted_pos = sorted_pos + tie_count;
    };

    shares
}

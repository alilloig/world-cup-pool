/**
 * Shared gRPC `json`-projection coercers. The gRPC `json` projection is
 * documented to vary by transport — gRPC may flatten `Balance<T>` / single-field
 * wrappers while JSON-RPC nests them; the flattening is NOT documented for gRPC —
 * so these accept either shape and never throw (COR-1 / IDM-1). Used by both
 * `sui.ts` (pool projection) and `competition.ts` (competition projection) so the
 * shape-tolerance logic lives in exactly one place.
 */

/**
 * Coerce a value that may be a bare number/string OR a single-field wrapper
 * (`{ value: ... }`) into a bigint. Defaults to 0n.
 */
export function asBigInt(v: unknown): bigint {
  if (typeof v === 'bigint') return v;
  if (typeof v === 'number' && Number.isFinite(v)) return BigInt(Math.trunc(v));
  if (typeof v === 'string' && /^-?\d+$/.test(v.trim())) return BigInt(v.trim());
  if (v && typeof v === 'object') {
    const wrapped = (v as Record<string, unknown>).value;
    if (wrapped !== undefined && wrapped !== v) return asBigInt(wrapped);
  }
  return 0n;
}

/**
 * Coerce a value that may be a bare number/string (or a `{ value: ... }`
 * wrapper) into a finite number (truncating). Defaults to 0.
 */
export function asNumber(v: unknown): number {
  const n = Number(asBigInt(v));
  return Number.isFinite(n) ? n : 0;
}

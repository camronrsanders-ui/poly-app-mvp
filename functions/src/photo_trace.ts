// Emulator-only diagnostics for profile-photo delivery.
//
// Deployed functions never run with FUNCTIONS_EMULATOR set, so every call
// to photoTrace is a no-op in production: no log lines are emitted and no
// response shape changes. On the local rig the lines land in the
// Functions emulator log, where they record the exact bucket name,
// document counts, drop reasons, and minted URL hosts the photo callables
// observed. That is the evidence that tells a seed/server bucket
// divergence (the listing finds documents but every object read misses)
// apart from a view-permission denial and from a client-side fetch
// failure (the listing mints a URL the phone then cannot reach).
export function photoTrace(
  message: string,
  fields: Record<string, unknown> = {},
): void {
  if (process.env.FUNCTIONS_EMULATOR !== 'true') return;
  console.log(`[photo-trace] ${message}`, fields);
}

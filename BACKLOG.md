# Backlog

> **RESUME HERE** — Phase 1 is complete and measured (`docs/phase-1-findings.md`).
> Next is **Phase 2: justified-row geometry + rotation decks** — pure, fully unit
> tested, rendered statically. No animation until the packing math is proven.
> Plan: `~/.claude/plans/rustling-hugging-llama.md`.

## Blocked on you

- **Create the stable signing identity.** `Scripts/make-signing-identity.sh` gets
  as far as importing the certificate; the last two steps need interactive
  authorisation and cannot be scripted. Until then every rebuild re-asks for
  Photos permission, and the plan's "TCC grant survives three rebuilds" criterion
  stays unverified.

## Deferred, with the trigger that should un-defer it

- **GRDB / persistence.** The core tier is in memory and rebuilds in ~450 ms.
  Add a database when the enriched tier lands (Phase 6) — EXIF and QuickTime reads
  are expensive and can hit the network, which is data actually worth persisting.
  Dominant colour and per-asset capture overrides go in at the same time.
- **Incremental change handling.** A library change currently rebuilds the whole
  core tier behind a 300 ms debounce. Switch to `PHFetchResultChangeDetails`
  deltas if that rebuild ever shows up at 100k assets.
- **Batched `PHAsset` lookup.** `ThumbnailService` resolves one identifier per
  request. Batch it if it appears on the request path under profiling.
- **Frame metrics in the HUD.** Frame time and dropped frames need the
  `CADisplayLink` that arrives in Phase 3.
- **`detail` thumbnail bucket.** Phase 4 owns the detail overlay and should size
  the bucket from the actual screen, so it was left out rather than guessed at.

## Decisions Phase 3 must make

- **Weight tile size on `captureVerdict.reason`, not `likelyCaptured`.** The
  boolean is true for 99.3% of this library; the reason splits it 73/26. See
  `docs/phase-1-findings.md` §2.

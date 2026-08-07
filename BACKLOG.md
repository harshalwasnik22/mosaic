# Backlog

> **RESUME HERE** — Phase 2 is committed (`d484557`) and measured
> (`docs/phase-2-findings.md`). **Phase 3 is in progress**: drift, gravity void,
> focal cell with hysteresis, crystallise, accessibility, Reduce Motion.
> Task plan: `docs/plans/active/phase-3-moments-wall.md` — T1 (pure `GravityField`
> + culling) → T2 (`WallRenderer`) → T3 (view, input, a11y, Reduce Motion),
> strictly sequential. Architecture: `~/.claude/plans/rustling-hugging-llama.md` §5.
>
> **The eye judgement on the wall is still not made.** Phase 3 assumes
> proportional bucket weighting is kept (findings §1), so the wall stays ~80%
> portrait. Reversing it is one function in `RotationDeck` and no rework — but
> nobody has looked yet. Once T3 lands, Reduce Motion gives the still render that
> `StaticWallView` used to provide.

## Blocked on you

- **Create the stable signing identity.** `Scripts/make-signing-identity.sh` gets
  as far as importing the certificate; the last two steps need interactive
  authorisation and cannot be scripted. Until then every rebuild re-asks for
  Photos permission, and the plan's "TCC grant survives three rebuilds" criterion
  stays unverified. This is no longer only theoretical: it cost a Phase 2
  measurement run, which blocked on an unanswered TCC prompt and had to be redone.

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
- **A library change blanks the view.** `PhotoKitSource.load()` sets state to
  `.loading` on *every* rebuild, including debounced reloads, so any edit in Photos
  replaces the wall with "Reading the library…" for ~450 ms. Harmless while the
  wall is static; it will be jarring once the wall is alive. Fix by distinguishing
  a first load from a reload when it starts to show.

## Decisions Phase 3 must make

- ~~**Weight tile size on `captureVerdict.reason`, not `likelyCaptured`.**~~ **Done
  in Phase 2.** `Prominence` keys off the reason, and prominence enters the
  geometry through row height rather than per-tile scaling.
- **Build the rotation deck once and keep it.** 16.6 of the 17.8 ms it takes to
  build a torus is the deck shuffle, which is `O(library)`; the packing is
  `O(tiles on screen)` at ~1.2 ms. Rebuilding the layout on a window drag is fine,
  rebuilding the deck is not — it also re-deals every tile, swapping photographs
  under the user's hands. `docs/phase-2-findings.md` §2.
- **Whether to keep proportional bucket weighting.** The wall is 80% portrait
  because the library is. Flattening the mix would buy row rhythm but make rare
  buckets repeat visibly, because proportional weighting is what makes every bucket
  cycle at the same rate. Recommendation is to keep it; settle it by eye once the
  wall moves. `docs/phase-2-findings.md` §1.
- **Where the deck is consulted.** `RotationDeck.next` must be called only when a
  cell has wrapped *fully* off-screen, or the user witnesses the swap. Phase 2
  deals every tile once at build time and never rotates, so this path is unproven.

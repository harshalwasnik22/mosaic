# Backlog

> **RESUME HERE** — Phase 3 is **written and committed but not yet verified**
> (`9e3beb1`, `7d985f2`, `8cac65b`). The wall animates: drift, gravity void, focal
> with hysteresis, crystallise, accessibility, Reduce Motion.
> Plan: `docs/plans/active/phase-3-moments-wall.md`.
>
> **Next action is 10 minutes at the window, and only you can do it.** 63 tests
> pass and the bundle builds, but every criterion that decides whether the wall is
> actually good — B1, B2, B3, B5 and all six C criteria — is a runtime observation.
> None has been made. `Scripts/bundle.sh`, `open build/Mosaic.app`, then work the
> checklist under "Manual verification" below. Do not write Phase 4 until it passes.
>
> **Phase 4 is captured, not approved**:
> `docs/plans/active/phase-4-detail-overlay.md` — click opens the void further,
> pins the photo while the wall slides behind it, and surfaces favourite / share /
> download / add-to-column / delete plus prev-next arrows. It has **six open
> questions that change what gets built**, including what a "column" is and
> whether delete belongs on the front page at all. Answer those before any code.

## Manual verification — Phase 3 (nothing below has been done)

Open the app with the HUD on (**Metrics** in the toolbar). The HUD was extended
this phase specifically to make these readable.

1. **B1 — 60fps.** Leave the wall drifting 60 seconds. HUD `frame` median must
   stay under 16.6 ms and `dropped` must not climb steadily.
2. **B2 — layer bound.** Drag the window from small to full screen. HUD
   `layers` must never exceed `bound`.
3. **B3 — the deck is built once.** HUD `deck builds` must read **1** after a
   resize sweep. If it climbs on resize, the `O(library)` shuffle is back on the
   resize path and photographs are being re-dealt under the cursor.
4. **B5 — seams.** Watch 60 seconds for a vertical or horizontal stripe where the
   torus wraps.
5. **C1 — VoiceOver.** Cmd-F5, tab into the wall, confirm cells are reachable and
   read out with a date or place.
6. **C2/C3 — Reduce Motion.** System Settings → Accessibility → Display → Reduce
   Motion. Wall must go **completely** still — no drift, no crystallise, no
   gravity — while the focal tile still follows the cursor. Toggle it back with
   the app running; it must react without a relaunch.
7. **C4 — keyboard.** Arrows move the focal cell, Return, Escape, Tab.
8. **C5 — occlusion.** Cover the window with another app. CPU should fall to
   ~zero.
9. **C6 — hit testing.** Move the cursor so the void is wide open, then click a
   tile at the edge of the void. The tile you clicked must be the tile that
   responds — not its neighbour. This one had a real bug; it is the one most
   worth actually trying.

Also still unjudged: **the wall is ~80% portrait** because the library is
(`docs/phase-2-findings.md` §1). Phase 3 assumed proportional weighting is kept.
Reversing it is one function in `RotationDeck` and no rework — but decide it now
that the wall moves.

## Blocked on you

- **Create the stable signing identity.** `Scripts/make-signing-identity.sh` gets
  as far as importing the certificate; the last two steps need interactive
  authorisation and cannot be scripted. Until then every rebuild re-asks for
  Photos permission, and the plan's "TCC grant survives three rebuilds" criterion
  stays unverified. This is no longer only theoretical: it cost a Phase 2
  measurement run, which blocked on an unanswered TCC prompt and had to be redone.

## Deferred, with the trigger that should un-defer it

- **The 256-layer ceiling cannot cover a large external display.** Measured at the
  Phase 3 tile size: a 1440×932 viewport needs 99 layers against a bound of 256,
  but a 3456×2160 one needs **601** — the pool clamps at 256 and the cells beyond
  it have no layer to draw into. Pre-existing, not caused by the smaller tiles;
  they only make it bite sooner. Harmless on this Mac, whose panel is 2880×1864
  Retina = 1440×932 points. Raising the ceiling is *not* the fix: 256 tiles at the
  352px wall bucket is ~127 MB of distinct thumbnails, already half the 256 MB
  cache cap, and 601 would thrash it. The fix is to grow tile size with viewport
  area on large displays rather than tile count. Un-defer when an external monitor
  is plugged in.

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

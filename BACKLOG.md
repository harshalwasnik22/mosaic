# Backlog

> **RESUME HERE** — Phase 3 is **verified** (2026-08-07). All nine runtime
> criteria observed and passing; see "Manual verification" below for what each
> one actually read. The wall animates: drift, gravity void, focal with
> hysteresis, crystallise, accessibility, Reduce Motion.
> Plan: `docs/plans/completed/phase-3-moments-wall.md`.
>
> **Phase 4 is scoped and buildable.** All six open questions decided 2026-08-07:
> `docs/plans/active/phase-4-detail-overlay.md`. Click opens the void to the 520pt
> detail stage, pins the photo while the wall slides behind it, and surfaces
> **favourite / share / download** plus prev-next arrows at the viewport margins.
> Bookmark dropped, add-to-column deferred to Phase 7, **delete stays in Phase 5**.
>
> **T2, the camera, is done and verified at the window (2026-08-07).** The clicked
> photo holds still while the wall slides behind it; 67 tests pass and the bundle
> signs. Escape closes detail, clicking empty space closes it, arrows move between
> photos while open.
>
> **Next action: T1, the detail radius stage** — the cheapest remaining task and
> the one that completes the effect the user actually asked for ("the surrounding
> photos move a bit further outside"). Set a third multiple off the measured floor
> **by eye**; do not use §5.5's literal 520pt, which predates Phase 2 and clamps.
> Then T3 (chrome) and T4 (prev/next cross-fade).

## Manual verification — Phase 3 (all nine passed, 2026-08-07)

Observed at the window with the HUD on (**Metrics** in the toolbar).

| | Criterion | Result |
| --- | --- | --- |
| B1 | 60fps over 60 s of drift | pass |
| B2 | `layers` never exceeds `bound` across a resize sweep | pass |
| B3 | deck not rebuilt on resize | pass — see note |
| B5 | no torus seam over 60 s | pass |
| C1 | VoiceOver reaches cells, reads date/place | pass |
| C2/C3 | Reduce Motion stills the wall, reacts live | pass |
| C4 | arrows / Return / Escape / Tab | pass |
| C5 | occluded window drops CPU to ~zero | pass |
| C6 | click at the edge of an open void hits the right tile | pass |

**B3 read 4, not 1, and that is correct.** `library changes` read 3 and the
counter was not tinted red. A deck build is legitimate per library change, so
the expected count is `reloadCount + 1` — which is exactly what
`MetricsHUD.swift:118` tints against. The `O(library)` shuffle is off the resize
path, which is what the criterion was actually protecting. Reword the criterion
to "`deck builds` must equal `library changes` + 1" if it is ever re-run.

**Settled 2026-08-07: keep proportional bucket weighting.** The wall stays ~80%
portrait because the library is. Flattening the weights would make `wide` — 8% of
the library — cover ~25% of cells, so it would visibly repeat roughly 3× faster
than portraits refill (`docs/phase-2-findings.md` §1). A wall whose purpose is
showing you your own library must not loop; drift, gravity and scale already
supply the variety flattening would buy. No code change. This was the last open
Phase 3 decision.

## Blocked on you

- **Confirm the Photos prompt stops reappearing.** One observation, next time you
  launch. Signing is fixed (below), so macOS should ask for Photos **once** more —
  the designated requirement changed, so TCC sees a new app — and then never again
  across rebuilds. If it asks a second time after a rebuild, something else is
  wrong and the signing work was not the cause.

## Done — stable signing identity (2026-08-07)

`"Mosaic Dev"` is now a valid code-signing identity and `Scripts/bundle.sh` picks
it automatically over ad-hoc.

What was actually wrong: the identity had existed all along, paired with its
private key — `security find-identity` was reporting `CSSMERR_TP_NOT_TRUSTED`.
Only the **trust** step was missing. The key-partition-list step the script warns
about turned out to be unnecessary; `security import -T /usr/bin/codesign` in the
original run had already authorised codesign, confirmed by signing a throwaway
binary successfully before touching it.

The designated requirement is now:

```
identifier "com.harshalwasnik.mosaic" and certificate leaf = H"a73041c6…"
```

**That expression does not reference the binary**, which is the whole point — the
ad-hoc requirement it replaces pinned to the cdhash, and the cdhash is what
changed on every build. DR stability across rebuilds follows from the form of the
requirement, not from a measurement.

The certificate is kept at `~/.mosaic-signing-cert.pem` (public cert only, no key)
in case the trust setting ever needs re-applying:

```
security add-trusted-cert -r trustRoot -p codeSign \
    -k "$HOME/Library/Keychains/login.keychain-db" "$HOME/.mosaic-signing-cert.pem"
```

Note `security find-identity` *without* `-p codesigning` still prints
`CSSMERR_TP_NOT_TRUSTED` under the X.509 Basic policy. That is correct and
deliberate: the cert is trusted for `codeSign` only, not as a general-purpose
root. Check it with `security find-identity -v -p codesigning`.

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
- **A library change resets the wall, not just blanks it.** `PhotoKitSource.load()`
  sets state to `.loading` on *every* rebuild, including debounced reloads
  (`PhotoKitSource.swift:93`). That flips `LibraryView.content` away from `.ready`,
  which tears `MomentsWallHostView` down and builds a **new `WallRenderer`** when it
  comes back — so it is not only ~450 ms of "Reading the library…", it is a full
  reset of drift phases, spring positions, focal state and gravity. The seed is
  fixed (`WallPlan.seed`), so the same photographs return, but the wall visibly
  jumps back to frame zero. Confirmed during Phase 3 verification: this is the
  mechanism behind `deck builds` reading 4 against 3 library changes.
  Fix by distinguishing a first load from a reload so the wall survives the reload.
  Now that the wall is alive, this is the most visible defect left.

## Decisions Phase 3 had to make — all closed

- ~~**Weight tile size on `captureVerdict.reason`, not `likelyCaptured`.**~~ **Done
  in Phase 2.** `Prominence` keys off the reason, and prominence enters the
  geometry through row height rather than per-tile scaling.
- ~~**Build the rotation deck once and keep it.**~~ **Done and verified at the
  window (B3).** The deck is held per renderer and rebuilt only when the library
  signature changes (`WallRenderer.makeDeck`), so the `O(library)` shuffle — 16.6
  of the 17.8 ms it takes to build a torus — stays off the resize path.
  `docs/phase-2-findings.md` §2.
- ~~**Whether to keep proportional bucket weighting.**~~ **Kept, 2026-08-07.**
  See the settled note above; `docs/phase-2-findings.md` §1 has the arithmetic.
- ~~**Where the deck is consulted.**~~ **Done.** `RotationDeck.next` is gated on
  `WallLayout.hasFullyExitedViewport` and the new asset is handed to the *next*
  copy to be assigned rather than the live one (`WallRenderer.swift:503-517`), so
  no on-screen layer changes contents at the seam. B5 watched 60 s without a
  visible swap, which is real evidence — a wrong gate here shows up as a tile
  changing picture in view.

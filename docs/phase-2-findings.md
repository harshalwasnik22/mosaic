# Phase 2 — justified-row geometry and rotation decks

Measured 2026-08-07 on this machine. macOS 26.5, Swift 6.3.3, Command Line Tools
only. Library: **13,664 assets**, iCloud Photos with Optimize Mac Storage on.

Reproduce with:

```sh
Scripts/test.sh                       # 55 tests, 11 suites
Scripts/bundle.sh
open -n -W -a "$PWD/build/Mosaic.app" \
  --env MOSAIC_EXIT_AFTER_LOAD=1 --env MOSAIC_SPIKE_LOG=/tmp/mosaic-phase2.log
```

| | |
|---|---|
| torus at 1440×932 | **6 rows, 63 tiles** |
| wall build, total | 17.8 ms |
| — of which deck shuffle | **16.6 ms** |
| — of which row packing | ~1.2 ms |
| bucket mix | portrait 80%, landscape 12%, wide 8%, square 1% |

The geometry ships as two pure types in `MosaicCore` — `WallLayout` and
`RotationDeck` — with no PhotoKit, no AppKit and no window, plus a static
`StaticWallView` that renders them and nothing else. Animation is Phase 3, and the
separation is the point: a row two points short or a tile with a subtly wrong
aspect is invisible once everything is drifting, and obvious when it is still.

---

## 1. The library is 80% portrait, and that decides how the wall is weighted

This is the Phase 2 equivalent of Phase 0's bucket threshold and Phase 1's verdict
split: a measurement that settles a design question before it is built.

| Bucket | Share |
|---|---|
| portrait (0.66) | **80%** |
| landscape (1.5) | 12% |
| wide (1.78) | 8% |
| square (1.0) | 1% |

Verified as a real property of the library rather than a classification bug, by
checking the bucketing against known capture dimensions:

```
iPhone photo upright   3024x4032  aspect 0.750 -> portrait
iPhone photo sideways  4032x3024  aspect 1.333 -> landscape
iPhone video portrait  1080x1920  aspect 0.562 -> portrait
iPhone video landscape 1920x1080  aspect 1.778 -> wide
screenshot 15 Pro      1179x2556  aspect 0.461 -> portrait
panorama              10000x2500  aspect 4.000 -> wide
```

A phone-dominant library held upright is simply mostly portrait. The 12/8 split
between landscape and wide is close to photos-versus-video: 16:9 video lands in
`wide`, 4:3 photo in `landscape`.

**Consequence.** `WallLayout` draws each cell's bucket from the library's real
distribution, so a row of ~10.5 tiles is roughly 8 portrait, 1 landscape, 1 wide.
The wall will read as portrait-dominant. The alternative — flattening the weights
so each shape appears equally often — buys visual rhythm at a cost that is worth
stating plainly:

> With proportional weights, **every bucket cycles at the same rate.** Cells of a
> bucket are dealt in proportion to that bucket's weight, and the deck for that
> bucket is the same proportion of the library, so `deckSize / dealRate` is equal
> across all four. Flatten the weights and the rare buckets deal far faster than
> they refill — the 8% of assets in `wide` would be asked to cover ~25% of cells
> and would visibly repeat while portraits were still on their first pass.

Recommendation: **keep proportional weighting.** Uniform rotation coverage is
worth more than row rhythm, and the wall has drift, gravity and scale variation to
create visual interest without distorting what the library actually contains.
Phase 3 should revisit this only after seeing the wall in motion.

## 2. Cost is the deck shuffle, not the packing

17.8 ms to build a torus, of which **16.6 ms is shuffling 13,664 identifiers** into
per-bucket decks. Packing the 63 cells that actually fit the viewport costs ~1.2 ms.

The two halves scale differently and that is the whole finding: the deck is
`O(library)` while the packing is `O(tiles on screen)`. Phase 3 must therefore
**build the deck once and keep it**, never rebuild it per resize or per frame.
Rebuilding the layout on a window drag is fine; rebuilding the deck is not — and
it would also re-deal every tile, swapping the photographs under the user's hands.

Extrapolated to 100k assets the deck build is ~120 ms, still a one-time startup
cost and comfortably inside B2's 250 ms layout budget.

## 3. What the tests actually pin down

25 new tests across `WallLayoutTests` and `RotationDeckTests` (55 total, all
passing). The ones that earn their keep:

- **Every cell renders at exactly its bucket's aspect.** This is the regression
  test for the packing bug the plan review caught: computing widths from aspect and
  then normalising the widths to fill the row silently changes every aspect ratio
  on screen. Deriving row *height* from the fit is what makes it exact.
- **Each row spans exactly the period width, counting `n` gaps rather than `n − 1`.**
  The gap across the horizontal wrap seam has to match the gaps inside the row, or
  the seam shows as a stripe the moment the row drifts.
- **The vertical period is derived**, `Σ rowHeight + R·gap`, never preset — a preset
  period could only be honoured by scaling rows, which reintroduces the aspect bug.
- **Both seams are continuous**, and no row exceeds the top of the jitter band.
- **Seeded decks are reproducible and exhaustive**: the full deck is dealt before
  any asset repeats, which is what makes "every asset is eventually reachable" a
  guarantee rather than a probability.
- **The layout only ever asks for shapes the deck can fill**, because the bucket
  weights come from the deck itself. If this breaks, the wall renders holes.

Buckets are classified by *ratio*, not difference: an aspect of 1.25 sits exactly
halfway between square and landscape on a number line but crops less as landscape,
and crop severity is what the user actually sees.

## 4. Prominence uses the verdict reason, as Phase 1 required

Phase 1 found `likelyCaptured` true for 99.3% of the library and therefore useless
as a weighting signal. `Prominence` accordingly keys off `captureVerdict.reason`:
location present (73%) is `prominent`, everything else is `ordinary`.

Prominence enters the geometry through **row height**, not through per-tile
scaling. A row whose jittered target is at or above the base height fits fewer
cells, so each one renders larger, and that row is filled from the prominent deck.
That is how "shown larger because you took it" happens without any special case in
the packer.

Deliberately **two tiers, not the three the Phase 1 findings sketch**: screenshots
and synced assets together are 0.7% of this library, too few to change what the
wall looks like. Split them out if a library turns up where they are not a
rounding error.

## 5. Review findings fixed

An independent Codex review against `main` raised two, both confirmed against the
code and both fixed:

- **The wall did not rebuild when the library changed.** `StaticWallView` keyed its
  build task on viewport size alone, so a PhotoKit insert, delete or metadata edit
  left stale assets on the wall. Now keyed on viewport size *and*
  `PhotoKitSource.reloadCount`, compared in O(1) — comparing the whole `MediaIndex`
  would have turned every body evaluation into a library-sized operation.
- **Thumbnails could be requested before the probed bucket size was final.**
  `source.start()` publishes `.ready` before `probeWallSize` runs, so wall requests
  could be issued and cached at the default size and then be inconsistent with the
  adopted one — breaking the architecture's rule that a bucket is a *single frozen
  request descriptor*, which is also what `PHCachingImageManager` warming depends
  on. Library content now waits for the probe. Latent on this Mac, where the probe
  returns 352 = the default; a real bug on any Mac that probes differently.

---

## Still outstanding from Phase 0

- **The stable signing identity is still not created.** `Scripts/bundle.sh` falls
  back to ad-hoc signing, so the cdhash changes on every rebuild and macOS re-asks
  for Photos permission. This cost a measurement run during this phase: the
  headless run blocked on an unanswered TCC prompt and had to be restarted.
  `Scripts/make-signing-identity.sh` prints the two interactive steps.
- Consequently the plan's "TCC grant survives three rebuilds" criterion is still
  unverified.

## Not measured here

- **How the wall actually looks.** The static render exists to be looked at, and
  that needs a human at the window — `Scripts/bundle.sh` then open the app and pick
  **Wall** in the toolbar. The portrait-dominance question in §1 should be settled
  by eye, not by argument.
- **Frame cost.** There are no frames yet. `CADisplayLink`, the layer pool and the
  B1 animation benchmark all arrive with Phase 3.

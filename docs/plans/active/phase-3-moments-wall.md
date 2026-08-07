# Phase 3 — the Moments wall, alive

Created 2026-08-07. Decomposes Phase 3 of `~/.claude/plans/rustling-hugging-llama.md`
(§5.1, §5.4–§5.7). The architecture there is already approved and independently
reviewed; this document adds only the task breakdown, file ownership, and the
acceptance criteria that Phase 3 is measured against.

## Problem

Phase 2 proved the packing math and rendered it standing still. The wall does not
move, does not react to the cursor, and shows the same 63 photographs forever
because `RotationDeck.next` is called once at build time and never again.

## Goal

The torus drifts row by row, parts around the cursor, promotes a focal tile under
it, crystallises on first appearance, and rotates its contents through the whole
library — at 60fps, with Reduce Motion and VoiceOver honoured.

## Non-goals — explicitly Phase 4 and later

- **Click-to-pan and the camera.** §5.4 step 2 springs a camera toward a pan
  target; that target only ever changes on click, which is Phase 4. Phase 3 has no
  camera term at all. Phase 4 adds one subtraction to the position math.
- **Detail overlay, prev/next, video playback.** Phase 4.
- **The `detail` thumbnail bucket.** Phase 4 sizes it from the real screen.
- **`GalleryGrid`.** Phase 5. The existing grid stays exactly as it is.

## Assumptions carried in

1. **Proportional bucket weighting is kept.** `docs/phase-2-findings.md` §1
   recommends it and the eye judgement it asked for has not been made. Reversing it
   is a change to `RotationDeck.bucketWeights`, one function, no rework of anything
   in this plan — so it is not worth blocking on.
2. The 352px wall bucket and its frozen request descriptor are unchanged.
3. Two prominence tiers, not three.

## Current behaviour this replaces

`StaticWallView` builds a `WallPlan` in a `.task(id:)` and renders it as a `ZStack`
of SwiftUI `ThumbnailTile`s. **It is deleted by this phase.** `WallPlan` — the
layout-plus-deck resolution — survives and moves into its own file, because the
renderer needs exactly that and nothing else.

Deleting rather than keeping a static mode: **Reduce Motion already produces a
still wall**, so the eye-check the static view existed for stays available through
a path that has to work anyway.

---

## Tasks

### T1 — `GravityField` and visibility culling (pure, `MosaicCore`)

Owns: `Sources/MosaicCore/GravityField.swift` (new),
`Sources/MosaicCore/WallLayout.swift` (extend),
`Tests/MosaicTests/GravityFieldTests.swift` (new),
`Tests/MosaicTests/WallLayoutTests.swift` (extend).

1. **Displacement.** Exactly the corrected function from §5.5:
   ```
   r_eff   = hypot(halfWidth, halfHeight)
   c_eff   = coreRadius + r_eff
   t       = clamp(dist / R, 0, 1)
   newDist = dist + c_eff · (1 − t)²
   dir     = dist > ε ? d/dist : stableFallback(cellIndex)
   target  = cursor + dir · newDist
   ```
   `stableFallback` is hash-derived from the cell index — deterministic, so a cell
   sitting exactly under the cursor picks one direction and holds it instead of
   jittering between frames.
2. **Monotonicity precondition.** `R ≥ 2·(coreRadius + max r_eff)` asserted where
   the field is constructed, not per-frame.
3. **Spring integrator.** One critically-damped-ish spring step,
   `(position, velocity, target, dt) -> (position, velocity)`. Used by
   displacement, focal scale and radius stages alike — one function, three callers.
4. **Focal selection with hysteresis.** Nearest cell centre within `R`; a
   challenger must beat the incumbent's distance by ~15% to take over. Pure:
   `(candidates, incumbent, cursor, R) -> cellIndex?`.
5. **Visible-cell culling.** On `WallLayout`: given a viewport, a per-row phase and
   the period, return the visible cells per row. Binary search over the row's cell
   x-ranges, accounting for the wrap seam.
6. **Full-wrap detection.** The predicate that answers *"has this cell passed
   completely off-screen since the last frame?"* — this is the only legal moment to
   call `RotationDeck.next`, and getting it wrong swaps a photograph in front of the
   user. Pure and directly testable.

Radius stages: idle 180pt → hover 320pt → detail 520pt. Drift 3–15 px/sec,
alternating sign by row index.

**Acceptance criteria**
- A1. **The invariant holds:** over a swept grid of cursor positions and cell sizes,
  no non-focal cell *rectangle* intersects the disc of radius `coreRadius` around
  the cursor. Property-style test, not a spot check.
- A2. Displacement is monotonic in `dist` for every `R` satisfying the precondition,
  and the precondition itself fails loudly when violated.
- A3. A cell exactly at the cursor (`dist == 0`) produces a finite, deterministic
  target — same input, same direction, every run.
- A4. Displacement is zero at `dist ≥ R`, so the field has compact support and
  distant rows are untouched.
- A5. Focal selection does not oscillate: a challenger inside the 15% band leaves
  the incumbent in place; one outside it takes over.
- A6. Culling returns exactly the cells whose frames intersect the viewport, for
  phases at, either side of, and far beyond the wrap seam. Cross-checked against a
  brute-force scan over all cells.
- A7. Full-wrap detection fires exactly once per cell per period, and never while
  any part of the cell is on screen.

### T2 — `WallRenderer` (`CALayer` pool + `CADisplayLink`)

Owns: `Sources/Mosaic/Wall/WallRenderer.swift` (new),
`Sources/Mosaic/Wall/WallPlan.swift` (moved out of `StaticWallView.swift`).

1. Layer pool bounded by the §5.1 formula, recomputed on resize and display change,
   with a hard ceiling that drops the outermost ring rather than allocating without
   bound.
2. **The deck is built once and held.** `docs/phase-2-findings.md` §2: 16.6 of 17.8 ms
   is the `O(library)` shuffle. Rebuild the layout on resize; never the deck.
3. Per-frame loop, in §5.4's order: row phase, cull, screen position, gravity spring
   per cell, focal with hysteresis, recycle, update transforms.
4. **Core Animation discipline.** Every per-frame mutation inside
   `CATransaction.begin()` / `setDisableActions(true)` / `commit()`. Only
   `transform`, `position`, `zPosition` change per frame. `bounds` and `contents`
   change only on layout change or media reassignment.
5. Thumbnails through the existing `ThumbnailService.deliveries(for:bucket:)` and
   the existing `SlotTable` / `ThumbnailArrival` from Phase 1 — reused, not
   reimplemented. Focal tile requests `.focal`; every other tile `.wall`.
6. Deck rotation on full wrap only, using T1's predicate.

   **Row phase must accumulate unbounded — never `phase mod period`.** T1's
   `visibleCells` represents wrapping as translated copies and says so; the
   consequence is not obvious. Reduce the phase modulo the period and a cell's
   frame jumps from the right edge back to the left in one frame, so
   `hasFullyExitedViewport` never sees `currentFrame.minX >= viewport.maxX`, no
   exit fires, the deck never advances, and **the wall silently stops rotating**
   — it keeps drifting and looks entirely correct while showing the same 63
   photographs forever. Identity for the predicate is therefore
   `(row, cellIndex, copy)`, not `(row, cellIndex)`: a cell with two copies on
   screen has two independent exit histories.
7. Crystallise: cells start at `scale 0` plus a small random offset, springing in
   staggered by distance from centre, ~700ms, once per first appearance.

**Acceptance criteria**
- B1. Sustained 60fps with the real 13.7k library on this machine — median frame
  time under 16.6ms, reported by the HUD over a 60-second idle drift.
- B2. Layer count stays at or below the derived bound through a full resize sweep
  from 800×600 to full screen.
- B3. The deck is constructed exactly once per library revision. Asserted with a
  counter surfaced in the headless run, not by inspection.
- B4. A recycled layer never paints a stale asset — `SlotTable` rejection is on the
  live path, evidenced by the existing tests plus a counter in the HUD.
- B5. Neither wrap seam is visible during 60 seconds of drift. Visual, on the
  screenshot the run produces.
- B6. No implicit animation fights a spring: no `CATransaction` scope omitted on any
  per-frame mutation.

### T3 — `MomentsWallView`, input, accessibility, Reduce Motion

Owns: `Sources/Mosaic/Wall/MomentsWallView.swift` (new),
`Sources/Mosaic/LibraryView.swift` (extend — swap the wall case),
`Sources/Mosaic/Diagnostics/MetricsHUD.swift` (extend),
`Sources/Mosaic/Wall/StaticWallView.swift` (**delete**).

1. `NSViewRepresentable` over the hosting `NSView`; tracking area for cursor
   position; `CADisplayLink` via `NSView.displayLink(target:selector:)`.
2. **Lifecycle:** the display link pauses on window occlusion, miniaturisation and
   app background, and re-derives layout and pool bound on resize and on a move
   between displays of different refresh rate.
3. **Accessibility:** the view is an `NSAccessibilityGroup` exposing one
   `NSAccessibilityElement` per *visible* cell, role `.image`, label from date and
   location. Frames refresh on **layout** change, never per animation frame.
   Folded into this file rather than its own — it is an extension on the hosting
   view, and a separate file would be a header with no boundary behind it.
4. **Keyboard:** arrows move the focal cell, Return opens detail (a no-op hook until
   Phase 4), Escape clears focal, Tab focuses the wall. Hit testing maps points to
   cells through the same displacement math as the renderer — one function, not a
   second copy of the geometry.
5. **Reduce Motion** (`NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`,
   observed live, not read once at launch): no drift, no crystallise, gravity
   disabled. Focal still tracks the cursor, because it is information rather than
   decoration.
6. HUD gains frame time, dropped frames and live layer count — the deferred item in
   `BACKLOG.md` that was waiting for exactly this `CADisplayLink`.

**Acceptance criteria**
- C1. VoiceOver reads the wall: cells are reachable, labelled with date/location,
  and the element count tracks the visible cell count.
- C2. Under Reduce Motion the wall is completely still — no drift, no crystallise,
  no gravity — and the focal tile still follows the cursor.
- C3. Toggling Reduce Motion while running takes effect without a relaunch.
- C4. Keyboard alone can move the focal cell across the wall and back.
- C5. The display link stops when the window is occluded — CPU at idle drops to
  approximately zero, evidenced by `sample` or Activity Monitor.
- C6. Hit testing agrees with what is drawn: the cell under the cursor is the cell
  the renderer displaced there, verified at several gravity radii.

---

## Ordering and concurrency

**T1 → T2+T3, sequential, one writer.** T2 consumes T1's field and culling; T3
consumes T2's renderer. No independent work, so no worktree split.

**Revised after T1 landed: T2 and T3 ship as one unit.** They were written as
separate tasks, and that was wrong. Every criterion that decides whether the
renderer is correct — B1's frame time, B2's layer bound, B5's seams — can only be
observed through a window, and the window is T3. Splitting them would hand a
renderer to an agent that cannot run it and defer all six B criteria to a later
task's verification, which is how unverified work gets called done. The file
ownership below is unchanged; only the delegation boundary moved.

## Risks

- **Frame budget.** 63 tiles × spring integration per frame is trivial arithmetic;
  the risk is Core Animation implicit animation and layout thrash, not the maths.
  B6 is the guard.
- **Gravity invariant vs. circumradius.** Using the circumradius over-pushes
  slightly compared to exact rectangle-circle separation. Deliberate, per §5.5:
  a guaranteed clearance that looks uniform beats an exact one that does not.
- **Reduce Motion is easy to half-implement.** Disabling drift but leaving
  crystallise, or reading the setting once at launch, both pass a casual look. C2
  and C3 exist because of that.
- **Deck rebuild creeping back in.** The single most likely regression, because the
  obvious place to build a deck is next to the layout, which *does* rebuild on
  resize. B3 is a counter rather than a code-review note for that reason.

## Verification

```sh
Scripts/test.sh          # T1: A1–A7 plus the existing 55
Scripts/bundle.sh
open build/Mosaic.app    # T2, T3: B1–B6, C1–C6 by hand and by HUD
```

Then `/codex:review --background --base main`. Adversarial review is **not** run
against this plan: the design it decomposes was already adversarially reviewed —
that review is what produced the §5.5 corrections this plan implements verbatim —
and Phase 3 adds no new architecture, no data migration and nothing irreversible.

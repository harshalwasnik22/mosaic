# Phase 4 — click a photo: the void opens, the actions appear

Captured 2026-08-07 from a session at the running wall. All six open questions
were **decided 2026-08-07** (delegated by the user); see "Decisions" below. The
scope is now fixed and the task list is buildable.

**Net effect of the decisions: this phase ships three actions, not six.**
Favourite, share and download. Bookmark is dropped, add-to-column defers to
Phase 7, delete stays in Phase 5.

Architecture this refines: `~/.claude/plans/rustling-hugging-llama.md` §5.5, §5.6.

## What was asked for

> When we click the photo the surrounding photos should move a bit further
> outside, giving the effect of moving away. Then it shows the options — favourite
> it, bookmark it or add it to a particular column, share, delete, download. And at
> the top of the photo, arrows to move to different photos.

## How it maps onto what already exists

Most of this is a third stage of machinery Phase 3 already built, not new
machinery.

| Asked for | Mechanism | State |
|---|---|---|
| Surrounding photos move further out | The gravity radius's **detail stage** | Field supports it; Phase 3 wired only idle and hover |
| Clicked photo stays put | `§5.6` — pan the camera, never the image | Not built. Phase 3 has no camera term at all |
| Arrows to move between photos | `§5.6` prev/next — featured layer pinned, contents cross-fade | Not built |
| Favourite / share / delete / download / add to album | New — see the action inventory | Not built |

The detail stage is the cheapest part: `hoverRadiusMultiple` becomes a third
value, and the existing spring carries it. The expensive part is the camera.

**The clicked photo must not move.** §5.6 is emphatic and it is the whole feel of
the thing: the camera pans so the focal cell's world centre lands at viewport
centre, and once open the pan is recomputed every frame — its row keeps drifting,
so **the wall slides behind a stationary image**. Prev/next keeps the featured
layer pinned and cross-fades its contents while the wall re-aligns behind it. No
modal, ever.

## Action inventory

These are not one feature. They differ in blast radius, and two of them reach
outside this phase.

| Action | API | Risk | Ships in Phase 4 |
|---|---|---|---|
| **Favourite** | `PHAsset.isFavorite` via `performChanges` | Low, reversible | **Yes.** Library already reads `isFavorite`; this makes it writable |
| **Share** | `NSSharingServicePicker` | Low | **Yes.** Native picker. Needs the full-size asset, so it may trigger an iCloud fetch |
| **Download** | `PHImageRequestOptions` + `isNetworkAccessAllowed`, `progressHandler` | Low, slow | **Yes**, and only shown when the asset is not already local |
| **Add to column** | `PHAssetCollectionChangeRequest` | Medium | **No — Phase 7 (Albums).** Decision 1 |
| **Bookmark** | — | — | **No — dropped.** Decision 2 |
| **Delete** | `PHPhotoLibrary.performChanges` + `deleteAssets` | **Destructive** | **No — Phase 5**, with deliberate multi-select. Decision 4 |

## Decisions — 2026-08-07

Each of these was an open question; each is now closed. Three of the six reduce
scope, which is why the phase got smaller rather than larger.

**1. A "column" is a Photos album, and Phase 4 ships nothing for it.**
Not even a disabled entry point. Phase 7 is Albums; `PHAssetCollection` is the
native model and already holds the answer. A Mosaic-only collection would pull
the deferred GRDB decision forward to store a grouping that duplicates one Photos
already maintains — a second source of truth for "which photos belong together",
which then has to be reconciled forever. An entry point with nothing behind it is
scaffolding for later, and later can scaffold for itself. **Add it in Phase 7,
when there is something to add to.**

**2. "Bookmark" is dropped. Favourite only.**
`PHAsset.isFavorite` already round-trips to Photos — the heart appears on the
user's phone, which is the behaviour people expect from a favourite. A second,
Mosaic-local flag needs storage, needs its own vocabulary in the UI, and no one
has been able to state what it would mean that favourite does not. If a real
need surfaces later — "shortlist these for printing" — that is a *collection*,
which is decision 1's album, not a second boolean.

**3. "Download" means materialise the iCloud original on this Mac.**
Not export-a-copy. The library runs Optimize Mac Storage, so for a large share of
13,664 assets the local file is a proxy; the HUD's `needs iCloud` counter exists
precisely because this is the common case. Exporting a copy is already covered by
**Share** — `NSSharingServicePicker` gives Save to Files and drag-out for free.
So download does the thing nothing else does.
Implementation: `PHImageRequestOptions` with `isNetworkAccessAllowed = true` and a
`progressHandler` for the progress affordance.
**Show the button only when the asset is not already local**, or it is a no-op on
most photos.

**4. Delete stays in Phase 5. It is not in this phase.**
This is the one decision that drops something explicitly asked for, so the
reasoning is on the record. It is the only action here that can lose data; the
architecture already assigns it to Phase 5 *alongside deliberate multi-select*;
and one click from every photo on the front page is a materially different risk
posture from deleting things you selected on purpose. Photos' own Recently
Deleted gives a 30-day grace period, so the blast radius is survivable — but
survivable is an argument for it being recoverable, not for it belonging on the
front page. The cost of being wrong is asymmetric, so it defers.
*To override:* say so, and it becomes a T6 that reuses the same action bar.

**5. Arrows sit at the viewport margins, vertically centred — the lightbox
convention.** Not at the top. §5.6 has already allocated the space above the
image to the title and below to the CTAs, and the sides *adjacent* to the image
to stacked share icons. The outer edges of the overlay are the one region still
free, and far-left/far-right is what every photo viewer does, so it needs no
teaching. Overlaying the image itself is ruled out by the phase's own premise
that the image is the one thing that never moves and is never occluded.
**Also rebind:** Phase 3 wired left/right arrow keys to `moveFocal`. While detail
is open they must mean prev/next.

**6. Yes, the wall keeps drifting behind the open detail.** §5.6 is right that
this is the point, and the camera already works this way. But whether it reads as
alive or as distracting is a runtime observation, not an argument — so it moves
to the Phase 4 manual-verification list rather than being settled here.
Under Reduce Motion §5.7 already specifies a cross-fade instead of a pan, so the
still case is covered.

## Tasks

Nothing is blocked now. T2 is the only hard one; do it first, because T3–T5 all
sit on top of it and a wrong camera invalidates their layout.

- **T1 — detail radius stage.** **Do not use §5.5's literal 520pt.** Those literals
  predate Phase 2 measuring what a tile actually is: the monotonicity precondition
  `R ≥ 2·(coreRadius + max r_eff)` puts the floor near 300pt, so the plan's
  180/320 both sat *under* it, both clamped to the floor, and the hover stage
  silently did nothing until Phase 3 replaced them with a *ratio* off the measured
  floor (`WallRenderer.hoverRadiusMultiple = 2.4`). The detail stage must be a
  third multiple in the same style, set by eye against the moving wall. Small.
- **T2 — the camera.** Pan term in the position math, recomputed every frame so
  the focal stays centred while its row drifts. **The one genuinely hard task.**
  Touches Phase 3's frame loop; see the unbounded-row-phase constraint below.
  **Design settled and partly built — see "T2 handoff" below.**
- **T3 — detail chrome.** Favourite / share / download, plus prev-next arrows at
  the viewport margins (decision 5). Title above, location-date and CTAs below,
  share icons stacked either side, per §5.6. Depends on T2 for the pinned frame.
- **T4 — prev/next.** Featured layer pinned, contents cross-fade, wall re-aligns
  behind. Arrow keys rebind to prev/next while detail is open (decision 5).
  Depends on T2.
- **T5 — video playback** via `requestPlayerItem(forVideo:options:)`. 2,229 of the
  13,664 assets are video, so this is not an edge case.
- **T6 — the `detail` thumbnail bucket.** Deferred out of Phase 1 rather than
  guessed at; size it from the real screen. T3 needs it or the pinned image is
  upscaled from the wall bucket.

## T2 — the camera. **Done, 2026-08-07. Not yet observed at the window.**

67 tests pass (`Scripts/test.sh`), `Scripts/bundle.sh` builds and signs. The four
decisions below are load-bearing — each was chosen against a specific failure, so
treat them as constraints on any later change rather than as history.

### The four design decisions

1. **The pan is a separate screen-space term, never folded into `rowPhases`.**
   Folding it in would move cells in *layout* space, and
   `WallLayout.hasFullyExitedViewport` would stop seeing the wrap crossings that
   advance the rotation deck.
2. **`pan = progress · (viewportCentre − focalCentre)`, recomputed every frame —
   the progress springs, the pan does not.** This is what makes the open image
   *pixel-still*. A spring chasing the drifting focal cell directly would trail it
   by its own lag forever, and "the clicked photo does not move" is the phase's
   whole premise. `WallCamera.pan` in `MosaicCore` holds this, with tests.
3. **`visibleCandidates()` queries the layout through the camera** — window
   shifted by `−pan`, returned frames shifted by `+pan`. The tempting shortcut is
   a transform on `rootLayer`; it fails, because the candidate window would stay
   centred on the un-panned viewport and the wall's leading edge would come up
   empty. Widening the window instead is not an option either: the pan reaches
   ~half a viewport, and the layer pool is already against its 256 ceiling.
4. **The camera anchors on a `CellCopyID`, not a logical cell.** That is what
   makes §5.6's "wrapped-shortest delta" fall out for free — the copy identity
   already names the nearest instance, so no wrap arithmetic is needed.

### What shipped

- `Sources/MosaicCore/WallCamera.swift` — the pure pan function, with the clamping
  that stops spring overshoot sailing the photo past centre.
  `Tests/MosaicTests/WallCameraTests.swift` covers it.
- `WallRenderer`: camera state, `advanceCamera(deltaTime:)`, `unpannedCentre(of:)`,
  pan applied in `visibleCandidates()`, `openFocusedDetail()` / `closeDetail()` /
  `isDetailOpen`, click-opens-detail, arrows retarget an open detail, the camera
  cleared on `rebuildLayout()`, and deck rotation suppressed while the camera is
  engaged.
- `MomentsWallView`: Escape closes detail before it clears focal.

### Two defects found during the work, both fixed

- **Deck rotation had to be suppressed while the camera moves.** The pan ramp
  sweeps many cells across the viewport edge inside ~300 ms, which fires the exit
  predicate en masse and re-deals the wall *behind the open photograph*.
  `rotateDeckForExitedCopies` now still maintains `previousFrames` — that is what
  stops the first frame after close from comparing against a stale rectangle and
  rotating spuriously — but skips `deck.next(...)` unless the camera has settled.
- **A mouse move stole focal from the opened photo.** `setCursor` cleared
  `suppressesCursorFocal` on any movement, so the first nudge after opening detail
  handed focal to whatever the cursor was over: the opened photo sprang from
  `focalScale` back to 1 and dropped its `zPosition` behind its neighbours, while
  the camera went on holding it at centre. Fixed with one guard in `setCursor`,
  which is the single function all three mouse handlers route through.

### Evidence

- `Scripts/test.sh` — **67 tests in 13 suites pass** (63 before, plus 4 camera).
- `Scripts/bundle.sh` — builds and signs with the stable identity.
- `rowPhases` semantics unchanged; the phase is still unbounded and the camera is
  a separate term.
- Reduce Motion sets `detailProgress` straight to target, so it cuts rather than
  pans, per §5.7.

**Observed at the window 2026-08-07 and good:** the clicked photo holds still
while the wall slides behind it, the drifting wall behind an open detail reads as
alive rather than distracting (decision 6 confirmed), Reduce Motion cuts instead
of panning, and Return / Escape / arrows all behave. T2 is done in the sense that
matters, not only in the sense that compiles.

## Manual verification — Phase 4

Phase 3 proved this list is where the real defects surface, so it was written
before the code rather than after.

**Passed 2026-08-07 (everything T2 can be judged on):**

1. ✅ **The clicked photo does not move.** Lands at centre, then holds still while
   the wall slides behind it. The whole feel of the phase.
3. ✅ **Decision 6 — the drifting wall behind an open detail** reads as alive, not
   distracting. Confirmed by eye; the fallback of slowing the drift is not needed.
6. ✅ **Reduce Motion** cuts to the centred layout instead of panning (§5.7).
7. ✅ **Keyboard**: Return opens, Escape closes, arrows move between photos while
   open and move the focal cell when closed.

**Still to check, once the tasks that own them land:**

2. **Prev/next does not move the image either** — contents cross-fade in place.
   Needs T4; today the arrows re-aim the camera, which moves the image.
4. **Download appears only on non-local assets**, shows progress, resolves when
   the fetch completes. Needs T3.
5. **Favourite round-trips.** Toggle it, confirm the heart appears in Photos.
   Needs T3.
8. **Every action reachable and labelled** for VoiceOver. Needs T3.

## Constraints carried from Phase 3

- **Row phase stays unbounded.** The camera adds a *separate* pan term; it must not
  be folded into the phase, or the exit predicate stops firing and the deck stops
  advancing. See `docs/plans/completed/phase-3-moments-wall.md` T2 item 6.
- **Hit testing reads the slot's current spring position**, not its target. Any new
  interactive region must do the same or it will disagree with the screen while
  anything is still moving.
- The `detail` thumbnail bucket is still unbuilt and should be sized from the real
  screen — it was deliberately left out of Phase 1 rather than guessed at.
- Accessibility: every action needs a keyboard path and a label. Phase 3's wall is
  already an accessibility group with per-cell elements; the detail chrome joins it
  rather than replacing it.

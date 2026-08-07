# Phase 4 — click a photo: the void opens, the actions appear

Captured 2026-08-07 from a session at the running wall. **Requirements are
recorded; the design is not approved for implementation.** The open questions at
the bottom change what gets built and should be answered first.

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

| Action | API | Risk | Notes |
|---|---|---|---|
| **Favourite** | `PHAsset.isFavorite` via `performChanges` | Low, reversible | Library already reads `isFavorite`; this makes it writable |
| **Share** | `NSSharingServicePicker` | Low | Native picker. Needs the full-size asset, so it may trigger an iCloud download |
| **Download** | `PHAssetResourceManager` / `requestContentEditingInput` | Low, slow | "Download" is ambiguous — see open questions |
| **Add to column** | `PHAssetCollectionChangeRequest` | Medium | "Column" needs defining. If it means a Photos album, **this is Phase 7's territory** |
| **Bookmark** | — | — | Unclear whether this is distinct from favourite or from add-to-column |
| **Delete** | `PHPhotoLibrary.performChanges` + `deleteAssets` | **Destructive** | macOS shows its own confirmation. Phase 5 owns delete; doing it here means doing it twice or pulling it forward |

**Delete is the one to be careful with.** It is irreversible from the app's point
of view, it is the only action here that can lose the user's data, and the plan
already assigns it to Phase 5 alongside multi-select. Putting a delete button one
click from every photo on the front page is a different risk posture than deleting
from a grid where you have deliberately selected things. Worth deciding
deliberately rather than by default.

## Open questions — answer before building

1. **What is a "column"?** A Photos album (then it is Phase 7 and this phase only
   adds the entry point), or a Mosaic-only collection that never touches the
   Photos library (then it needs storage, and the deferred GRDB decision comes
   forward)?
2. **Is "bookmark" distinct from "favourite"?** If both exist, what does each
   mean, and does bookmark sync to Photos or stay local?
3. **What does "download" mean?** Pull an iCloud-only asset to local storage, or
   export a copy to `~/Downloads`? Different APIs, different feedback.
4. **Should delete be here at all,** or stay in Phase 5's grid where selection is
   deliberate?
5. **Arrows at the top of the photo** — the architecture puts the *title* above the
   image and CTAs below. Do the arrows displace the title, overlay the image's top
   edge, or sit outside the frame entirely?
6. **Does the wall keep drifting while detail is open?** §5.6 says yes and that it
   is the point. Confirm that reads as intended rather than distracting.

## Tasks — provisional, pending the answers above

- **T1 — detail radius stage.** Third multiple on the measured floor; spring
  carries it. Verify the monotonicity precondition still holds at the larger
  radius. Small.
- **T2 — the camera.** Pan term in the position math, wrapped-shortest delta to
  the focal cell, recomputed every frame so the focal stays centred while its row
  drifts. **The one genuinely hard task**, and the one that touches Phase 3's
  frame loop.
- **T3 — detail chrome.** Actions and arrows, laid out around the pinned image.
  Blocked on questions 1–5.
- **T4 — prev/next.** Featured layer pinned, contents cross-fade, wall re-aligns
  behind. Depends on T2.
- **T5 — video playback** via `requestPlayerItem(forVideo:options:)`. Already in
  the architecture for this phase; 2,229 of the 13,664 assets are video, so this
  is not an edge case.

## Constraints carried from Phase 3

- **Row phase stays unbounded.** The camera adds a *separate* pan term; it must not
  be folded into the phase, or the exit predicate stops firing and the deck stops
  advancing. See `docs/plans/active/phase-3-moments-wall.md` T2 item 6.
- **Hit testing reads the slot's current spring position**, not its target. Any new
  interactive region must do the same or it will disagree with the screen while
  anything is still moving.
- The `detail` thumbnail bucket is still unbuilt and should be sized from the real
  screen — it was deliberately left out of Phase 1 rather than guessed at.
- Accessibility: every action needs a keyboard path and a label. Phase 3's wall is
  already an accessibility group with per-cell elements; the detail chrome joins it
  rather than replacing it.

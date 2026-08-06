# Phase 1 — measurements against the live library

Measured 2026-08-06 on this machine. macOS 26.5, Swift 6.3.3, Command Line Tools
only. Library: **13,664 assets**, iCloud Photos with Optimize Mac Storage on.

Reproduce with:

```sh
Scripts/bundle.sh
open -n -W -a "$PWD/build/Mosaic.app" \
  --env MOSAIC_EXIT_AFTER_LOAD=1 --env MOSAIC_SPIKE_LOG=/tmp/mosaic-phase1.log
```

| | |
|---|---|
| assets | 13,664 |
| core-tier build (off main) | 443–500 ms |
| probed wall bucket | **352 px** |
| videos | 2,229 |
| favourites | 644 |
| resident after load + warm | ~200 MB |

---

## 1. The probe independently reproduced the Phase 0 threshold

`ThumbnailService.probeWallSize` walks down `[1024, 768, 512, 448, 384, 352, …]`
and adopts the largest size every sampled asset satisfies **without network
access**. Against an 8-asset spread it landed on **352px** — the same value Phase 0
found by hand with a 45-asset sweep.

That is the result worth having: the number is no longer a constant anyone has to
remember to re-measure. On a Mac with more local data the probe will pick a sharper
bucket on its own.

## 2. The capture heuristic does not discriminate — but its *reason* does

This is the Phase 1 equivalent of Phase 0's bucket finding: a measurement that
changes a design decision before it is built.

| Verdict reason | Share |
|---|---|
| in your library, with location data | **73.1%** (9,985) |
| in your library, with a capture date | **26.2%** (3,585) |
| a screenshot | 0.7% (94) |
| synced or shared from elsewhere | 0% |
| no location or capture date | 0% |

`likelyCaptured` is therefore **true for 99.3% of the library**. The plan has the
wall render "media you took" as larger tiles and weights `likelyCaptured` assets
toward the larger aspect buckets — with a 99.3% yes rate that weighting is a no-op,
and every tile would be sized the same.

The cause is that `hasCreationDate` is very close to universal: essentially every
asset in a Photos library has one, so it votes yes for almost everything.

**Resolution, and it needs no new code.** `CaptureVerdict` already carries *why*,
and the reason splits the library 73/26 — which is a usable weighting. Phase 3
should weight tile size on `captureVerdict.reason`, not on the `isCaptured`
boolean:

```
userLibraryWithLocation  ->  eligible for the large buckets
userLibraryWithDate      ->  normal
screenshot / notUserLibrary / noCaptureMetadata -> small
```

Caveat to carry forward: GPS presence is a proxy, not a fact. It misses photos
taken indoors or with Location Services off, and it will keep missing them until
the Phase 6 enrichment tier can refine the score. The plan's per-asset user
override matters more than it first appeared.

## 3. Core-tier build cost

~450–500 ms for 13,664 assets, on a background task — about 33 µs per asset, all of
it `PHAsset` property reads with no decode.

Extrapolated to 100k that is ~3.4 s, which is too slow to sit in front of a first
paint. Two mitigations already available, neither needed yet: build the index
incrementally and show the wall as soon as the first screenful exists, or switch
the change-observer path from a full rebuild to `PHFetchResultChangeDetails`
deltas. Revisit when there is a library that large to test against.

## 4. Memory

~200 MB resident after the full index plus a 120-asset warm — comfortably inside
the 600 MB ceiling, with the 256 MB thumbnail cap not yet under pressure. This is
the floor to compare Phase 3 against, not a result in itself: the layer pool and a
full wall of live thumbnails are not in this number.

---

## Still outstanding from Phase 0

- **The stable signing identity is still not created.** `security find-identity`
  reports 0 valid identities, so `Scripts/bundle.sh` falls back to ad-hoc signing
  and macOS re-asks for Photos permission after every rebuild. The two remaining
  steps need interactive authorisation — `Scripts/make-signing-identity.sh` prints
  them.
- Consequently the plan's "TCC grant survives three rebuilds" criterion is still
  unverified.

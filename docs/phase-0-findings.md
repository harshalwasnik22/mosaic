# Phase 0 spike — findings

Measured on this machine, 2026-08-06. macOS 26.5, Swift 6.3.3, Command Line Tools
only (no Xcode). Library: **13,664 assets**, iCloud Photos with Optimize Mac
Storage evidently on.

Reproduce with:

```sh
Scripts/bundle.sh
open -n -W -a "$PWD/build/Mosaic.app" \
  --env MOSAIC_SPIKE_EXIT=1 --env MOSAIC_SPIKE_LOG=/tmp/spike.log
```

---

## 1. The finding that changes the design: local availability is size-gated

At the wall bucket the plan specified (768px), **~76–80% of the library cannot
produce an image without network access** — `PHPhotosErrorNetworkAccessRequired`
(3164). Three independent samples agreed: 77% (n=300), 79.5% (n=200), 75.8%
(n=120), sampled evenly across all 13,664 assets rather than from the head.

But the ceiling is a **hard threshold, not a gradient**:

| Requested size | Locally satisfiable |
|---|---|
| 768px | ~22% |
| 512px | 0% of the cloud-backed set |
| 384px | 0% of the cloud-backed set |
| **352px** | **100%** (45/45) |

384px failed and 352px succeeded for *every* asset tested. That sharpness points
at a fixed PhotoKit policy constant rather than anything derived from the
individual asset.

### The delivered image is much larger than the request

`targetSize` is an upper bound on what is asked for, not a description of what
arrives. Requesting 352px returned:

```
360x480 (13x)   360x640 (9x)   310x552 (8x)   552x310 (3x)   480x360 (2x)
max dimension: min 480px, median 552px, max 798px
```

So a 352px request yields a **median 552px** image. On a 2x display that is sharp
to roughly **276pt on the long side**, and ≥240pt for essentially every asset.

### The smaller bucket is also ~25x faster to decode

Confirmed on a 120-asset sample at the chosen bucket: **100% locally renderable**,
and decode latency collapses.

| Bucket | Local coverage | p50 | p95 | max |
|---|---|---|---|---|
| 768px | 22–27% | 11ms | 107ms | 107ms |
| **352px** | **100%** | **1ms** | **4ms** | **7ms** |

This matters more than availability. At 60fps the frame budget is 16.6ms, so a
107ms p95 decode is ~7 dropped frames — on a wall that is always in motion, that
is visible stutter. At 4ms p95 a decode fits inside a frame with room to spare.
The bucket change fixes a rendering problem that had not yet been diagnosed.

### Consequence: bucket sizes

| Bucket | Request | Network | Coverage |
|---|---|---|---|
| instant | degraded delivery (~64px) | off | 100%, arrives at **0ms** |
| **wall** | **352px** | **off** | **100% local** |
| focal | 1024px | **on** | one tile, under the cursor |
| detail | screen-size | **on** | one asset, user-initiated |

The drifting wall still never blocks on the network. Resolution is spent where
attention is.

**Do not hardcode 352.** The threshold plausibly depends on the Optimize Storage
policy and could differ on another Mac or if the setting changes. The app should
**probe at startup** — walk a short descending ladder against a few assets and
adopt the largest bucket that resolves locally. The probe is cheap (tens of ms)
and turns a brittle constant into a measured one.

### Tile sizing follows from this

~240pt sharp long side means a ~55-tile wall is fine on a laptop display
(3:2 tile ≈ 229x152pt at 1728x1117), but tiles on a large external display would
exceed it. **Hold tile size roughly constant and let the tile count grow with
viewport area** rather than scaling tiles up — which the derived layer-pool bound
in the plan already does.

### The instant placeholder is better than assumed

The degraded delivery is a real image at 37x64 / 48x64 / 64x37, at **0ms**. The
plan assumed a neutral rectangle until a first decode, with dominant colour
persisted afterwards. In practice there is always an instant thumbnail to paint,
so crystallise-on-load has real content immediately; neutral/dominant-colour
becomes a fallback, not the primary path.

---

## 2. HEIC is not the problem the old project feared

Where data is local, decode is fast: **p50 10–12ms, p95 99–135ms, max 180ms**.
HEIC, video and screenshots all resolved normally. The failure that first looked
like a HEIC problem was error 3164 — a storage-tier issue, not a codec one. The
old project's unvalidated-HEIC risk can be closed.

## 3. TCC attributes permission to the *responsible process*

Launching the binary directly — `build/Mosaic.app/Contents/MacOS/Mosaic` — makes
TCC attribute the Photos request to the **terminal**, not the app bundle. It does
not fail loudly: `requestAuthorization` returns `denied` in milliseconds with no
dialog ever shown. Two runs were lost to this.

**Every Photos-touching run must go through LaunchServices:**

```sh
open -n -W -a "$PWD/build/Mosaic.app" --env KEY=VALUE --stdout <path>
```

This applies to the B5 benchmark and any future headless verification. Because
`open` discards stdout, `SpikeLog` mirrors to `MOSAIC_SPIKE_LOG`.

## 4. `.limited` authorization

Not reached on this machine (granted `.authorized` directly).
`PHPhotoLibrary.presentLimitedLibraryPicker(from:)` takes a `UIViewController`
and has **no AppKit overload**, so if `.limited` is ever reached there is no
supported in-app way to revise the selection. Degraded state: show a notice
deep-linking to System Settings → Privacy → Photos.

## 5. Slot identity works against the live API

The recycled-layer check passed against real PhotoKit, and the control case
(a still-current token) was accepted — so the check is not vacuously passing.
Opportunistic delivery **was confirmed to fire twice** (degraded then final) for
every asset measured, so handlers must be idempotent.

---

## Toolchain gotchas

- **XCTest does not exist here.** It ships with Xcode, not the CLT. Tests use
  swift-testing (`import Testing`).
- swift-testing's framework and its `lib_TestingInterop.dylib` live in **two
  different directories**, neither on the default search path. Putting them in
  `Package.swift` as `.unsafeFlags` compiles but makes SwiftPM **silently run zero
  tests while reporting "Build complete"** — a false green. They must be passed on
  the command line: use `Scripts/test.sh`.
- **OpenSSL 3 PKCS#12 is unreadable by Apple's Security framework**, failing with
  the misleading "MAC verification failed ... (wrong password?)". Force
  `-certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1` and a non-empty
  passphrase.

## Outstanding

- **Stable signing identity is not finished.** The certificate imports, but is
  `CSSMERR_TP_NOT_TRUSTED` and `codesign` fails with `errSecInternalComponent`.
  The two remaining steps need interactive authorisation — see
  `Scripts/make-signing-identity.sh`, which prints them.
- The Photos grant *did* survive one ad-hoc rebuild, which is weaker evidence than
  the plan's "survives three rebuilds" criterion. **Not yet verified.**

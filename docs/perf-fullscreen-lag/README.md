# Investigation: full-screen toggle lag in the iOS player (unresolved)

Status on 2026-11-27: **not fixed.** Hector still sees the lag on device after
every change listed below. Everything here is uncommitted in the working tree
(`main`). The evidence files sit next to this README.

## The symptom

- **What lags:** in the expanded Now Playing player, tapping empty space toggles "full-screen mode"
  (`PlayerStageModel.toggleFullScreen()`, which animates `controlsMinimized`).
  The show/hide animation stutters.
- **When it lags:** only on the first one or two toggles after a track starts playing,
  for each newly played track. After that, toggling the same track is smooth. Skipping
  around and coming back to an already-played track is smooth too.
- **Video tracks are the smoothest.** Hector saw this twice: on "Zealots of Stockholm",
  the toggle was smooth even on first play.
- **Device:** iPhone 15 (iPhone15,4), 60 Hz, iOS 27.2.1, Debug build installed from Xcode.
- **Hector's screen recording:** `user-recording-IMG_6995.mov`.
  - Each toggle is about 17 frames (0.28 s) at 60 fps.
  - 1–3 frames are dropped per toggle, at consistent points mid-animation.

## What the data says

### 1. In-app diagnostics (PERF-PROBE, 3 device runs: `device-log-*.log`)

The diagnostics (described below) log a frame monitor per toggle, plus a timeline of app events.

- **The main thread is clean during toggles.**
  - Almost every toggle window reports `hitches 0, dropped≈0, worst 16.6ms`.
  - The few main-thread hitches are 35–65 ms, and sit next to track changes.
  - So the stutter Hector sees is **not our main thread blocking**. It's on the render-server / GPU side.
- **CPU pattern.**
  - The first 1–2 toggles after each track change run at 85–125% process CPU.
  - Every later toggle runs at about 30–40% (main thread about 25%, SwiftUI AsyncRenderer about 6%).
- **Per-thread breakdown (log 2 and log 3).**
  - The extra CPU is mostly an unnamed GCD worker at **mach priority 4**, which is background QoS. It runs at 40–73%.
  - Workers at priorities 31 and 37 add another 15–35%.
  - It peaks in the second toggle window, about 0.5–1 s after the first toggle.
  - **Caveat:** the same priority-4 spike also appears on the video track, which felt smooth.
    It may not be what Hector perceives. **Its identity is still unknown.**
- **Ruled out by measurement:**
  - Colour-palette extraction runs off-main, at 40–50 ms.
  - Mesh-wash rendering, now cached as an image, takes 0–1 ms.
  - Audio load and engine start take 1–83 ms, once per track.
  - The video first-frame grab (`poster`) only applies to video neighbours.
  - The feed-page fallback (blurred cover) never fired; every page drew its wash.

### 2. Instruments "Animation Hitches" (46 s trace, `instruments-hitches.txt`)

- **Recording.** With `xctrace`, using `--all-processes`, over USB.
  - The full trace is 1.2 GB and wasn't copied into the repo: `/private/tmp/claude-501/-Users-hector-Development-vols-ios/1aebdd78-ebff-4d4f-a528-b1cb3db32375/scratchpad/trace/hitches2.trace`.
  - That path is a scratchpad and may be cleaned up. Re-record if it's gone.
- **The hitches attributed to Volspire are of three kinds:**
  - **"Potentially expensive app update(s)":** the most common. This is the CA commit, meaning
    too much layer-tree change for one frame. Typically one frame, sometimes 50–66 ms.
  - **"Potentially expensive render, 50–58 offscreen passes":** the strongest signal.
    50+ offscreen passes per frame is very high.
  - **"Potentially expensive GPU work".**
- **Timing.** They cluster at 6–11 s (the first toggles) and thin out after about 13 s.
- **Our os_signposts didn't appear** in the exported `os-signpost` table, so the hitches
  can't be lined up exactly with our toggle marks. To get them, record with a template
  that includes "Points of Interest" / os_signpost for subsystem `com.volspire.perf`.

## What was changed (all uncommitted, none fixed it)

| Change | Where | Rationale | Still in? |
|---|---|---|---|
| Transport buttons (`PlayerButtons`) stay mounted and fold to 0 height + fade, instead of `if !minimized` insert/remove | `PlayerControls/PlayerControls.swift` (`transportStack`) | Avoid rebuilding the row mid-animation | yes (harmless) |
| `playerOverlayShadow` weight changes no longer animate (`.animation(nil) { $0.shadow… }`) | `PlayerOverlayShadow.swift` | Stop tweening 2 blurred shadows per element every frame | yes |
| Neighbour read-ahead: the current track's poster loads immediately; neighbours' posters and palettes wait 1.2 s, then load serially at `.utility` (`neighborWarmup`, `loadVideoPoster`, `loadPalette`) | `PlayerController.swift` (`preloadNeighbors`) | Less work competing with the first toggles | yes. Side effect: a very fast swipe may briefly show the cover instead of the first frame or wash |
| Mesh wash drawn as a cached 48×48 image (`MeshWashCache`) instead of a live `MeshGradient`, warmed in `store(_:for:)` | `NowPlayingBackground.swift`, `PlayerController.swift` | Suspected background mesh rasterization. **Disproved** (renders in 0–1 ms; the spike remains) | yes (cheap anyway) |
| Expanded background: the full-screen `.thickMaterial` under the (opaque) wash replaced by `Color.black` | `NowPlayingBackground.swift` | An invisible full-screen backdrop blur re-rendered every frame | yes |
| App under the player stops drawing while the open player covers the screen: `PlayerController.coversScreen`, set by `CoverageReporter` (expanded for 600 ms and not being dragged), and `RootTabView().opacity(coversScreen ? 0 : 1)` | `ExpandableNowPlaying.swift`, `PlayerController.swift`, `Root/OverlaidRootView.swift` | Glass tab bar, shadows and materials underneath were composited every frame | yes. Checked in the simulator: the pull-down reveals the app on the first frame |

Judgement call for the next person: the shadow, material and cover changes are reasonable
on their own. Only `neighborWarmup` (delayed read-ahead) has a visible trade-off; revert it
if fast feed swipes look worse.

## Temporary diagnostics: PERF-PROBE (remove when done)

- **What it is:** `SharedUtilities/Sources/SharedUtilities/PerfProbe.swift`. It runs in Debug only; in Release it needs env `QA_PERF`.
- **What it records:**
  - A `CADisplayLink` frame monitor that logs `‼︎ HITCH`.
  - `window(name)` one-second summaries: frames, hitches, worst frame, process CPU, and the top 5 threads by CPU, named or labelled by mach priority.
  - `mark` / `begin` / `end` timeline events, also emitted as os_signposts.
- **Where it writes:**
  - Documents/perf.log on the device. The previous launch's log is kept as perf-previous.log.
  - The Xcode console, as lines prefixed `PERF`.
- **Hooks, all tagged `PERF-PROBE`:**
  - `VolspireApp.init` calls `start()`.
  - `PlayerStageModel.toggleFullScreen` opens a window.
  - `PlayerController`: track.change, video.ready, and the palette and poster spans, plus neighbors.warmup.
  - `URLAudioPlayer`: audio.play, download, load, engineStart, video.setup, extractAudio and firstTick.
  - `RegularNowPlaying`: feedPage wash and fallback marks.
  - `NowPlayingBackground`: the meshWash.render span.
- **To remove:** `grep -rn "PERF-PROBE" VolspireCore Player SharedUtilities`. Delete those lines (some are
  2–3 line blocks), then delete `PerfProbe.swift`. In `MeshWashCache.render` the span lines are tagged, so keep the
  rest of that function.

### Getting data off the phone

```bash
DEV=00008120-000A29C93CC3601E   # Hector's iPhone 15 ("da iphone")
# Build + install Debug:
xcodebuild -project Volspire.xcodeproj -scheme Volspire -configuration Debug \
  -destination "id=$DEV" -derivedDataPath /tmp/devbuild -allowProvisioningUpdates build
xcrun devicectl device install app --device $DEV /tmp/devbuild/Build/Products/Debug-iphoneos/Volspire.app
# Pull the in-app log:
xcrun devicectl device copy from --device $DEV --domain-type appDataContainer \
  --domain-identifier com.volspire.app --source Documents/perf.log --destination ./perf.log
# Instruments (USB cable! over Wi-Fi it dropped after 1.3 s). --attach by name/pid failed; --all-processes works:
xcrun xctrace record --template "Animation Hitches" --device $DEV --all-processes \
  --time-limit 45s --output hitches.trace
xcrun xctrace export --input hitches.trace --toc   # list tables
xcrun xctrace export --input hitches.trace \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="hitches"]' > hitches.xml
python3 parse_trace.py hitches.xml hitches | grep -i volspire
```

Wait for `xctrace record` to print "Output file saved" before exporting. Exporting earlier
gives "Document Missing Template Error".

## Leads for the next attempt

1. **Find the offscreen passes (strongest lead).**
   - Run Xcode › Debug › View Debugging › Rendering › *Color Offscreen-Rendered Yellow*
     on device while toggling, or inspect a frame in the Instruments trace's render details.
   - Suspects in the expanded player:
     - **Text shadows:** `playerOverlayShadow` puts **two `.shadow`s on every element**
       (title, artist, description, scrubber labels, transport glyphs, strip buttons).
       It applies them even when `playerOverlayShadowsEnabled == false`, as zero-opacity, zero-radius
       shadows. Check whether those still cost a pass, and apply no modifier at all when off.
       Note that video tracks turn the shadows ON and felt smoothest, so this may be backwards.
     - **Cover shadow:** `.shadow(radius: 8, y: 10)` on the cover (`RegularNowPlaying.artwork(_:corner:)`).
       It has no shadow path, so it's an offscreen pass every frame the cover moves.
       Try a separate pre-shaped `RoundedRectangle().shadow(...)` behind it.
     - **Cover clipping:** `.clipShape` with continuous corners on `ArtworkView`.
     - **Materials:** `.ultraThinMaterial` capsules (`RegularNowPlaying` lines ~172 and ~304).
     - **Feed pages:** full-screen feed pages for the ±1 neighbours (`RegularNowPlaying` pager)
       with gradients and the wash. They may be composited even off-screen.
2. **"Expensive app update" commits on first toggles.**
   - Profile with the Time Profiler template (`--template "Time Profiler"`).
   - Look at `CA::Transaction::commit` and SwiftUI update cost on the main thread during the first toggle.
   - Possibly the first full-screen layout of a track builds new layer trees
     (feed pages, info strip, marquee title). One idea: build those during the
     expand, not on the first toggle.
3. **Identify the background-QoS (priority 4) worker.**
   - Record a Time Profiler trace and filter to the Volspire threads at background QoS during the first toggles.
   - Candidates: Kingfisher disk/decode, `AudioFileCache` writes, analytics, AVFoundation, `UIImage` decoding.
4. **Why "first toggles per track only"?** Something is cached per track and per layout.
   Image decodes at a new size (`ArtworkView.measuredSide` is quantized to 80-pt steps), text
   layout of long titles (marquee), or per-track layer creation are all consistent with that.
5. **Compare with a video track** (smooth). Its page draws an `AVPlayerLayer` on black,
   with no cover `ArtworkView`, no cover shadow, and no wash. Diff what the
   covered-track page renders against that.

## Other work done in this session (context, uncommitted, unrelated to this bug)

- **Workspace file player redesign** (`FilePlayerView.swift`, `WaveformStore.swift`): zoomed waveform, comments as you listen, comment placement, ±5 and file skip, themed comments sheet, X while writing.
- **Audio engine guardrails** (`URLAudioPlayer.swift`, `MediaPlayer.swift`):
  - seek de-click fade;
  - seeks made while a file loads;
  - stall detection and engine revival;
  - our own position clock instead of AudioKit's `currentTime`, which read the end of file after restarts;
  - video re-synced after audio jumps.
- **Comment bar and keyboard fixes** (`CommentComposerBar.swift`, `NowPlayingCommentsModel.swift`):
  - stable lift;
  - backdrop that holds while landing;
  - Stop pill shown like Clear;
  - the X removed from the track player.
- **Home map** is now a cached `MKMapSnapshotter` image with pins (`ArtistMapView.swift`).
- **Android port** of the portable items: see `~/Development/volspire-android/DRIFT_AUDIT.md`, "Ported 2026-11-26".

## Update 2026-11-27 (second pass): invisible shadows removed — awaiting Hector's device check

- **Render server profile** (the `time-profile` table of `hitches2.trace`, process `backboardd`):
  during the laggy seconds its display thread spent its time in `CA::OGL::ShadowNode::apply` →
  `blur_surface` → `create_surface`, i.e. shadows without a shape, redrawn offscreen and blurred every frame.
- **Layer census** (`PerfProbe.census`, logged as `CENSUS` 0.85 s after each toggle): on an audio track the
  player had **12 shadow layers with zero alpha** that were still switched on (`playerOverlayShadow` applied
  two `.shadow`s with opacity 0 when shadows are disabled), plus the cover's shadow cast by the picture itself.
- **Changed:**
  - `PlayerOverlayShadow.swift`: no shadow modifier at all when shadows are off (audio tracks). Census: 12 → 0.
  - `RegularNowPlaying.swift` (`FeedCoverPager.cover`): the cover's shadow is cast by a flat rounded plate behind it,
    not by the image. The video box keeps its own shadow.
- **Not verified on device yet.** The simulator can't show GPU hitches; a Debug build with these changes was
  installed on the iPhone 15.
- **The "priority 4 worker" is still unidentified.** In the device trace the app's worker threads were light
  (palette extraction, `APICache.scheduleSave` JSON encoding, Kingfisher); nothing there ran at 40–70%.
- **Still open if the lag remains:** the comments panel (off-screen) rebuilds its rows and re-parses dates
  (`MessageTime.parse`) on the main thread during toggles after a track's comments load; the pager's
  picture mask (one offscreen pass, only needed while paging).

## Update 2026-11-27 (third pass): it is the Debug build — measured on the phone's screen

**Method.** `phone-screen-capture.swift` records the USB-connected iPhone's screen at 60 fps from the Mac
(`swiftc -O phone-screen-capture.swift -o cap; ./cap 32 out`), and `toggle-fps.py out` reports each toggle's
frame rate. A temporary self-driving mode (skip, then six toggles, repeat; removed again) made runs repeatable.

**What the "lag" is.** On cover tracks the whole toggle animation is shown at exactly 30 fps (every frame held
for two refreshes). It is not dropped frames in the usual sense, which is why the in-app frame monitor and
Instruments' hitch table mostly reported nothing.

| Build | Toggles at 60 fps | at 30 fps | mixed |
|---|---|---|---|
| Debug, baseline (2 runs) | 6–7 of ~43 (the video track's) | 32–34 | 3–5 |
| Debug with any one of: no marquee, no shimmer, no comment toast, no info strip, no neighbour warmup, no progress ticks, no credits, no page plate, cover not moving | 6–8 | 30–35 | 1–6 |
| **Release (3 runs)** | **35–41 of ~43** | 1–2 | 2–5 |

- **Root cause as far as measured:** the unoptimized Debug build. The same code built Release runs cover tracks at 60 fps.
- **Not explained:** why Debug halves the rate on cover tracks but not on video tracks, and why a visit to the
  workspace file player made the next tracks smooth for a while. None of the nine per-feature switches moved it.
- **Also true but separate:** launching from Xcode adds the Thread Performance Checker (`libRPAC.dylib`), which
  burned ~1 CPU-second symbolicating backtraces after each track change — the "priority 4 worker".
- **Kept from this investigation:** no invisible shadows on audio tracks (`PlayerOverlayShadow.swift`), the cover's
  shadow cast by a flat plate (`RegularNowPlaying.swift`), and `PlayerController.holdProgress(for:)` called from
  `ExpandableNowPlaying.onPlayerTap` (no scrubber redraws during the toggle). The hold showed a benefit only in
  Debug; in Release it made no measurable difference.

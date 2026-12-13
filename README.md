# JUNE

A local, hands-free layer for macOS. Speak, glance, and the Mac does the rest.

No account, no cloud, no recordings. One small menu-bar process.

> Status: `0.35` — voice control, tabs, windows, menus, system values, dictation
> and eye-tracked pointing are working. Gaze moves a small dot; `open`, `okay`,
> `click` and `right click` act exactly where you are looking. Gaze accuracy is
> back to the pure `new-base-v3` baseline, with supervised calibration so the
> corners are actually reachable.

## Run it

Requires macOS 14 or newer and the Xcode command line tools.

```bash
git clone https://github.com/Opbagya/june.git
cd june
./scripts/build.sh
open /Applications/JUNE.app
```

A setup window opens. Turn on the permissions you want:

- **Microphone** — hears your voice, never saves audio
- **Speech** — turns speech into words on-device, not on a server
- **Accessibility** — lets JUNE click, close and type for you
- **Camera** — optional, only for the eye-tracking calibration

Press **Start JUNE**. The setup window hides and JUNE stays in the menu bar.
Closing the window does not stop it; use the menu-bar icon to reopen setup or
quit.

The app is a normal, unsandboxed `.app` bundle, signed ad-hoc for local use.
macOS ties privacy grants to the bundle path and signature, so rebuild in place
(`build/JUNE.app`) and re-grant if the signature changes.

## What you can say

Commands are a closed grammar, matched locally in a few milliseconds. No
language model, no network.

| Say | What happens |
| --- | --- |
| `open Safari` | launches or focuses the app |
| `open` (looking at an icon or app) | opens the app under the gaze dot |
| `okay`, `press`, `tap` | presses the button or link under the dot |
| `click` | left-clicks exactly where the dot is |
| `right click` | opens the context menu at the dot |
| `quit Safari` | quits it |
| `close the window` | presses the focused window's close button |
| `close Settings` | closes that app's window (use `quit` to end it) |
| `close the LinkedIn tab` | selects and closes that browser tab |
| `end the LinkedIn tab` | same |
| `leave YouTube alone, end the LinkedIn tab` | ignores the first clause, closes the tab |
| `new tab`, `next tab`, `previous tab` | browser tabs |
| `click Export` | walks the menu bar and presses that item |
| `show the File menu` | opens the menu, leaves it up |
| `brighter`, `darker`, `brightness 60` | display brightness |
| `louder`, `quieter`, `volume 40`, `mute` | output volume |
| `more`, `less`, `a bit more`, `a lot less` | adjusts whichever value you changed last |
| `type hello world` | types text into the focused field |
| `start dictating`, `dictate` | enters dictation mode |
| `undo` | runs the inverse of the last destructive action |
| `lock the screen` | locks the Mac |

`Hey JUNE` / `OK JUNE` are optional prefixes.

An utterance only acts if it is short (nine words or fewer) or contains
"JUNE", so ordinary conversation is ignored.

## Dictation

Say `start dictating` (or `dictate`), then speak normally. Editing is spoken:

| Say | What happens |
| --- | --- |
| `scratch that` | deletes the last thing JUNE typed |
| `delete the last word` | deletes one word |
| `delete the last sentence` | deletes the last sentence |
| `new line`, `new paragraph` | line breaks |
| `delete everything` | clears the field |
| `comma`, `period`, `question mark`, `colon`, … | inserts the punctuation |
| `undo` | the field's own undo |
| `stop dictating`, `command mode` | back to commands |

JUNE tracks only the text it typed itself. It never reads the field back.

## Calibration

The eye-tracking setup is a full-screen white canvas with **one test** of
**20 gaze-verified targets** (all stored locally on your Mac, never uploaded):

- **The centre first**, then the 8 compass edges and corners (Top-Center →
  Top-Right → Right → Bottom-Right → Bottom-Center → Bottom-Left → Left →
  Top-Left), then 11 targets across all 4 quarters of the screen.
- Each circle turns pine green once your gaze reaches it. If a corner is
  beyond what your eyes can do, it still counts when you are looking as far as
  you can that way — you never get stuck on one ring.

Once calibrated and started, JUNE runs gaze tracking live in the background and shows a tiny click-through deep-pine gaze dot across your desktop (toggleable from the menu bar). The mapping is the **`new-base-v2` accuracy math** (`7cdbc0e`): the extent is estimated from your calibration samples, the ridge model is applied directly, and the error JUNE reports is the model's own RMS. There is no correction layer scaling the prediction per direction, and no hidden edge-pull or background posture drift.

### Gaze mapping (`JUNE_GAZE_BASE`)

`new-base-v2` is the default. `JUNE_GAZE_BASE=v031` switches to the v0.31 mapping — a supervised extent while calibrating, the plausibility gate on ring samples, and a calibration-truth correction that scales each direction — for a side-by-side comparison. The pupil finder and the mapping are both recorded with the stored model, and a model from one pipeline is discarded by the other, so switching costs one calibration rather than silently mixing.

The **Camera Preview** (menu bar, or `P` during calibration) shows what JUNE is reading: the camera frame with the face, nose and eye contours, a red pupil dot, an **amber ray from each pupil** in the direction the eye is looking, two magnified **eye crops** at real camera resolution, and — when the iris experiment is on — a dashed ring on the fitted iris edge. These are readouts only; they never feed the model.

### Iris-edge pupil finder (experiment)

Launch with `JUNE_PUPIL=iris` to find the pupil centre from its **edge** instead of its dark mass: opposite rays find the iris boundary, the median of their midpoints is the ellipse centre, iterated three times from the centroid. It is built to ignore lashes and lid creases, which pull a darkness centroid. Switching finders discards the stored calibration (the same pupil position means a different number to each), so the experiment costs one calibration. Without the flag, the approved base is unchanged.

The estimator is **eye-only** (no head pose or face position in the model, so moving your eyes alone reaches every edge without turning your head, tracking down to 0.045 eye openness for squinted lids). Upward and downward travel are normalised asymmetrically around your center baseline via `GazeExtent`, combined with `nx²`, `ny²`, `nx·ny`, eye openness, binocular separation, and two compact 6×4 greyscale eye patches (57 features total). Models above 16% average error are refused. Total persisted calibration state is ~1.5 KB in local `UserDefaults`.

Calibration itself is supervised: every ring you confirm teaches the tracker where that pupil position points on screen, so a short eye-travel reaches the real corner instead of stopping halfway. When your eyes are already at their physical limit toward a ring, the ring counts as reached. A ring is only recorded when your eyes were actually pointing at it — a look at the top-right corner is never filed as an East sample — so a forced confirm can never teach the model the wrong corner. After the run, a fixed **calibration truth correction** (one global shift plus a gain per direction) removes the shrinkage a ridge fit leaves at the edges.

Camera frames are read in place at 1080p (when supported, ~18 fps) and dropped.
Nothing is copied out, encoded, written or sent. `JUNE_GAZE_PRESET=720` or
`medium` steps down to 720p or 480p.

Run `JUNE --gaze-demo` to see the saved model tracking live, full screen,
without collecting anything.

## Privacy

- There is no networking code in the app.
- Audio is appended to the on-device recogniser and dropped. No file, no cache.
- Camera frames are fed to Vision and dropped. No preview, no recording.
- The only thing persisted is the small gaze model and the permission choices
  macOS itself keeps.

## Latency

The recogniser runs continuously on macOS 26+ `SpeechAnalyzer` (with a 380 ms
endpointer and 180 ms early execution for unambiguous app/system commands).

```
first partial → 180 ms steady (early act) or 380 ms endpointer → parse 1–2 ms → action 5–30 ms
```

Set `JUNE_LATENCY=1` to see per-utterance timings in the HUD and Console.

## Development

```bash
./scripts/run.sh                 # build + launch with timings
./scripts/build.sh               # build build/JUNE.app

build/JUNE.app/Contents/MacOS/JUNE --self-test          # 93 checks, no TCC
build/JUNE.app/Contents/MacOS/JUNE --hud-demo           # overlay only
build/JUNE.app/Contents/MacOS/JUNE --calibration-demo    # canvas only
build/JUNE.app/Contents/MacOS/JUNE --gaze-demo           # live dot, saved model
```

Environment: `JUNE_LATENCY=1`, `JUNE_ENDPOINT=0.7`, `JUNE_LOCALE=en-GB`
(`en-US` and `en-IN` work too).

## Layout

```
Sources/JUNE/
  AppDelegate.swift     menu bar, startup, routing, permissions
  AppState.swift        permission state for the setup window
  OnboardingView.swift  the setup window (SwiftUI)
  OnboardingWindow.swift
  Calibration.swift     white canvas, boustrophedon, progress
  GazeTracker.swift     camera → Vision landmarks → gaze model
  Grammar.swift         closed command grammar + fuzzy matching
  Dictation.swift       text injection + spoken editing
  Actions.swift         intents → NSWorkspace / AX / CoreAudio / DisplayServices
  AX.swift              Accessibility helpers, window close, tabs, menus
  SpeechEngine.swift    streaming STT + endpointer, audio discarded
  HUD.swift             the one overlay pill
  SelfTest.swift        dependency-free test runner
docs/design.html        feasibility and design brief
```

## Roadmap

1. Gaze cursor on a click-through overlay with edge reach and posture recalibration — **done**
2. Gaze-pointed `open`, `okay`, `click` and `right click` on real AX elements — **done**
3. Dwell-to-click and confirm gestures
4. Windows port, deliberately after the macOS loop is solid

Windows is not in this repository yet.

<p align="center">
  <img src="brand/june-icon-256.png" width="72" height="72" alt="JUNE Logo" />
</p>

<h1 align="center">JUNE</h1>

<p align="center">
  <strong>Use your Mac completely hands-free — just look and speak, with zero cloud and total privacy.</strong>
</p>

<p align="center">
  <img src="assets/june-calibration-demo.png" alt="JUNE Calibration and Live Optical Pipeline" width="840" />
</p>

No account, no cloud, no recordings. One small menu-bar process.

> Status: `v1` (default base) — voice control, tabs, windows, menus, system
> values, eye-tracked pointing, and 120 Hz gaze-edge scrolling are working.
> Gaze moves a small dot; `open`, `okay`, `click`, `right click`, and
> `add to cart` act where you are looking. Gaze accuracy locks the `v0.33`
> supervised calibration baseline, and speech defaults to Indian English
> (`en-IN`, switchable from the menu bar).

## Reinstall & Run

Requires macOS 14 or newer and the Xcode Command Line Tools (`xcode-select --install`).

Copy and paste this single command into **Terminal** to clone, build, and open JUNE:

```bash
git clone https://github.com/Opbagya/june.git ~/june && cd ~/june && ./scripts/build.sh && open /Applications/JUNE.app
```

This downloads JUNE, builds `/Applications/JUNE.app`, and opens it.

To run the built-in self-test anytime:

```bash
/Applications/JUNE.app/Contents/MacOS/JUNE --self-test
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
| `open Safari` | switches to running app / existing tab, or launches it |
| `open` (looking at an icon, link, product, or video) | opens or plays what is under the gaze dot |
| `okay`, `press`, `tap` | presses the button or link under the dot |
| `click` | left-clicks exactly where the dot is |
| `right click` | opens the context menu at the dot |
| `add to cart` | clicks Add to Cart / Bag on the page or under the dot |
| `quit Safari` | quits it |
| `close the window` | presses the focused window's close button |
| `close Settings` | closes that app's window (use `quit` to end it) |
| `close the LinkedIn tab` | selects and closes that browser tab |
| `end the LinkedIn tab` | same |
| `leave YouTube alone, end the LinkedIn tab` | ignores the first clause, closes the tab |
| `new tab`, `next tab`, `previous tab`, `left tab`, `right tab` | browser tabs |
| `go back`, `go forward` | browser history |
| `click Export` | walks the menu bar and presses that item |
| `show the File menu` | opens the menu, leaves it up |
| `brighter`, `darker`, `brightness 60` | display brightness |
| `louder`, `quieter`, `volume 40`, `mute` | output volume |
| `more`, `less`, `a bit more`, `a lot less` | adjusts whichever value you changed last |
| `undo` | runs the inverse of the last destructive action |
| `recenter gaze` | recenters the gaze dot toward the top bar |
| `lock the screen` | locks the Mac |

`Hey JUNE` / `OK JUNE` are optional prefixes.

An utterance only acts if it is short (nine words or fewer) or contains
"JUNE", so ordinary conversation is ignored.

## Calibration

The eye-tracking setup is a full-screen white canvas with **one test** of
**20 gaze-verified targets** (all stored locally on your Mac, never uploaded):

- **The centre first**, then the 8 compass edges and corners (Top-Center →
  Top-Right → Right → Bottom-Right → Bottom-Center → Bottom-Left → Left →
  Top-Left), then 11 targets across all 4 quarters of the screen.
- Each circle turns pine green once your gaze reaches it. If a corner is
  beyond what your eyes can do, it still counts when you are looking as far as
  you can that way — you never get stuck on one ring.

Once calibrated and started, JUNE runs gaze tracking live in the background and shows a tiny click-through deep-pine gaze dot across your desktop (toggleable from the menu bar). Dwelling on a browser edge (bottom above the Dock, top near the address bar, left, or right) for 1.5 seconds starts smooth 120 Hz edge scrolling and stops the instant your gaze leaves the edge.

The **Camera Preview** (menu bar, or `P` during calibration) shows what JUNE is reading: the camera frame with the face, nose and eye contours, a red pupil dot, an **amber ray from each pupil** in the direction the eye is looking, and two magnified **eye crops** at real camera resolution. These are readouts only; they never feed the model.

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

The recogniser runs continuously on macOS 26+ `SpeechAnalyzer` (with a 780 ms
endpointer, extending automatically on incomplete phrases, and 180 ms early
execution for unambiguous app/system commands), defaulting to `en-IN` and
configurable via the menu bar **Speech Language** submenu.

```
first partial → 180 ms steady (early act) or 780 ms endpointer → parse 1–2 ms → action 5–30 ms
```

Set `JUNE_LATENCY=1` to see per-utterance timings in the HUD and Console.

## Development

```bash
./scripts/run.sh                 # build + launch with timings
./scripts/build.sh               # build build/JUNE.app

/Applications/JUNE.app/Contents/MacOS/JUNE --self-test          # 136 checks, no TCC
/Applications/JUNE.app/Contents/MacOS/JUNE --hud-demo           # overlay only
/Applications/JUNE.app/Contents/MacOS/JUNE --calibration-demo   # canvas only
/Applications/JUNE.app/Contents/MacOS/JUNE --gaze-demo          # live dot, saved model
```

Environment: `JUNE_LATENCY=1`, `JUNE_ENDPOINT=0.78`, `JUNE_LOCALE=en-IN`
(`en-GB`, `en-US`, and any supported `SFSpeechRecognizer` locale work too).

## Layout

```
Sources/JUNE/
  AppDelegate.swift     menu bar, startup, routing, permissions
  AppState.swift        permission state for the setup window
  OnboardingView.swift  the setup window (SwiftUI)
  OnboardingWindow.swift
  Calibration.swift     white canvas, 20 targets, progress
  CameraPreview.swift   camera preview, gaze ray, 2× eye crops
  GazeTracker.swift     camera → Vision landmarks → gaze model
  GazeScroll.swift      120 Hz browser-edge gaze dwell scroller
  Grammar.swift         closed command grammar + fuzzy matching
  Hands.swift           optional hand-gesture scroll/back/stop (off by default)
  Actions.swift         intents → NSWorkspace / AX / CoreAudio / DisplayServices
  AX.swift              Accessibility helpers, window close, tabs, menus
  SpeechEngine.swift    streaming STT + endpointer, audio discarded
  HUD.swift             the one overlay pill
  Session.swift         live runtime state & mode flags
  SystemValues.swift    display brightness & CoreAudio volume
  UndoJournal.swift     inverse-action undo stack
  Chime.swift           subtle audio feedback chime
  SelfTest.swift        dependency-free test runner
docs/design.html        feasibility and design brief
```

## Roadmap

1. Gaze cursor on a click-through overlay with edge reach and posture recalibration — **done**
2. Gaze-pointed `open`, `okay`, `click` and `right click` on real AX elements — **done**
3. Dwell-to-click and confirm gestures
4. Windows port, deliberately after the macOS loop is solid

Windows is not in this repository yet.

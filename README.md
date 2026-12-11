# JUNE

A local, hands-free layer for macOS. Speak, glance, and the Mac does the rest.

No account, no cloud, no recordings. One small menu-bar process.

> Status: `0.1` — voice control, tabs, windows, menus, system values, dictation
> and a gaze calibration are working. The gaze cursor and magnetic snapping
> described in the design brief are the next step.

## Run it

Requires macOS 14 or newer and the Xcode command line tools.

```bash
git clone https://github.com/Opbagya/june.git
cd june
./scripts/build.sh
open build/JUNE.app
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
| `quit Safari` | quits it |
| `close the window` | presses the focused window's close button |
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

The eye-tracking setup is a full-screen white canvas. A dot sweeps left to
right, right to left, four times (18 seconds), pausing at each turn. A thin
line traces where JUNE thinks you are looking, in deep pine green, so you can
see the tracking work. Esc cancels.

The fit is a 12-feature ridge regression over face landmarks, stored as 24
numbers in `UserDefaults` (about 200 bytes). Camera frames are processed at
15 fps and discarded immediately. Nothing is encoded, written or sent.

## Privacy

- There is no networking code in the app.
- Audio is appended to the on-device recogniser and dropped. No file, no cache.
- Camera frames are fed to Vision and dropped. No preview, no recording.
- The only thing persisted is the small gaze model and the permission choices
  macOS itself keeps.

## Latency

The recogniser keeps listening. Each utterance is cut after 700 ms of silence,
dispatched, and a fresh task starts. Typical path:

```
first partial → endpointer 700 ms → parse 1–2 ms → action 5–30 ms → draw
```

Set `JUNE_LATENCY=1` to see per-utterance timings in the HUD and Console.

## Development

```bash
./scripts/run.sh                 # build + launch with timings
./scripts/build.sh               # build build/JUNE.app

build/JUNE.app/Contents/MacOS/JUNE --self-test          # 53 checks, no TCC
build/JUNE.app/Contents/MacOS/JUNE --hud-demo           # overlay only
build/JUNE.app/Contents/MacOS/JUNE --calibration-demo    # canvas only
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

1. Gaze cursor on a click-through overlay with magnetic snapping to AX elements
2. Voice-only target resolution for windows and controls beyond tabs and menus
3. Dwell-to-click and confirm gestures
4. Windows port, deliberately after the macOS loop is solid

Windows is not in this repository yet.

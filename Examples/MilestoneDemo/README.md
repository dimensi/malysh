# MilestoneDemo

Open `MilestoneDemo.xcodeproj` and select the shared **MilestoneDemo** scheme
(Swift 6, iOS 27). Regenerate with `xcodegen generate` from this directory.
The app ID is `dev.dimensi.malysh.milestonedemo`. The app copies the blue
`Milestones/`, `MilestoneAudio/`, and the shared `../../Resources/MilestoneAnimation/`
folder references into its bundle without flattening them and links `../../Packages/MilestoneCelebration` directly.

- **Вехи**: tap **1 месяц** for the full greeting → experience → summary run.
  The list also includes the first week, months 2–12, and a separate
  **Первый день рождения** using the `month12` fixture.
- **Сцены**: choose a milestone, then open one of the four scenes directly.
  **4. Первый день рождения** always uses `month12`.
- **Эффекты**: choose a milestone and tap any of the 11 isolated effects.

During playback, the top bar shows the selection and lets you go back, repeat,
or go forward through the current list (wrapping at the ends). **Настройки демо**
opens the developer panel with fixture selection, pause, seek, speed, and other
playback controls. The eye-slash button hides the demo chrome; long-press the
top-left corner of the animation or activate **Показать управление** in
VoiceOver to restore it.
Closing the animation or tapping **Открыть открытку** returns to the launcher
with the selection retained. The demo does not present a postcard.

The demo opts into manual playback, so every interactive presentation starts
muted, even with the ringer on: iOS has no reliable public API to detect the
silent switch. Tap **Включить звук** to
enable sound until you mute it again or close the animation. The managed
session uses `.playback` with `.mixWithOthers`, so manually enabled sound
plays in Silent Mode without silencing other audio, then returns to `.ambient`
when manual output ends. The Audio Lab follows
the same policy, including previews. Debug recording (`-audioCapture`) and
probes (`-audioProbe`) retain the normal host's `.ambient` policy.

## Recordings

Arguments also work as Xcode scheme launch arguments:

| Arguments | Start |
| --- | --- |
| `-demo month` | `month01` greeting, followed by outcomes and summary |
| `-demo year` | `month12` birthday |
| `-demo greeting`, `-demo experience`, `-demo summary` | Direct entry to the named scene |
| `-time 6.3` | Pin the playback at the given scene-relative second (clamped to its duration) |
| `-fixture NAME` | Select synthetic data; defaults to `standard` |
| `-reduceMotion` | Start playback with reduced motion enabled |
| `-effect <rawValue>` | Open directly in a standalone effect, e.g. `hero`, `explosion`, or `cake` |
| `-kind <id>` | Override the milestone with `week01` or `month01`–`month12` |
| `-compactPreview` | Debug only: center a clipped 466 × 550 pt demo frame at 0.84× scale on a tall simulator |
| `-duoPreview folded`, `-duoPreview wide`, `-duoPreview portrait` | Debug only: use a 466 × 600, 951 × 590, or 669 × 866 pt frame, respectively |
| `-duoPreview resize` | Debug only: start folded, switch to wide at 3 seconds, folded at 7, and wide again at 10 without restarting playback |

For example, pass `-demo experience -time 6.3 -fixture long` to record that
frame. `-effect hero -kind month06 -time 0.8` opens the isolated hero at
0.8 seconds. Direct scene and effect launches show no demo chrome or launcher.
For CLI screenshots on a tall simulator, combine `-compactPreview` with a
scene or effect argument. The preview fits within 402 pt and approximates the
safe area **after** the demo controls have been subtracted; it does not
simulate the actual device safe-area insets.

The Duo frames represent the space left after the demo bar and bottom controls.
They are clipped and scaled to fit the simulator in both axes, without rotation.
An 84 pt trailing safe-area inset with a small `04:40` clock marks the reserved
edge. For a still frame, use `-duoPreview wide -demo experience -time 6.3`.
Use `-duoPreview resize -demo month` without `-time` to check continuous playback.

## Audio exports

The demo's audio export screen renders files offline, without playing the
animation or recording the microphone. Tap a file to share it or save it to
Files. Cue sheets are JSON arrays on the nominal playback clock:
`month01-cues.json`, `week01-cues.json`, `month06-cues.json`,
`month12-cues.json` (the regular milestone), and `year-cues.json`
(the birthday). `week.wav`, `month.wav` and `year.wav` are PCM16 mixes.

With a **Debug** demo already installed on a booted simulator:

```sh
bash Examples/MilestoneDemo/audio-export.sh "$UDID" /absolute/path/to/new-audio-export --export-only
bash Examples/MilestoneDemo/audio-export.sh "$UDID" /absolute/path/to/new-recording all
```

Use a new directory outside the worktree, with an existing parent directory.
The script launches `-exportAudio`, waits for `Documents/AudioExport/success.txt`
or reports `failure.txt`, then copies the eight files from the simulator data
container. No rebuild or reinstall is needed. Omitting the last argument is
equivalent to `--export-only`. Passing `week`, `month`, `year`, `both`, or `all`
also records the corresponding `week-audio.mp4`, `month-audio.mp4`, and
`year-audio.mp4` (requires `ffmpeg`, `ffprobe`, and `python3`); use the simulator
in portrait, with Reduce Motion off, and leave the app in the foreground without
interacting with it.

The recording launch uses `-demo month`, `-demo month -kind week01`, or
`-demo year` with `-audioCapture`.
The first moving player tick changes a Debug-only corner marker and writes
`Documents/AudioAnchor.txt` (Unix wall-clock playback origin on line one,
player elapsed seconds on line two). The mux aligns the first marked frame
to that elapsed time and clones it back to playback time zero. It uses the
recorded presentation timestamps to sample the video at 60 fps without
interpolation or speed changes, crops the top 24 pixels to remove the marker,
and holds the last frame if needed to reach the WAV duration. The entire
offline mix, including its onset, is encoded as 192 kb/s AAC in the MP4; the
original PCM16 WAV is unchanged. Alignment is limited by frame quantization
and SwiftUI update latency; pauses, backgrounding, or subsequent playback
changes are not corrected.

## Synthetic data

- `standard`: Андрей, born 4 December 2026; first-month period ends 4 January
  2027. The 31 daily values aggregate to 284 feedings, 456 hours of sleep,
  238 diapers, +920 g and +3 cm.
- `week`, `days28`, `days29`, `days30`, `days31`, `half`, `year`, `leap`:
  calendar windows; `year` and `leap` use `month12` and report 365 and 366
  **lived** days, respectively. `totalDays` remains the final month's length.
- `empty`, `partial`, `large`, `long`, `missing`: no observations, sparse
  observations and no height, large counts, a long name, or no bundled artwork.

The shared scheme runs `MilestoneDemoUITests` independently of the main app
and package tests. It exercises the MA host integration: first month →
automatic transition to outcomes → skip → postcard callback to the launcher →
another month → next → repeat → previous → close.

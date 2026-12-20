# MilestoneDemo

Open `MilestoneDemo.xcodeproj` and select the shared **MilestoneDemo** scheme
(Swift 6, iOS 27). Regenerate with `xcodegen generate` from this directory.
The app ID is `dev.dimensi.malysh.milestonedemo`. The app copies the blue
`Milestones/` folder reference into its bundle without flattening it and links
`../../Packages/MilestoneCelebration` directly.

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

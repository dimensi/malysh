# MilestoneDemo

Open `MilestoneDemo.xcodeproj` and select the shared **MilestoneDemo** scheme
(Swift 6, iOS 27). Regenerate with `xcodegen generate` from this directory.
The app ID is `dev.dimensi.malysh.milestonedemo`. The app copies the blue
`Milestones/` folder reference into its bundle without flattening it and links
`../../Packages/MilestoneCelebration` directly.

Tap the child card on «Сегодня» to start. Tap the small sliders icon at the
middle of the right edge to open the developer panel. During playback or
after hiding the controls, the same target works without a visible icon.
The panel can start
any scene and effect, or run the milestone from the beginning with automatic
advance. Choose a milestone or fixture from the two menus.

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

For example, pass `-demo experience -time 6.3 -fixture long` to record that
frame. `-effect hero -kind month06 -time 0.8` opens the isolated hero at
0.8 seconds. Direct scene and effect launches suppress the developer controls.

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
and package tests. It exercises the MA host integration: Today → greeting →
outcomes → skip → external postcard callback → replay → close.

# Development log

## Latest change (2026-12-14): Bimo

- The robot is now **Bimo**: a small round gumdrop bot with a glass face screen, stubby arms and legs.
- He hangs from the Apple logo in the menu bar and plays with it (peek, tap with sparkles, spin, wiggle, wave).
- Every mood was reworked for hanging. Break = one-handed hang with coffee.
- Four colors in Settings (Lilac default, Pearl, Peach, Sky). "Start position" was removed.
- Dragging pulls him off the logo; he springs back on release.
- The speech bubble now appears to his right.
- Verified: each mood screenshotted hanging from the real menu bar; 54 unit tests pass.
- Not yet verified by hand: poke, drag-and-spring-back, right-click menu, color picker.

## Current phase

Phase 5: Distribution (prepared). All five roadmap phases have a working first version.

## Build status

- Debug and Release builds: passing, 0 compiler warnings (Xcode 27.2, Swift 6 language mode)
- Unit tests: 54 passing in 10 suites (Swift Testing)
- Tested on: Apple Silicon, macOS 27
- Measured: about 5% CPU and about 73 MB memory when idle; about 3% while napping

## Completed

### Phase 0: Foundation
- Public GitHub repo, XcodeGen project, modular folders, MIT license
- Agent app (no Dock icon), minimal main menu so copy/paste work

### Phase 1: Desktop companion
- 3D robot built in code (SceneKit, physically based materials, HDR glow)
- Transparent, borderless, always-on-top panel that never takes focus
- Clicks pass through everywhere except the robot's shape and the speech bubble
- Eyes follow a nearby cursor

### Phase 2: Character intelligence
- State machine: idle, sleeping, focused, celebrating, on break, curious, encouraging
- Idle and away detection from the system idle timer (no permissions)
- Reaction to app switches (throttled)
- Message engine: no back-to-back repeats, cooldowns, chattiness levels, quiet hours

### Phase 3: Productivity
- Focus timer (25/5 default, adjustable, pause/resume/stop, auto-start breaks)
- Partial sessions over a minute are kept
- Daily task list (open tasks carry over, today's completed tasks stay visible)
- Celebrations, break reminders, statistics with streaks and a weekly chart
- Menu bar dashboard, remaining time shown next to the menu bar icon

### Phase 4: Polish
- Settings window: companion, behavior, focus, privacy
- Light and dark appearance (system materials)
- Open at login (`SMAppService`)
- System sounds, volume, muted in quiet hours
- Frame rate follows the state; 2× antialiasing

### Phase 5: Distribution
- App icon rendered from the robot model (`scripts/make-icon.sh`)
- Release script producing a zip (`scripts/build-release.sh`)
- Architecture and distribution docs

## How things were verified

- Logic: unit tests.
- Each animation state: launched with `BUDDY_DEMO_STATE` and checked in screenshots of the real desktop.
- Transparency and always-on-top: screenshots over other windows.
- Dashboard and settings layout: rendered to images with `BUDDY_SNAPSHOT_UI`.
- CPU and memory: `top` samples.

## Not yet verified by hand

These are implemented but have not been clicked through yet:
- Poke reaction, right-click menu, and every menu bar popover button
- Changing settings live (size, click-through, quiet hours)
- Open at login (needs the app in `/Applications`)
- Sounds (not listened to)

## Known issues

- The Apple logo position is a measured constant (27 pt). If a future macOS moves the logo, Bimo's hands will be slightly off.
- The coffee mug is small at the default size.
- Not notarized yet, so other Macs will show a Gatekeeper warning.

## Next tasks

1. Click through the items in "Not yet verified by hand" and fix anything found.
2. Optional system notification when a focus session ends while the buddy is hidden.
3. Long breaks after every 4 focus sessions.
4. Developer ID signing and notarization.

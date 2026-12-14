# Development log

## Latest change (2026-12-14): choose your character

- 13 original characters in 5 groups (robot, animals, space, food, fantasy), each with its own name and colors.
- 8 accessories anyone can wear on any character (chosen over separate boy/girl versions).
- Settings: a grid of live 3D previews, a "Wearing" picker and a color picker with "Natural".
- Speech lines use the chosen character's name.
- App icon redrawn: Bimo standing on a menu bar.
- Verified: every character and accessory rendered offscreen; six combinations screenshotted live in the menu bar; Settings rendered; 64 tests pass.
- Not yet verified by hand: clicking a character in Settings and watching it change live.

## Earlier (2026-12-14): Bimo a bit bigger, true colors

- 36 pt tall at size 1.0 (size slider up to 1.2). His feet dip about 7 pt below the menu bar, only in the middle of the screen.
- Fixed: he looked washed-out white while walking. HDR auto exposure brightened the mostly empty frame; exposure is now fixed.
- Verified: screenshots while walking and greeting; 59 tests pass.

## Earlier (2026-12-14): bigger Bimo, middle of the bar

- As tall as fits in the menu bar (about 27 pt on a 30 pt bar), with a bigger face and eyes.
- Plays only in the middle 40% of the bar, stopping before the status icons.
- New activity: kicks a glowing ball and chases it. Apple-logo visits removed (the logo is outside his area now).
- Cursor on him: he stops, looks up, waves and says hi (no more running away).
- Verified: walking in the middle, screenshots; 59 tests pass; about 5 to 6% CPU.
- Not yet verified by hand: the hover greeting.

## Earlier (2026-12-14): Bimo moves into the menu bar

Hanging below the menu bar covered window close buttons, so Bimo now lives inside the menu bar.

- About 22 pt tall, fits inside the bar, covers nothing below it.
- Wanders the whole bar: walk, run, hop, spin, dance, sit, stretch, wave, look around, boop the Apple logo.
- Always click-through. When the cursor touches him he runs aside, so menus stay usable.
- Focus sessions: he walks to the timer in the menu bar and sits by it.
- Speech bubble: a separate click-through panel under the bar, following him.
- Removed: dragging, right-click menu, click-through setting (no longer needed).
- Avoids the camera notch; hidden when the menu bar is hidden.
- Verified: walking, logo visit and every mood screenshotted in the real menu bar; 58 unit tests pass; about 5% CPU.
- Not yet verified by hand: the dodge when the cursor touches him, the color picker.

## Current phase

Phase 5: Distribution (prepared). All five roadmap phases have a working first version.

## Build status

- Debug and Release builds: passing, 0 compiler warnings (Xcode 27.2, Swift 6 language mode)
- Unit tests: 64 passing in 12 suites (Swift Testing)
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

# Development log

## Current phase

Phase 1: Desktop companion (first milestone reached).

## Build status

- Debug build: passing (Xcode 27.2, Swift 6, strict concurrency, 0 warnings)
- Tested on: Apple Silicon, macOS 27

## Completed

### Phase 0: Foundation
- XcodeGen project (`project.yml`), Swift 6, main-actor default isolation
- Modular folders: App, Character, Desktop, Activity, Productivity, Notifications, Settings, Persistence
- Agent app (no Dock icon)

### Phase 1: Desktop companion
- 3D robot built in SceneKit with physically based materials (no asset files)
- Transparent, borderless, always-on-top panel that never takes focus
- Verified on the real desktop: transparent background, floats above windows
- Drag code and click-through outside the robot's shape (see "Pending verification")
- Blinking, breathing, head sway, look-around

## Pending work
- Phase 2: state machine wiring, activity awareness, messages
- Phase 3: focus timer, tasks, statistics UI
- Phase 4: settings, launch at login, sounds, performance
- Phase 5: release config, app icon, docs

## Known bugs
- None recorded yet.

## Next tasks
- Wire the coordinator, menu bar dashboard and settings window.

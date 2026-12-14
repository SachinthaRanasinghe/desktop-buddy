# Architecture

Desktop Buddy is a native AppKit + SwiftUI app written in Swift 6 with strict concurrency.
Everything runs on the main actor by default (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`).
There are no third-party dependencies.

## Folders

| Folder | What lives there |
| --- | --- |
| `App/` | Entry point, `AppDelegate`, `BuddyCoordinator` (the brain), menu bar item, main menu |
| `Character/Rendering/` | `RobotRig` (one shared skeleton, origin between the feet), `CharacterKind` and `Accessory` (the choices), `CharacterBuilders` (each character's and accessory's shapes), `RobotMaterials` |
| `Character/Expressions/` | Eye shapes and facial expressions |
| `Character/Animation/` | `RobotAnimator` (walking, play, per-state motion, blinks, gaze), `WanderPlanner` (what to do next), `SceneEffects` |
| `Character/States/` | `BuddyState` and the pure `BuddyStateMachine` |
| `Desktop/` | Menu bar panel, window controller, speech-bubble panel, `MenuBarLayout` (menu bar geometry) |
| `Activity/` | Idle-time reading, app-switch notifications, the pure `ActivityTracker` |
| `Productivity/` | Focus timer, tasks, statistics, and their SwiftUI views |
| `Notifications/` | `MessageEngine` (what the buddy says and when), message catalog, quiet hours |
| `Settings/` | `SettingsStore` (UserDefaults), settings window, sounds, launch at login |
| `Persistence/` | Models and the JSON `DataStore` |
| `UI/` | Shared theme and the menu bar dashboard |
| `Agent/` | Opt-in Agent mode: AI providers, task engine, permissions, tools, memory, task window. See [AGENT.md](AGENT.md) |

## How a reaction happens

1. Something happens: the timer ends, a task is checked off, the idle timer crosses a threshold, the user pokes the robot.
2. `BuddyCoordinator` receives the event.
3. It updates `BuddyStateMachine` (base state such as focused or sleeping, or a short reaction such as celebrating).
4. It asks `MessageEngine` for a line. The engine may say nothing because of cooldowns, chattiness or quiet hours.
5. The new state goes to `RobotAnimator`, which swaps the expression and runs that state's motion.

## Rendering choices

- **SceneKit** gives real 3D lighting and physically based materials with a tiny footprint.
  The robot is built from primitives in code, so there are no model files.
- HDR bloom makes the LED eyes glow.
- Motion loops are `SCNAction`s. Random "life" (blinks, glances, quirks) uses main-run-loop timers at irregular intervals, so the motion never looks like a fixed loop.
- Frame rate: 30 fps while active, 15 fps asleep. About 5% CPU on Apple Silicon.

## Characters

- All 13 characters share one skeleton: torso, head, eyes, blush, arms, legs, mug. The animator only moves skeleton nodes, so every animation and expression works for every character.
- `RobotRig.dress(_:accessory:palette:)` swaps the `costume` node (body, ears, tail...), the parts on the arms and legs, and the accessory. It runs live when Settings change.
- Ghost and slime hide their legs and float.
- Nothing may reach above `RobotRig.topLimit`; a unit test builds every character in every accessory and checks this.
- Settings shows offscreen-rendered previews (`CharacterThumbnails`), cached per look.

## Menu bar window

- `BuddyPanel` is a borderless, non-activating `NSPanel` one level above the menu bar. It covers the menu bar strip of the main screen plus a few points below it for Bimo's feet (at most 14 pt). Bimo only plays in the middle, so window controls are never hidden.
- It always ignores mouse events. Every click goes to the menu bar or app underneath.
- The camera is orthographic, framed so scene (0, 0) is the window's bottom-left and 1 unit = `pointsPerUnit` points. Bimo is 1.72 units tall, about 36 pt at size 1.0.
- `WanderPlanner` picks idle activities and walk targets on the walkable stretches: the middle 40% of the bar, cut short before the status icons (found from window positions only), split in two around a notch.
- The window polls the cursor about 12 times a second. Near Bimo, his eyes follow it. If it rests on him, he stops, looks up and waves until it leaves.
- The speech bubble is a separate click-through panel just under the menu bar, shown only while Bimo talks. It follows him as he walks.
- When the menu bar is hidden (for example in full-screen apps), Bimo is not shown.

## Privacy by design

- Idle detection uses `CGEventSource.secondsSinceLastEventType`: one number, no event content, no permission.
- App switches come from `NSWorkspace.didActivateApplicationNotification`. Only the fact of a switch is used.
- Nothing touches the network.

## Testing

The core logic is pure and takes an injected clock, so it is unit-tested with Swift Testing:
focus timer, state machine, activity tracker, message engine, quiet hours, statistics, task list, data store, menu bar layout, wander planner and expressions.

Debug builds also have two development aids:
- `BUDDY_DEMO_STATE=<state>` pins the robot in one animation state.
- `BUDDY_SNAPSHOT_UI=<dir>` renders the dashboard and settings to PNG files and quits.

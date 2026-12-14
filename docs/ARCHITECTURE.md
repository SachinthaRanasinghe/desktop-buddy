# Architecture

Desktop Buddy is a native AppKit + SwiftUI app written in Swift 6 with strict concurrency.
Everything runs on the main actor by default (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`).
There are no third-party dependencies.

## Folders

| Folder | What lives there |
| --- | --- |
| `App/` | Entry point, `AppDelegate`, `BuddyCoordinator` (the brain), menu bar item, main menu |
| `Character/Rendering/` | `RobotRig` builds Bimo from SceneKit shapes (origin = the grip point); colors; `RobotMaterials` |
| `Character/Expressions/` | Eye shapes and facial expressions |
| `Character/Animation/` | `RobotAnimator` (per-state motion, blinks, gaze), `SceneEffects` (Z's, hearts, confetti) |
| `Character/States/` | `BuddyState` and the pure `BuddyStateMachine` |
| `Desktop/` | Floating panel, window controller, speech bubble, `HangPlacement` (Apple-logo geometry), right-click menu |
| `Activity/` | Idle-time reading, app-switch notifications, the pure `ActivityTracker` |
| `Productivity/` | Focus timer, tasks, statistics, and their SwiftUI views |
| `Notifications/` | `MessageEngine` (what the buddy says and when), message catalog, quiet hours |
| `Settings/` | `SettingsStore` (UserDefaults), settings window, sounds, launch at login |
| `Persistence/` | Models and the JSON `DataStore` |
| `UI/` | Shared theme and the menu bar dashboard |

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
- Frame rate follows the state: 15 fps asleep, 24 fps calm, 30 fps during lively reactions.
  2× multisampling. About 5% CPU when idle on Apple Silicon.

## Desktop window

- `BuddyPanel` is a borderless, non-activating `NSPanel` one level above the menu bar, allowed to overlap it. It never becomes key, so it never steals focus.
- `HangPlacement` puts the window in the top-left corner of the main screen so Bimo's hands land on the Apple logo (measured at 27 pt from the left, gripping 70% down the menu bar). It also handles a hidden menu bar.
- The camera is orthographic and framed so the scene origin (the grip) maps exactly to that point, at 40 pt per scene unit times the size setting.
- After a drag, the window animates back to the logo.
- The window polls the cursor about 12 times a second. When the cursor is over the robot's actual geometry (SceneKit hit test) or the speech bubble, the window accepts clicks. Everywhere else, `ignoresMouseEvents` is on, so clicks reach the apps underneath.
- Dragging is handled manually, so a click (poke) and a drag can be told apart.
- The speech bubble sits to Bimo's right, with its tail pointing at him.

## Privacy by design

- Idle detection uses `CGEventSource.secondsSinceLastEventType`: one number, no event content, no permission.
- App switches come from `NSWorkspace.didActivateApplicationNotification`. Only the fact of a switch is used.
- Nothing touches the network.

## Testing

The core logic is pure and takes an injected clock, so it is unit-tested with Swift Testing:
focus timer, state machine, activity tracker, message engine, quiet hours, statistics, task list, data store, Apple-logo placement and expressions.

Debug builds also have two development aids:
- `BUDDY_DEMO_STATE=<state>` pins the robot in one animation state.
- `BUDDY_SNAPSHOT_UI=<dir>` renders the dashboard and settings to PNG files and quits.

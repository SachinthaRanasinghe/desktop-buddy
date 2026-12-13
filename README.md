<p align="center"><img src="docs/icon.png" width="160" alt="Desktop Buddy icon"></p>

# Desktop Buddy

A small 3D robot that lives on your Mac desktop.

It floats above your windows and reacts to what you do.
It cheers you on during focus sessions, celebrates finished tasks, and reminds you to take breaks.

![Desktop Buddy expressions](docs/expressions.png)

## What it does

**On your desktop**
- A glossy white robot with glowing LED eyes, rendered in real 3D (SceneKit)
- Transparent, frameless, and always above normal windows
- Drag it anywhere. It remembers where you left it.
- Clicks outside the robot's shape pass straight through to your apps
- Optional click-through mode for the whole robot
- Right-click for quick actions

**Moods and animations**
- Idle: blinks, breathes, looks around, small quirks
- Sleeping: naps with floating Z's when you step away
- Focused: determined eyes, looks toward your work
- Celebrating: jumps, spins, waves, confetti
- Break: sits down with a cup of coffee
- Curious: tilts its head when you switch apps
- Encouraging: hearts and a friendly wave

**Productivity**
- Focus timer (25/5 by default, customizable), with start, pause, resume and stop
- Daily task list with a celebration for every finished task
- Statistics: focus today, streaks, tasks, sessions, and a weekly chart
- Break reminders after long stretches of work

**Settings**
- Size, start position, every-space mode, click-through
- Animations on/off (also respects Reduce Motion)
- Sounds and volume
- How chatty the buddy is, and quiet hours
- Away, nap and break-reminder sensitivity
- Open at login

## Privacy

Desktop Buddy works fully offline.

- It never records keystrokes or typed content.
- It never takes screenshots or reads window content.
- It sends nothing over the network.
- It only knows how long it has been since your last input, and that the frontmost app changed. App names are never stored.
- It needs no Accessibility, Input Monitoring or Screen Recording permission.

Your tasks and focus history are stored in `~/Library/Application Support/DesktopBuddy/data.json`.

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon (M1 or newer)
- To build: Xcode 16 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build and run

```bash
git clone https://github.com/SachinthaRanasinghe/desktop-buddy.git
cd desktop-buddy
xcodegen generate
open DesktopBuddy.xcodeproj
```

Press Run in Xcode. The robot appears at the bottom right of your screen, and a smiley icon appears in the menu bar.

## Install a release build

```bash
./scripts/build-release.sh
```

This creates `dist/DesktopBuddy-<version>.zip`.
Unzip it and move **Desktop Buddy.app** to `/Applications`.

The default build is signed only for your own Mac.
See [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) to sign and notarize it for other people.

## Run the tests

```bash
xcodebuild -project DesktopBuddy.xcodeproj -scheme DesktopBuddy -destination 'platform=macOS,arch=arm64' test
```

## Project docs

- [DEVELOPMENT.md](DEVELOPMENT.md): progress, known issues, next tasks
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): how the app is put together
- [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md): signing, notarizing and shipping

## License

MIT

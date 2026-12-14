<p align="center"><img src="docs/icon.png" width="160" alt="Desktop Buddy icon"></p>

# Desktop Buddy: meet Bimo

Bimo is a tiny round 3D robot who hangs from the Apple logo in your Mac's menu bar.

He swings, kicks his legs, peeks over the logo and taps it for sparkles.
He cheers you on during focus sessions, celebrates finished tasks, and reminds you to take breaks.

![Bimo in four colors](docs/bimo-colors.png)

## What it does

**Hanging from the menu bar**
- A small glossy "gumdrop" robot with a glass face and glowing LED eyes, in real 3D (SceneKit)
- Hangs by both hands from the Apple logo, top-left of your main screen
- Plays with the logo: pull-ups to peek, taps for sparkles, spins, wiggles, one-handed waves
- Pull him away and he springs back home
- Clicks anywhere except on Bimo himself pass straight through (the Apple menu still works)
- Optional click-through mode, and a right-click menu
- Four colors: Lilac, Pearl, Peach, Sky

**Moods and animations**
- Idle: swings gently, blinks, looks around, plays with the logo
- Sleeping: hangs limp and naps with floating Z's when you step away
- Focused: holds still, determined eyes, looks toward your work
- Celebrating: big swings, spins, kicks, confetti from the logo
- Break: hangs by one hand and sips a coffee with the other
- Curious: tilts when you switch apps
- Encouraging: one-handed wave and hearts

**Productivity**
- Focus timer (25/5 by default, customizable), with start, pause, resume and stop
- Daily task list with a celebration for every finished task
- Statistics: focus today, streaks, tasks, sessions, and a weekly chart
- Break reminders after long stretches of work

**Settings**
- Size, color, every-space mode, click-through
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

Press Run in Xcode. Bimo appears hanging from the Apple logo, and a smiley icon appears in the menu bar.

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

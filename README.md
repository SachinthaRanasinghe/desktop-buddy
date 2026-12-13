# Desktop Buddy

A small 3D robot that lives on your Mac desktop.

It floats above your windows, reacts to what you are doing, cheers you on during focus sessions, celebrates finished tasks, and reminds you to take breaks.

![Desktop Buddy expressions](docs/expressions.png)

## Status

In active development. See [DEVELOPMENT.md](DEVELOPMENT.md) for what works today.

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon (M1 or newer)
- Xcode 16 or later, plus [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build and run

```bash
git clone https://github.com/SachinthaRanasinghe/desktop-buddy.git
cd desktop-buddy
xcodegen generate
open DesktopBuddy.xcodeproj
```

Then press Run in Xcode.

## Privacy

Desktop Buddy works fully offline.

- It never records keystrokes or typed content.
- It never takes screenshots.
- It sends nothing over the network.
- Activity awareness uses only the system idle timer ("seconds since the last input") and the name of the frontmost app, which is never stored.
- It needs no Accessibility or Screen Recording permission.

## License

MIT

<p align="center"><img src="docs/icon.png" width="160" alt="Desktop Buddy icon"></p>

# Desktop Buddy: meet Bimo

Bimo is a tiny round 3D robot who lives in your Mac's menu bar.

He plays in the middle of the bar: walks, runs, hops, dances, sits, waves and kicks a glowing ball.
He is about 36 pt tall: he stands in the menu bar and his feet dip just a few points below it, in the middle of the screen.
He cheers you on during focus sessions, celebrates finished tasks, and reminds you to take breaks.

![Bimo in four colors](docs/characters.png)

## What it does

**Pick your buddy**

![All characters](docs/characters.png)

- 13 characters, all original 3D designs:
  - Robot: Bimo
  - Animals: Miso the cat, Pip the bunny, Rusty the fox, Pebble the penguin
  - Space friends: Zib the alien, Cosmo the astro bear
  - Food buddies: Bao the dumpling, Tapi the boba tea, Berry the strawberry
  - Fantasy: Puff the dragon, Wisp the ghost, Jelly the slime
- 8 things to wear, for any character: bow, cap, flower, glasses, headphones, crown, bow tie, or nothing
- Colors: each character's natural colors, or Lilac, Pearl, Peach, Sky
- Every character walks, plays, shows every mood and expression, and says lines using its own name
- Choose in Settings, Companion tab. The change shows right away.

**Living in the menu bar**
- A tiny glossy "gumdrop" robot with a glass face and glowing LED eyes, in real 3D (SceneKit)
- Stays inside the menu bar strip, so window buttons and app content are never covered
- Plays in the middle of the bar, away from app menus and status icons: walks, runs, hops, spins, dances, sits, stretches, waves, kicks a ball
- Never blocks a click. Every click passes through him, even the one that opens his task popup in Agent mode.
- Rest your cursor on him and he stops, looks up, waves and says hi
- His eyes follow your cursor when it is nearby
- Speech bubbles appear briefly just under the menu bar, and let clicks through too
- Avoids the camera notch on MacBooks that have one

**Moods and animations**
- Idle: wanders and plays along the menu bar
- Sleeping: sits down and naps with floating Z's when you step away
- Focused: walks over to the focus timer and keeps you company there
- Celebrating: hops, spins, arms up, confetti
- Break: sits down with a cup of coffee
- Curious: stops and tilts his head when you switch apps
- Encouraging: waves, with floating hearts

**Productivity**
- Focus timer (25/5 by default, customizable), with start, pause, resume and stop
- Daily task list with a celebration for every finished task
- Statistics: focus today, streaks, tasks, sessions, and a weekly chart
- Break reminders after long stretches of work

**Settings**
- Size, color, every-space mode
- Animations on/off (also respects Reduce Motion)
- Sounds and volume
- How chatty the buddy is, and quiet hours
- Away, nap and break-reminder sensitivity
- Open at login

## Agent mode (new, opt-in)

Bimo can also do real tasks on your Mac: organize folders, read documents, research on the web, and create Word, PDF, Excel, CSV and Markdown files, with a verified report at the end.

- Off by default. Turn it on in Settings, Agent tab, and choose an AI provider. The default is free: a model that runs on your Mac through Ollama, with no account or key (Settings downloads it for you). Online providers also work: the Anthropic API or any OpenAI-compatible API, such as OpenRouter or OpenAI. Their keys are stored in the macOS Keychain.
- Click Bimo, or press **⌃⌥B** anywhere, and a small popup opens under him. Type the task and press Return. The popup shows what he is doing, asks for permission and shows the result. All tasks and their details are in the task window (Tasks… in the menu bar panel). Stop everything with **⌃⌥.**
- Bimo asks before reading or changing your folders. Trash and anything that sends, submits, publishes or buys is asked every time.
- Outputs and reports go to `~/Documents/Bimo/Tasks/<date> <task>/`.
- **Web research** happens in Bimo's own Chrome profile, never your personal one. Sign in there only to sites you want Bimo to use. Bimo never types passwords or payment details, asks every time before anything that sends, submits, applies or buys, and only reads on LinkedIn. Requires Google Chrome.
- **Other apps** (new, not yet widely tested): Bimo can operate apps such as Notes or TextEdit, once you allow Accessibility in macOS. Bimo asks for each app, and every time before sending, deleting, replacing text or saving a new file.
- **Software** (new): Bimo can have your own Claude Code write small projects in `~/Documents/Bimo/Projects`, or change a Git project you name. It then runs the tests, opens the page and tries it. It asks for each project and before every command, and walls commands off from the rest of your Mac. It uses your Claude plan and sends the project to Anthropic.
- **Claude skills** (new): Bimo can have Claude use a skill you installed for it, for example to make a launch video of your project. Claude then runs commands by itself, walled off in one folder; the project it is about can only be read. Bimo asks every time and checks that the result really exists.
- **iPhone app** (new): give Bimo tasks from your iPhone, by typing or speaking, reply to his answers, follow him and answer his questions, get alerts, and browse, view and save files from your Mac. When he has changed a project, you can look at every changed line and let him push it to GitHub. Everything still runs on your Mac. Install it with Xcode from this project, then pair it with a QR code in Settings, iPhone. It works on your Wi-Fi, and from anywhere with [Tailscale](https://tailscale.com) on both devices. Bimo can keep the Mac awake for it while it is plugged in. Off by default.
- **Schedule** (new): give Bimo a task for every morning, let it watch a web page or a folder and tell you what changed, or get a daily summary of its work. Watching and summaries need no AI. It works while Agent mode is on and your Mac is awake, and scheduled tasks ask for permission like any other.

See [docs/AGENT.md](docs/AGENT.md).

## Privacy

The companion works fully offline. Everything below is true whenever Agent mode is off (the default).

- It never records keystrokes or typed content.
- It never takes screenshots or reads window content.
- It sends nothing over the network.
- It only knows how long it has been since your last input, and that the frontmost app changed. App names are never stored.
- It needs no Accessibility, Input Monitoring or Screen Recording permission.

With Agent mode on and the free local model, your task requests and files stay on your Mac. With an online provider, your task requests, and the file names, file text, web pages and app windows Bimo reads for them, are sent to that provider. Websites Bimo visits see an ordinary Chrome browser with Bimo's profile. Bimo looks at an app only after you approve that app, and never at your browsers, terminals or password managers. Its file tools never read anything outside your home folder, ~/Library, keys, `.env` files or credential folders.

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

Press Run in Xcode. Bimo appears in the menu bar, and a smiley icon appears next to the clock.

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
- [docs/AGENT.md](docs/AGENT.md): Agent mode design, safety rules, testing
- [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md): signing, notarizing and shipping

## License

MIT

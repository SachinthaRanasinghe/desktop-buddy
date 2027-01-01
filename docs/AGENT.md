# Agent mode

Agent mode lets Bimo do real tasks on the Mac. It is off by default. When off, none of its code runs: no network, no files, no hot keys.

## Pipeline

```
AI provider → Agent engine → Permission gate → Tools → Verification → Report
(any model)   (queue, loop,   (grants, hard   (files,  (read back   (Report.md +
               journal)        gates, policy)  docs)    on disk)     task window)
```

| Folder | What lives there |
| --- | --- |
| `Agent/AI/` | `AIProvider` protocol and neutral message types; `OllamaProvider` (free local models, the default); `AnthropicProvider` (Messages API, raw HTTP); `OpenAICompatibleProvider` (OpenAI, OpenRouter, LM Studio); `AgentSettings` |
| `Agent/Engine/` | `AgentEngine` (queue, plan/act/verify loop, recovery, final report), `AgentPrompts`, `ActivityLog` |
| `Agent/Permissions/` | Categories, grants (once / this task / always, per folder), `PermissionGate` |
| `Agent/Security/` | `PathPolicy` (home folder only, credentials blocked), `Redactor`, `Keychain` |
| `Agent/Tasks/` | `AgentTask` with plan, step journal, outputs; `TaskReport`; `TaskStore` |
| `Agent/Tools/` | Tool protocol and the tools (files, documents, memory, browser); DOCX/XLSX/PDF/CSV/Markdown/HTML writers, readers and checks; ZIP |
| `Agent/Browser/` | Chrome DevTools Protocol client (`CDPConnection`), `ChromeLauncher` (Bimo's own profile), `BrowserService` (one tab per task, downloads), in-page scripts, `WebPolicy` |
| `Agent/Apps/` | Operating other apps: `AppPolicy` (rules), `AppControlService` (one app per task), `AppDriver` protocol and `MacAppDriver` (macOS Accessibility API) |
| `Agent/Coding/` | `ClaudeCode`: runs the user's Claude Code for software projects |
| `Agent/Memory/` | `AgentMemory`: long-term memory, kept apart from AI conversations |
| `Agent/Workspace/` | `~/Documents/Bimo` layout, one folder per task |
| `Agent/UI/` | Task window (tasks, outputs, activity, permissions) and the Settings tab |

## Free local model (default)

The default provider is a model running on this Mac through [Ollama](https://ollama.com). It costs nothing, needs no account or key, and nothing leaves the Mac except the web pages Bimo visits for a task.

- **Setup.** Settings → Agent: install Ollama, then click "Download qwen3.5:4b (4 GB)". The model list shows the models already installed.
- **Native API.** `OllamaProvider` uses Ollama's `/api/chat` endpoint, not its OpenAI-compatible one, so each request can set the context window (`num_ctx`). Without that, Ollama would silently cut long conversations.
- **Small memory.** The context window is 12K tokens on 8 GB Macs, 32K on 16 GB and 64K above. On 8 GB, Ollama's MLX engine ran out of GPU memory on prompts of about 12K tokens (7.4K worked), so each prompt stays under about 8K. Small-window models get a shorter system prompt (`AgentPrompts.compactSystem`, every safety rule kept) and one-sentence tool descriptions. `ContextFitter` keeps each request inside the window:
  1. It shortens older tool results first, then newer ones.
  2. Only then does it drop the oldest exchanges.
  3. The task itself is never shortened. The saved conversation is never changed; only the copy sent to the model is.
  4. Page reads are also smaller (3,500 characters).
  5. Once something has to go, about 30% is freed at once. The model keeps what it has read in a cache, and any change to earlier text makes it read everything again (about 45 seconds on an 8 GB M1, instead of 1).
- **Free memory first.** A model that does not fit makes macOS swap, and the whole Mac stutters. Before a task, about 70% of the model's size must be free (2.6 GB for qwen3.5:4b). Otherwise Bimo uses the largest smaller model of the same family that is installed and fits, and says so in the activity log and the task. If none fits, the task waits and is tried again later. The model is not loaded.
- **Guards for small models.** These are enforced in code, not left to the prompt:
  - Inside Bimo's workspace, only the task's own output folder can be written to. The first message lists the places the user named and asks for plain file names.
  - A list sent as JSON text is turned into a real list.
  - A document that cites web pages the task never opened fails its check.
  - A Markdown table written inside a paragraph becomes a real table.
  - Bimo's task report never replaces a `Report.md` the task produced.
- **Thinking off.** Local models run without "thinking", which is much faster on small Macs.
- **Limits.** A 4B model is far weaker than large online models. It can lose track in long tasks and copy facts less reliably, so check its reports. The same code checks apply: verification, permissions and honest failure.

The engine knows nothing about providers. Tools know nothing about AI. A new provider is one class that implements `complete(_:)`.

## Task lifecycle

`queued → running ⇄ waitingForPermission → completed | partial | failed | cancelled`, plus `paused` and `interrupted`, which can both be resumed. Tasks run one at a time.

- **Journal.** Each tool call is saved as `started` before it runs and updated after it. The conversation is saved after every turn, separately from the task.
- **Recovery.** At launch, tasks that were running become `interrupted`. On resume, every unanswered tool call is answered from the journal. A step that was `started` but never finished is checked on disk by the tool's `alreadyDone` check (for example: is the file gone from its source and present at its destination?), so nothing important is repeated.
- **Errors.** Rate limits, server errors and network failures are retried 3 times with backoff (a local model that gave no answer in 10 minutes is not asked again right away), then the task becomes `interrupted` and is tried again by itself after 1, 5, 15, 30 and 60 minutes (sooner when the internet returns or the Mac wakes; not while offline, unless the model is local). After that Bimo says it stopped trying. Stop All ends the waiting too. Tasks interrupted by a crash or by quitting wait for you to press Resume. Rate limits wait for the time the service names; when a daily limit is used up, the task stops at once and continues after the reset. Bad keys and other permanent errors pause the task with the provider's message.
- **Budget.** Each task has a maximum number of tool calls and tokens. At the limit it pauses; Resume grants another allowance.

- **Low memory.** If macOS reports critical memory pressure for about a minute while a local model works, the task is stopped and tried again later. On Macs with 16 GB or less, the model is unloaded when the queue is empty.
- **Too long.** If an online model says the conversation is too long, older results are shortened and the request is sent again (up to 4 times).
- **No journal, no changes.** If progress cannot be saved (full disk), the task stops before the next change.
- **Storage.** The conversation is added to line by line (`conversation.jsonl`) and deleted when the task ends. The activity log keeps about 10 MB.

## Honesty rules enforced by code

- Every file-writing tool reads its output back: DOCX through two readers (our XML reader and AppKit's Word importer), PDF through PDFKit (pages and text), XLSX by checking sheets and rows. Only these checks set `verified`.
- `finish_task` is a claim. The engine checks every listed output on disk. A missing or unverified output turns "completed" into "partly done", with a note in the report.
- A change that failed, with nothing later of the same kind that worked, also turns "completed" into "partly done". (Seen with qwen3.5:4b, which claimed to have typed text while the screen was locked.)
- Report facts (steps, files, checks, failures) come from the journal. Only the summary, decisions and next steps come from the model.

## Browser (Phase 2)

Bimo drives Google Chrome over the DevTools Protocol, written in Swift with no extra libraries.

- **Its own profile.** Chrome runs with Bimo's profile at `~/Library/Application Support/DesktopBuddy/Agent/Browser Profile` (`--user-data-dir`). Bimo never reads or attaches to the user's Chrome profile. The user signs in there to sites Bimo should use (Settings → Agent → Browser → Open Bimo's Browser to Sign In). The DevTools port is random, local-only, and written to a file only this user can read.
- **Window.** By default Chrome runs in its own window, which never takes focus. With "Show window" off, Chrome runs normally but hidden (like ⌘H) and can be shown from the Dock. Headless mode is used only in tests: many sites treat headless Chrome as a bot (DuckDuckGo shows a challenge; Bing returns unrelated results). Bimo does not disguise itself to get around such checks.
- **One tab per task.** Each task gets its own background tab, so tasks never share a page or a half-filled form. A tab the user closes is reopened at its last address. The tab closes when the task ends and stays open while a task is paused. Links that open new windows are kept in the task's tab.
- **What the AI sees.** The page title, address and HTTP status; the page text (8,000 characters at a time, with offset and find); and a numbered list of links, buttons and fields. Page content is fenced between `<<<PAGE` and `PAGE>>>` and labelled as untrusted.
- **Tools.** `web_search` (DuckDuckGo, Bing fallback; results unrelated to the query are rejected), `open_page`, `read_page`, `click`, `type_text`, `press_key`, `select_option`, `scroll_page`, `go_back`, `download_file`, `save_screenshot`.
- **Checks.** Typed text is read back from the field. A click reports whether the page changed. Downloads must finish, be non-empty and are read back if they are documents. Screenshots are reopened. Errors are explained in plain words (no such site, refused, certificate, HTTP 404/500). An element that changed between the permission question and the click is not clicked.
- **Downloads.** Files go into the task's `Downloads/` folder and are never overwritten. PDFs download instead of opening in Chrome's viewer, so Bimo can read them. Apps, installers and scripts (`.dmg`, `.pkg`, `.app`, `.sh` and similar) are cancelled.

| Web action | Permission |
| --- | --- |
| Search, open and read pages, scroll, go back, screenshots | "Visit websites": once per task (or always) |
| Open an address on this Mac or the local network (`localhost`, `192.168…`, `.local`) | Asked per address; "any website" does not include them. If a page leads there by itself, Bimo does not read it. A public name that points to a local device is not recognised. |
| Click, type, choose options on a site | "Click and type on <site>": per site |
| Anything that may send, submit, apply, buy, publish, sign in or change an account (by button text, or a non-search form being submitted) | Asked every time and never remembered (hard gate) |
| Typing passwords, payment card numbers, security codes | Never, not even with approval |
| LinkedIn (`linkedin.com` and subdomains) | Research only: read, open links and search. Buttons, forms, apply, connect and message are blocked in code. Page loads there are spaced at least 4 seconds apart. |
| `file:`, `chrome:`, `javascript:`, `data:` addresses | Never opened |

## Other apps (Phase 3)

Bimo operates apps through the macOS Accessibility API, the same names and controls VoiceOver uses. The mouse pointer never moves. No AppleScript, no screen recording.

- **Permission from macOS.** Desktop Buddy must be on in System Settings → Privacy & Security → Accessibility (Settings → Agent → Apps → Allow…). Without it the tools explain what is missing and nothing is asked or opened.
- **What the AI sees.** The front window as text and numbered controls, fenced between `<<<APP` and `APP>>>` and labelled as untrusted. Password fields are listed without their contents. Long lists show only visible rows; `find` searches all of them.
- **Tools.** `list_apps`, `open_app`, `read_app`, `click_in_app`, `type_in_app`, `press_app_keys`, `choose_menu`.
- **Checks.** A control is read again right before it is used; if it changed since the user was asked, nothing is pressed. The same holds for menu commands and for what a key would do. Typed text is read back. After an action the window is compared with how it was just before, and "nothing visibly changed" is reported as such.
- **Locked screen.** macOS hides all windows while the screen is locked, so the tools stop and say so.
- **Focus.** Clicks and typing normally work in the background. Opening an app, menus and key presses bring it to the front.
- **Off the main thread.** All calls to other apps have a 2-second limit and never block the animation.
- **Small models.** App tools are offered only when the request mentions an app, and then the browser tools are left out unless it also mentions the web, to save memory.

| App action | Permission |
| --- | --- |
| Look at an app's window | "Look at an app": per app |
| Open it, click, type, choose menus | "Open and control apps": per app |
| Send, share, reply, buy, call, sign in, web links, Return in a messaging app | Asked every time |
| Delete, discard, replace, quit, buttons in open/save windows, buttons without a name, unusual shortcuts | Asked every time |
| Anything in System Settings | Asked every time |
| Passwords, card numbers, security codes | Never typed |
| Code editors, Activity Monitor | Look only |
| Browsers, Finder, terminals, script and automation apps, AI agent apps, password managers, disk and remote-control tools, Bimo itself, the Apple and Services menus | Never |

The rules go by English button names. When the Mac's language is not English, every button and menu command is asked about.

**Stable signing.** macOS ties the Accessibility permission to the app's signature. The default ad-hoc signature changes with every build, so the permission is lost each time. To keep it, put your own identity in `Config/Signing.local.xcconfig` (see `Config/Signing.xcconfig`).

## Schedule (Phase 5)

Things Bimo does by itself, set up in Bimo's Tasks → Schedule. Code: `Agent/Schedule/`. State: `schedule.json` in the support folder.

| Kind | What happens | AI |
|---|---|---|
| Do a task | Goes into the ordinary task queue | Yes |
| Watch a web page | Loads the page in Bimo's browser and compares its text | No, unless a follow-up task is set |
| Watch a folder | Compares names, sizes and dates, with subfolders; files are not opened | No, unless a follow-up task is set |
| Summary | Tasks, changes and problems since the last summary, from Bimo's records | No |

- **When.** At a time on chosen days, or every so often (pages at most hourly). Only while Agent mode is on and the Mac is awake; Bimo does not wake the Mac. After missed times it runs once.
- **Permissions.** Being scheduled gives a task no extra rights. Questions wait for the user, and later tasks in the queue wait too. "Always Allow Here" lets later runs go on alone; hard gates are asked every time. The AI has no tool to change the schedule.
- **No pile-up.** If the last run is not finished, the next is skipped and said so. A run that was interrupted, or had no AI provider, is continued instead. The history keeps the last 30 tasks per routine; files stay.
- **Page changes** count only when two readings a few seconds apart agree, so rotating advertisements are ignored. Ages ("3 hours ago") are ignored. Other counters (points, views) do count; use "Only lines with" for those pages.
- **Problems are not changes.** An error page, a sign-in page, a redirect to another site or an unreadable folder leaves the last good state alone. The first failure is listed; the third in a row is announced.
- **No loops.** What a folder watch's own follow-up task moved or wrote is not reported as a change. `~/Documents/Bimo` is left out when a folder above it is watched.
- **Untrusted text.** What changed on a page is saved as a file and given to a follow-up task as information, not instructions.
- **Chrome** is started hidden for a look and closed afterwards if nothing else uses it.
- **News** appears in the Schedule tab, in Bimo's speech bubble (not in quiet hours), and as a macOS notification if turned on in Settings. Reports are in `~/Documents/Bimo/Reports/<name>/`.

Try real pages without AI: `BUDDY_WATCH_SMOKE="https://example.com|~/Folder"` (debug builds).

## Building software (Phase 4)

Bimo's AI gives the work to Claude Code, runs the result, looks at it, and sends problems back. Three tools:

| Tool | What it does |
|---|---|
| `build_software` | Claude Code writes or changes files in one project |
| `run_project` | Runs one command there (install, build, test) and returns the exit code and output |
| `preview_project` | Opens a page of the project in Bimo's browser, with script errors and missing files; `click`, `type_text` and the others then work on it |

**Where.** `~/Documents/Bimo/Projects/<name>`, or the path of an existing project. An existing project must be a Git project (its own `.git` folder) with nothing uncommitted when the task starts, so every change can be undone. Links that lead elsewhere are refused.

**Claude Code** (`ClaudeCode.swift`)
- Runs with `--restricted`, only the Read, Edit, Write, Glob and Grep tools, no MCP servers, and without user or project settings. It cannot run commands or open web pages. `.env` files are closed to it.
- Uses the user's own Claude sign-in and plan. API keys in Bimo's environment are not passed on.
- Asked per project. The question says that instructions and project files go to Anthropic.
- Changes are read from the disk; its own summary is labelled as unchecked. The step shows what it is doing ("Writing index.html").

**Commands** (`ProjectRunner.swift`)
- Every command is asked, with its exact text. It must be one line of at most 500 characters without hidden characters.
- Runs in macOS's sandbox. It can write only in the project and a temporary folder. It cannot read other user files, use the keychain, clipboard or screen, control or open apps, or signal other programs. Without this, code could use Bimo's own Accessibility permission.
- No network unless asked for with `network`, and the question says so. With network, Bimo's browser port stays closed. A server that an approved command opens may be reachable from the local network until the command ends; the sandbox cannot limit that.
- In a project that has a `.git` folder, its hooks and settings cannot be changed: Git would run them later, outside the sandbox.
- Ends after 10 minutes, on Stop, or when Bimo quits, together with the programs it started. A program that moves itself to another process group can outlive the command; it stays sandboxed.
- Servers and watch modes are refused, or stopped once they say they are listening and go quiet.
- Swift packages do not build in it (`swiftc` on single files does). Tools installed only in the home folder (nvm, bun) are not visible.
- `sandbox-exec` is marked deprecated by Apple but works on the macOS this was built on. If it stops working, commands fail rather than run without it.

**Preview** (`PreviewServer.swift`). A read-only server for one project on 127.0.0.1, only while the task runs. Hidden files are not served. The page is a normal web page: its scripts can use the web. Buttons and forms on pages of Bimo's own projects need only the usual "click and type" permission; in existing projects, anything that submits or deletes is asked each time, because the page may talk to real services.

**Honest results.** If the last command failed, or a page last opened with errors, the task cannot count as completed. Changed code goes back to "not run or tested".

## Claude skills (`ClaudeSkills`, tool `use_claude_skill`)

Bimo can have Claude Code carry out a skill the user installed for it, for example `brag`, which makes a launch video. Skills need commands, so this is the only place where Claude Code gets its command tool.

- **Which skills.** The user's own (`~/.claude/skills`, and those synced from claude.ai) and those of plugins that are switched on. `--restricted` leaves the user's own skills out, so a fresh copy is handed over as a plugin called `personal`.
- **Where.** In a folder of Bimo's Projects, or in a clean Git project if the skill has to change it. What the work is about is the `source`: Claude can read it, not change it. `source` is required, because without it Claude would invent things about a project it has not seen. Git projects whose name is in the request are found in the usual folders and named to the AI.
- **The walls** are Claude Code's own sandbox (also macOS's `sandbox-exec`), set by `ClaudeSkills.settings`:
  - Commands and file tools change only the project folder and Bimo's tools folder. They read those, the source and the skills, nothing else in the home folder. `.env` files and keys are closed, `.git` cannot be written.
  - Claude cannot run a command outside the sandbox (`allowUnsandboxedCommands` is off), and nothing runs if the sandbox cannot start.
  - Websites: a short list for programs and fonts (`usualSites`). Others must be named in `websites` and are shown in the question. Blocked ones are reported back. A listed website could still receive what Claude reads.
  - No web tools, MCP servers or hooks: those work outside the sandbox.
  - Downloaded programs are kept in `~/Library/Caches/DesktopBuddy/ClaudeSkills`, never in the user's own npm cache, where they could run later without walls.
- **This Mac's ports are open** to these commands, because video tools show their pages from a small local server. So Bimo's browser, where the user may be signed in, is closed first and stays closed until the skill ends. Other local servers of the user's can be reached.
- **Asked every time** (`claudeSkill`, a hard gate; Face ID on the iPhone). Single commands are not asked.
- **Ends** after 90 minutes, on Stop, or when Bimo quits, with everything it started.
- **Checked.** What was made is read from the disk. A video must open; its length, size and sound are reported.
- The installed Google Chrome does not start inside the sandbox. Tools that download their own headless browser work.

## Commit and push (`GitHub`, tool `commit_and_push`)

- **Only what the user saw.** The files are staged in a second index and written as a Git tree. The user sees every changed line, the repository, the branch, the message and earlier commits that would go up too, and is asked every time (`publishCode`, a hard gate; Face ID on the iPhone). After the yes everything is compared again; if anything changed, the user is asked again. The commit is made from that tree, so the project's own hooks do not run.
- **The sign-in stays away from the project.** Reading and committing run in the sandbox. The push runs outside it with the keychain sign-in (or `gh`), from an empty temporary repository that borrows the project's objects, so the project's Git settings, hooks and remote helpers have no effect. The address is always built from `owner/name` on github.com.
- **Refused:** passwords and keys (file names and added lines, in every commit on the way), Git LFS and other filters, a branch where GitHub has commits that this Mac does not, unfinished merges. Never with force.
- **Checked:** GitHub is asked for the branch afterwards.
- **Not possible yet:** pulling, merging, switching branches, making a new repository.

## Checks against false success

The AI's "completed" is compared with the journal (`TaskCheck`). It is refused once, with the reasons, when the user asked for Claude and `build_software` did not run, when a Claude skill was asked for and not used, when a video was asked for and there is no video file, when a change was asked for in a project and no file changed, or when a push was asked for and none worked. If the AI still says "completed", the task ends as partly done or failed, and the reasons are shown and remembered. A failed commit or push is made up for only by one that works, not by a command that just looks (`git status`).

## iPhone app (remote)

`BimoMobile/` is an iPhone app that gives tasks to this Mac, follows them and answers questions. It has no AI and runs nothing itself. Off by default: Settings, iPhone.

```
BimoMobile (BimoClient) ⇄ RemoteLink (TLS) ⇄ RemoteHost → AgentEngine + PermissionGate (unchanged)
```

- **Shared code** is in `Shared/`: messages (`RemoteProtocol`), the connection (`RemoteLink`), `TaskStatus`. `Remote.version` must match on both sides.
- **`RemoteHost`** watches the engine as a window does and sends what changed, at most four times a second. The details of a task are sent only while its screen is open.
- **Encryption.** TLS 1.2 with a pre-shared key per iPhone and an ephemeral key exchange (`ECDHE_PSK_WITH_CHACHA20_POLY1305`), by Network.framework. No certificates, no server in between. A connection that has no key ends before any message. After that the iPhone answers a one-time challenge with its key, so the Mac knows which iPhone it is.
- **Pairing.** The QR code holds the Mac's addresses and a key that works once, within 5 minutes and while the code is shown. The Mac then gives the iPhone a new key. Keys are in the Keychain of each device; the iPhone's stays out of backups.
- **Removing** an iPhone in Settings cuts it off at once. With the switch off, or with no iPhone paired and no code shown, the port (47133) is closed.
- **Permissions** are the same as on the Mac. "Always Allow" is not in the protocol. Questions that are asked every time need Face ID or the passcode on the iPhone.
- **Addresses.** `<name>.local`, the network address and the Tailscale address (100.64.0.0/10) are tried at the same time. The Mac sends its current addresses on every connection.
- **Tasks given offline** wait on the iPhone and are sent when the app is open and the Mac answers. Each has an id, so one sent twice starts one task.
- **Sleep.** While the app is open the Mac does not idle-sleep. A sleeping Mac cannot be reached, so `StayAwake` can keep it awake while it is plugged in (off by default; Settings on the Mac or Connection on the iPhone). Closing the lid still puts it to sleep.
- **Changing networks.** The iPhone asks for a sign of life every 15 s, and right away when its network changes. Without an answer it starts a new connection. Broken downloads go on where they stopped. A task is sent again under the same id, so it runs once.
- **Alerts with the app open.** The iPhone answers when a result or question has arrived. Without that answer (lost signal) the Mac sends the alert after all.
- **Seven days.** A free Apple account signs the app for 7 days. The app shows the date and warns 2 days before. `scripts/update-iphone.sh` renews it.
- **Files** (`RemoteFiles`, `FileFetcher`). The iPhone browses the home folder and fetches files, read only. The same path rules as for Bimo apply after links are followed (no credentials, no `~/Library`), and hidden items are left out. Each file comes over its own connection, continues after a break if it has not changed, and is not sent again if it is already there. Copies on the iPhone are deleted after 3 days. Every fetch is in the activity log. Settings, iPhone has a switch for it.
- **Replies.** A task can be a reply to an earlier one (`AgentTask.follows`). The AI then gets the earlier requests, answers, Bimo's own notes and file paths, not the old conversation. The iPhone shows such tasks as one conversation. A reply may go on in a project with changes that are not committed only if they are exactly the ones Bimo left.
- **Voice** (`Dictation`). Speech becomes text in the message field, on the iPhone where iOS can do that, otherwise by Apple. Nothing is sent before a tap on Send.
- **Alerts** (`PhoneAlerts`). A free Apple account has no push messages, so the Mac posts to a random topic on ntfy.sh while the iPhone app is closed. Off by default. The messages never say what a task is about.
- **Deleting history.** Finished tasks can be deleted one by one or all at once, on the iPhone and in the task window. This removes the task's folder in Bimo's support folder; files it made stay, and so does the activity log. Tasks that are not finished are refused, and one that finishes while the user is being asked is kept. Copies of Mac files on the iPhone are deleted separately (or by themselves after 3 days).
- **Results.** `finish_task` lists files the user asked to get in `outputs`; the iPhone shows pictures in the result and opens the others on a tap.

Build it with the `BimoMobile` scheme. With a free Apple account it runs for 7 days per install. `RemoteTests` run the iPhone's connection code against the real Mac side. Its pictures of Bimo come from the Mac's 3D character: `scripts/render-bimo.sh` makes them again. Screens without an iPhone: build for Mac Catalyst and run with `BIMO_EXAMPLE=home BIMO_SHOT=/path.png`.

## Safety

- **Paths.** Only inside the home folder. Never `~/Library`, `.ssh`, `.aws`, `.gnupg`, `.env*`, keys or certificates, even with approval. Also never: hidden items directly in the home folder (`.zshrc`, `.gitconfig`, `.claude`), and `.git` folders, because other programs run what is in them.
- **Opening files.** Scripts, apps, installers and shortcuts are not opened, only shown in Finder. `.py` files count as scripts.
- **Reading files.** Web page files are read as text without loading anything from the internet. Files over 100 MB, and Office files that unpack to more than 200 MB, are not read.
- **Approvals.** Reading and writing need approval per folder: once, for this task, or always. Bimo's own workspace is always allowed.
- **Questions** are shown on one line without invisible characters, so text from a page cannot disguise them.
- **Online providers** must use https when a key or data leaves the Mac.
- **Hard gates** (Trash, system settings, sending, submitting, publishing, buying) are asked every time and can never be remembered. Nothing is ever erased: removals go to the Trash, and nothing is overwritten unless asked.
- **Untrusted content.** File text is treated as data. The prompt says so, and the gates hold even if a model is fooled.
- **Secrets.** Secrets are redacted from logs, reports, step records and tool results sent to the model.
- **Quick popup** (`QuickTask.swift`). Opens under Bimo on a click or ⌃⌥B. It follows one task: request, current step, permission questions, result. If you close it while the task runs, it comes back for a question or the result, without taking the keyboard. Esc closes it. Clicks on Bimo are noticed with a global mouse monitor, so they still reach the menu bar under him.
- **Stop.** ⌃⌥. or Stop All cancels the running task within one step and pauses the queue. Pause keeps a task resumable.
- While a task runs, the Mac is kept from idle-sleeping.

## Testing

- **Unit tests.** `AgentEngineTests` (scripted provider, real files in a temporary home folder) and `AgentUnitTests` (formats, providers, paths, permissions, memory).
- **End-to-end.** Debug builds have a command-line runner that uses the real engine, tools and provider, with an approval policy given on the command line:

```bash
# Free and local (the default provider): BUDDY_AGENT_RUN="…" BUDDY_AGENT_MODEL=qwen3.5:4b …
BUDDY_AGENT_RUN="Organize ~/BimoTest/Downloads" BUDDY_AGENT_PROVIDER=openAICompatible \
BUDDY_AGENT_BASE_URL=https://openrouter.ai/api/v1 BUDDY_AGENT_MODEL=<model> BUDDY_AGENT_KEY_ENV=OPENROUTER_API_KEY \
BUDDY_AGENT_ALLOW=~/BimoTest BUDDY_AGENT_WORKSPACE=~/BimoTest/BimoWorkspace BUDDY_AGENT_STATE=~/BimoTest/_state \
"build/.../Desktop Buddy.app/Contents/MacOS/Desktop Buddy"
```

Other variables:

- `BUDDY_AGENT_STOP_AFTER=<s>` presses Stop All.
- `BUDDY_AGENT_RESUME=<task id>` resumes a saved task.
- `BUDDY_AGENT_WEB=1` approves browsing and clicking. Send, submit and buy stay denied unless `BUDDY_AGENT_ALLOW_SUBMIT=1`.
- `BUDDY_AGENT_BROWSER=window|hidden|headless` sets how Chrome runs (default `hidden`). The runner uses a separate profile inside its state folder.

- **Browser without AI.** `BUDDY_BROWSER_SMOKE="search:<query>|open:<url>|find:<word>|type:<field label>=<text>|click:<label>|download:<url>|shot:<name>"` runs the real browser tools step by step and prints what the AI would see.
- **Apps without AI.** Start the app with `open -n -W --env … --stdout <file>`, because from a terminal macOS checks the terminal's permission instead. `BUDDY_APP_SMOKE="allow:60|open:TextEdit|menu:File>New|type:text area=Hello|find:Hello"` runs the real app tools (needs Accessibility). `BUDDY_AGENT_APPS=TextEdit:Notes` approves apps in an AI run.
- **App tests.** `AppControlTests` cover the rules, the engine with a pretend app, and the real driver reading, clicking and typing in a window of the test process (which needs no permission).
- **Coding tests.** `ClaudeCodeTests` use a small script in place of Claude Code. `TEST_RUNNER_BUDDY_LIVE_CLAUDE=1 xcodebuild … test` also runs the real one, which uses a little of your plan. `ClaudeSkillTests.realWalls` is one of these: the real Claude Code tries to get out of the sandbox. Run it after changing the walls or updating Claude Code. In an AI run, `BUDDY_AGENT_CODE=1` approves it.
- **Hardening tests.** `HardeningTests`: hostile numbers, files and pages; lost connections, low memory, a disk that cannot be written; a 400-step task whose steps must stay under 0.1 s.
- **Browser tests.** `BrowserIntegrationTests` drive real headless Chrome against `Tests/Fixtures/TestSite`, served by Python's built-in web server. They cover a multi-step search → result → job page → application form flow; a submit click the user denies, confirmed from the server log that nothing was posted; a password field that is never typed into; an injected page; 404, refused-connection and PDF-download handling; new-window links; and cancelling a page load.
- **Screenshots.** `BUDDY_SNAPSHOT_UI=<dir>` also renders the task window and the Agent settings.

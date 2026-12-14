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
| `Agent/AI/` | `AIProvider` protocol and neutral message types; `AnthropicProvider` (Messages API, raw HTTP); `OpenAICompatibleProvider` (OpenAI, OpenRouter, Ollama, LM Studio); `AgentSettings` |
| `Agent/Engine/` | `AgentEngine` (queue, plan/act/verify loop, recovery, final report), `AgentPrompts`, `ActivityLog` |
| `Agent/Permissions/` | Categories, grants (once / this task / always, per folder), `PermissionGate` |
| `Agent/Security/` | `PathPolicy` (home folder only, credentials blocked), `Redactor`, `Keychain` |
| `Agent/Tasks/` | `AgentTask` with plan, step journal, outputs; `TaskReport`; `TaskStore` |
| `Agent/Tools/` | Tool protocol and the Phase 1 tools; DOCX/XLSX/PDF/CSV/Markdown/HTML writers, readers and checks; ZIP |
| `Agent/Memory/` | `AgentMemory`: long-term memory, kept apart from AI conversations |
| `Agent/Workspace/` | `~/Documents/Bimo` layout, one folder per task |
| `Agent/UI/` | Task window (tasks, outputs, activity, permissions) and the Settings tab |

The engine knows nothing about providers. Tools know nothing about AI. A new provider is one class that implements `complete(_:)`.

## Task lifecycle

`queued → running ⇄ waitingForPermission → completed | partial | failed | cancelled`, plus `paused` and `interrupted`, which can both be resumed. Tasks run one at a time.

- **Journal.** Each tool call is saved as `started` before it runs and updated after it. The conversation is saved after every turn, separately from the task.
- **Recovery.** At launch, tasks that were running become `interrupted`. On resume, every unanswered tool call is answered from the journal. A step that was `started` but never finished is checked on disk by the tool's `alreadyDone` check (for example: is the file gone from its source and present at its destination?), so nothing important is repeated.
- **Errors.** Rate limits, server errors and network failures are retried 3 times with backoff, then the task becomes `interrupted`. Bad keys and other permanent errors pause the task with the provider's message.
- **Budget.** Each task has a maximum number of tool calls and tokens. At the limit it pauses; Resume grants another allowance.

## Honesty rules enforced by code

- Every file-writing tool reads its output back: DOCX through two readers (our XML reader and AppKit's Word importer), PDF through PDFKit (pages and text), XLSX by checking sheets and rows. Only these checks set `verified`.
- `finish_task` is a claim. The engine checks every listed output on disk. A missing or unverified output turns "completed" into "partly done", with a note in the report.
- Report facts (steps, files, checks, failures) come from the journal. Only the summary, decisions and next steps come from the model.

## Safety

- **Paths.** Only inside the home folder. Never `~/Library`, `.ssh`, `.aws`, `.gnupg`, `.env*`, keys or certificates, even with approval.
- **Approvals.** Reading and writing need approval per folder: once, for this task, or always. Bimo's own workspace is always allowed.
- **Hard gates** (Trash, system settings, sending, submitting, publishing, buying) are asked every time and can never be remembered. Nothing is ever erased: removals go to the Trash, and nothing is overwritten unless asked.
- **Untrusted content.** File text is treated as data. The prompt says so, and the gates hold even if a model is fooled.
- **Secrets.** Secrets are redacted from logs, reports, step records and tool results sent to the model.
- **Stop.** ⌃⌥. or Stop All cancels the running task within one step and pauses the queue. Pause keeps a task resumable.
- While a task runs, the Mac is kept from idle-sleeping.

## Testing

- **Unit tests.** `AgentEngineTests` (scripted provider, real files in a temporary home folder) and `AgentUnitTests` (formats, providers, paths, permissions, memory).
- **End-to-end.** Debug builds have a command-line runner that uses the real engine, tools and provider, with an approval policy given on the command line:

```bash
BUDDY_AGENT_RUN="Organize ~/BimoTest/Downloads" BUDDY_AGENT_PROVIDER=openAICompatible \
BUDDY_AGENT_BASE_URL=https://openrouter.ai/api/v1 BUDDY_AGENT_MODEL=<model> BUDDY_AGENT_KEY_ENV=OPENROUTER_API_KEY \
BUDDY_AGENT_ALLOW=~/BimoTest BUDDY_AGENT_WORKSPACE=~/BimoTest/BimoWorkspace BUDDY_AGENT_STATE=~/BimoTest/_state \
"build/.../Desktop Buddy.app/Contents/MacOS/Desktop Buddy"
```

Other variables: `BUDDY_AGENT_STOP_AFTER=<s>` presses Stop All; `BUDDY_AGENT_RESUME=<task id>` resumes a saved task.
- **Screenshots.** `BUDDY_SNAPSHOT_UI=<dir>` also renders the task window and the Agent settings.

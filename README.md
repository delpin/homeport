<div align="center">

<img src="docs/icon.png" width="112" alt="">

# Homeport

**There's no place like 127.0.0.1**

The dev server manager built for working with AI agents.<br>
You and Claude Code, Codex or Cursor share one list of servers, ports, logs and git worktrees:<br>
you in a native Mac app, they over MCP.

[![CI](https://github.com/delpin/homeport/actions/workflows/ci.yml/badge.svg)](https://github.com/delpin/homeport/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/delpin/homeport)](https://github.com/delpin/homeport/releases/latest)
[![MCP server](https://img.shields.io/badge/MCP-server%20inside-8A2BE2)](#mcp-for-ai-agents)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
[![MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

[For AI agents](#made-for-ai-agents) · [Install](#install) · [What it does](#what-it-does) · [MCP](#mcp-for-ai-agents) · [Architecture](#architecture)

**English** · [Русский](README.ru.md) · [简体中文](README.zh-CN.md)

<img src="docs/en/demo.gif" width="820" alt="An agent starts two branches and runs the tests over MCP while the Homeport window updates live">

<sub>Real MCP calls, real window. Every row changes the moment your agent does something.</sub>

</div>

## Why

You have six projects, four terminals and one question: **what is running on port 3000?**

Then AI agents arrive. Each one starts its own dev server in the background, in its own worktree, and forgets about it. A week later your Mac is hosting a small data centre.

Homeport gives all of it one place to dock. You see every server, its port, branch and log, and stop it with one click. Your agents see the same list and use the same processes.

## Made for AI agents

| Without Homeport | With Homeport |
|---|---|
| The agent runs `npm run dev &` and the process outlives the chat | It calls `start_command`, and the server appears in your window |
| Port 3000 is busy, so the agent guesses: 3001, 3002, 3003… | It sees who holds the port and gets a free one with `new_instance` |
| Five sessions start five copies of the same server | `list_commands` shows the one that is already running, with its link |
| You paste stack traces from the terminal into the chat | The agent calls `read_log` and reads them itself |
| Parallel agents in worktrees fight over one port | Each worktree runs its own instance on its own port, side by side |
| The agent runs `kill -9` on whatever is in the way | Homeport lets it stop only what was started from Homeport. Anything else needs your click |

**One command to connect, nothing to explain.** Homeport tells every agent how to behave when it connects: check the list first, start servers here rather than in the background, stop only your own. You don't have to write rules for it in `CLAUDE.md` or `AGENTS.md`.

**One source of truth.** Structured answers with status, port and URL replace guesswork with `ps`, `lsof` and `curl`. The agent waits until the port is really open, so "running" means running.

**You stay in control.** Whatever an agent starts, stops or adds shows up in the window at once, even if it was started by another session.

```bash
claude mcp add --scope user homeport -- "$(brew --prefix)/bin/homeport" mcp
```

## Install

```bash
brew tap delpin/homeport https://github.com/delpin/homeport
brew trust delpin/homeport
brew install homeport
homeport
```

`brew trust` is Homebrew's own confirmation for third-party taps (Homebrew 6 and newer). The app comes prebuilt for Apple Silicon and Intel, so you don't need Xcode. `homeport` puts it into `~/Applications` and opens it.

<details>
<summary><b>Without Homebrew</b></summary>

**Download.** Take `Homeport.zip` from the [latest release](https://github.com/delpin/homeport/releases/latest) (Apple Silicon and Intel), unzip it and move the app to Applications. The app is not notarized by Apple yet, so macOS blocks the first launch: open *System Settings → Privacy & Security* and press *Open Anyway*.

**Build from source.** Needs Xcode or its Command Line Tools.

```bash
git clone https://github.com/delpin/homeport.git && cd homeport
./scripts/build.sh --install
```

</details>

<details>
<summary><b>Update and uninstall</b></summary>

Homeport updates itself. When a new version is out, you get a notification, and an **Update** button appears in the window and in the menu bar panel. One click downloads the release from GitHub, checks it, replaces the app and restarts it. *Homeport → Check for Updates…* looks right away.

Versions up to 1.2.0 cannot do that yet, so update them once by hand:

```bash
brew update && brew upgrade homeport && homeport
```

Running servers survive the update.

```bash
brew uninstall homeport && rm -rf ~/Applications/Homeport.app
```

Your list and logs stay in `~/Library/Application Support/Homeport`. Delete that folder too if you no longer need them.

</details>

> [!NOTE]
> The app speaks English, Russian and Simplified Chinese and follows the language of your Mac. To pick another one just for Homeport, open *System Settings → General → Language & Region → Applications*. Agents always get English.

## What it does

<img src="docs/en/main.png" width="820" alt="Main window: projects and worktrees on the left, commands with status, port and actions on the right">

| | |
|---|---|
| 🚢 **Every project in one window** | Status, port, start time and log for dev servers, tests, builds, games: anything you can type into a shell |
| 🌿 **Git worktrees as a tree** | Run the same command in any worktree. Create and remove worktrees, switch branches, commit, push and pull without leaving the window |
| 👯 **Second instance** | Run another copy on a random free port or on the one you choose |
| ⚓ **Menu bar panel** | Star the commands you use most and start, stop and open them from the menu bar. It also shows everything else that is running and frees any port you type in |
| 🔍 **"Port is busy", explained** | See which process holds the port and from which folder. Someone else's process is stopped only after you confirm |
| 🧹 **Clean stop** | The whole process tree goes down and the port is free again |
| ⬆️ **Updates itself** | Tells you about a new version and installs it in one click, without stopping your servers |
| 🔔 **Notifications** | A server is up (click to open it), tests passed, a command crashed |
| 🤖 **MCP server inside** | Seven tools for Claude Code, Codex, Cursor and any other MCP client. Works even when the window is closed |

### Favourites in the menu bar

Click the star next to a command, and it appears under the anchor in the menu bar, grouped by project, with every running worktree copy below it. The panel stays open while you work with it and does not pull the window to the front.

<img src="docs/en/tray.png" width="340" alt="Menu bar panel: favourite commands by project with ports and start and stop buttons, other running commands, a field to free a port">

- **Start and stop** a favourite or any of its copies with one click. The number next to the anchor shows how many commands are running.
- **Click a port** to open the site, **click a name** to see its log in the window.
- **Also running** lists everything else, including what your agents have started.
- **Free a port.** Something unknown sits on it? Type the number, see which process holds it and from which folder, and stop it. If a watchdog brings the process back, the panel tells you.
- **Stop All** stops everything started from Homeport, after asking once.

The anchor is there while Homeport is running, even with the window closed.

### Add a project in ten seconds

Drop a folder or a `package.json` onto the window. Homeport reads the scripts, detects npm, pnpm, yarn or bun from the lockfile, finds ports and suggests names. Untick what you don't need.

<img src="docs/en/import.png" width="560" alt="Import sheet: scripts from package.json with checkboxes, editable names and ports">

Not a Node project? Add any command by hand: a name, a folder, a shell line and, if it serves something, a port.

| Command | Port |
|---|---|
| `python3 manage.py runserver {port}` | 8000 |
| `docker compose up` | 8080 |
| `godot --path game` | |
| `cargo watch -x run` | 3000 |

`{port}` is replaced with the real port, so a second instance just works.

### Logs right there

<img src="docs/en/log.png" width="820" alt="Log panel under the list of commands">

### No more `lsof -i :3000`

<img src="docs/en/busy.png" width="260" alt="Dialog: port 3001 is held by Python from a known folder; stop it and start, or choose another port">

## MCP for AI agents

Connect once, and every session of every agent shares the same servers.

**Claude Code**

```bash
claude mcp add --scope user homeport -- "$(brew --prefix)/bin/homeport" mcp
```

**Codex**

```bash
codex mcp add homeport -- "$(brew --prefix)/bin/homeport" mcp
```

**Cursor and other clients**

```json
{
  "mcpServers": {
    "homeport": { "command": "/opt/homebrew/bin/homeport", "args": ["mcp"] }
  }
}
```

Installed without Homebrew? The command is `~/Applications/Homeport.app/Contents/MacOS/Homeport mcp`, with `~` written out as a full path.

### Tools

| Tool | What it does |
|---|---|
| `list_commands` | Projects and commands with status, port, branch, worktrees and whoever holds a busy port |
| `start_command` | Starts a command and waits for its port. Takes `worktree`, `new_instance` and `port` |
| `stop_command` | Stops the command with all its children and waits until the port is free |
| `read_log` | Last lines of the output |
| `add_command` | Adds a command, and a project if there is none yet |
| `update_command` | Changes a name, command line, folder or port |
| `delete_command` | Removes a stopped command from the list. Project files are never touched |

### Things to ask your agent

> *Is the storefront already running? If not, start it and give me the link.*

> *Start this worktree next to main so I can compare them.*

> *The API crashed. Read its log and fix it.*

> *Add all the useful scripts from this repo to Homeport.*

What an agent gets back:

```jsonc
// start_command { "id": "web", "worktree": "feature/new-checkout", "new_instance": true, "port": 5180 }
{
  "id": "2120c888",
  "port": 5180,
  "status": "running",
  "url": "http://localhost:5180",
  "worktree": "~/Developer/acme/storefront/.claude/worktrees/new-checkout"
}
```

### What agents cannot do

- Stop a process that was not started from Homeport. That takes a confirmation in the window.
- Commit, push, switch branches or remove worktrees. Git actions exist only in the window.

They can add and run shell commands, just as they can in a terminal. Connect only agents you would trust with one.

### Keep Claude Code in sync

Agents sometimes forget about MCP and run `npm run dev` in a terminal. A hook puts them back on track. Add it to `~/.claude/settings.json` (Homeport 1.4.0 or newer):

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash|Monitor|mcp__.*__(preview_start|run_in_terminal)",
        "hooks": [{ "type": "command", "command": "/opt/homebrew/bin/homeport hook", "timeout": 10 }]
      }
    ]
  }
}
```

| The agent | The hook |
|---|---|
| Starts a server from your list, in any worktree | Refuses and hands over the exact `start_command` call, or the link if it is already running |
| Starts a server that is not in the list | Lets it through and suggests `add_command` |
| Runs `kill`, `pkill` or `lsof … \| xargs kill` on something started from Homeport | Refuses and hands over the `stop_command` call |
| Does anything else, tests and builds included | Stays silent |

It reads the command text, so a server started inside a script goes unnoticed. If the service does not answer, nothing is blocked.

## Architecture

One small Swift binary plays every role. No Electron, no dependencies, no account, no telemetry. The only thing it goes online for is asking GitHub about a new version, four times a day.

```mermaid
flowchart TB
    you([You]) --> app["Window, SwiftUI"]
    agent([AI agents]) -->|stdio| mcp["homeport mcp"]
    app -->|Unix socket| engine["Background service<br/>runs, ports, git"]
    mcp -->|Unix socket| engine
    engine --> p1["npm run dev<br/>:5173"]
    engine --> p2["same, worktree<br/>:5180"]
    engine --> p3["npm test"]
    engine --- files[("list and logs")]
```

- **The service owns the processes.** The window and every MCP session are just clients, which is why they always agree. Close the window and the servers keep running.
- **It starts on demand** and exits on its own after two idle minutes. There is no login item.
- **Processes outlive the service.** Each command runs in its own session and writes straight to its log file. After an update the new service picks up what is already running.
- **Children are found by a mark in the environment**, not only by parent PID. A server that detached itself is still recognised and stopped: `SIGTERM` first, `SIGKILL` after six seconds.
- **Status comes from the system**, not from parsing output: a server is up when its process tree really listens on a port.
- **Everything stays local.** The socket and the data live in `~/Library/Application Support/Homeport`, readable only by you.

| Path | Contents |
|---|---|
| `Sources/Homeport` | Window, menu bar panel, sheets, notifications |
| `Sources/HomeportCore/Engine.swift` | Starting, stopping, tracking processes and ports |
| `Sources/HomeportCore/Daemon.swift`, `Wire.swift` | Service and its socket protocol |
| `Sources/HomeportCore/MCP.swift` | MCP server |
| `Sources/HomeportCore/Hook.swift`, `ShellText.swift` | Claude Code hook |
| `Sources/HomeportCore/Git.swift` | Branches and worktrees |
| `Sources/HomeportCore/Update.swift` | Finding and installing new versions |
| `Sources/HomeportCore/Language.swift` | Interface languages |
| `Tests` | Real processes, real ports, temporary repositories |

## Development

```bash
swift test --parallel      # tests use their own list and never touch yours
./scripts/build.sh         # build/Homeport.app
```

`HOMEPORT_HOME=/some/folder` gives you a separate list with its own service, handy for experiments.

Every text in the app is written in three languages side by side, `L("Stop", "Остановить", "停止")`, so a missing translation does not compile. To see the window in another language, run `build/Homeport.app/Contents/MacOS/Homeport -AppleLanguages "(zh-Hans)"`.

A release is a tag: `git tag v1.2.3 && git push origin v1.2.3`. GitHub Actions builds the app, publishes it and updates the Homebrew formula. Describe the changes in `docs/releases/v1.2.3.md` before tagging, and they become the release notes.

Ideas, bugs and pull requests are welcome in [issues](https://github.com/delpin/homeport/issues).

## License

[MIT](LICENSE)

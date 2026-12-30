<div align="center">

<img src="docs/icon.png" width="112" alt="">

# Homeport

**你的 localhost 母港**

为与 AI 智能体协作而生的开发服务器管理器。<br>
你和 Claude Code、Codex 或 Cursor 共用同一份服务器、端口、日志和 git worktree 列表：<br>
你用原生 Mac 应用，它们用 MCP。

[![CI](https://github.com/delpin/homeport/actions/workflows/ci.yml/badge.svg)](https://github.com/delpin/homeport/actions/workflows/ci.yml)
[![版本](https://img.shields.io/github/v/release/delpin/homeport?label=%E7%89%88%E6%9C%AC)](https://github.com/delpin/homeport/releases/latest)
[![MCP 服务器](https://img.shields.io/badge/MCP-%E5%86%85%E7%BD%AE%E6%9C%8D%E5%8A%A1%E5%99%A8-8A2BE2)](#面向-ai-智能体的-mcp)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
[![MIT](https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF%E8%AF%81-MIT-green)](LICENSE)

[为智能体打造](#为-ai-智能体打造) · [安装](#安装) · [功能](#功能) · [MCP](#面向-ai-智能体的-mcp) · [架构](#架构)

[English](README.md) · [Русский](README.ru.md) · **简体中文**

<img src="docs/zh/demo.gif" width="820" alt="智能体通过 MCP 启动两个分支并运行测试，Homeport 窗口实时更新">

<sub>真实的 MCP 调用，真实的窗口。智能体每做一步，列表立即更新。</sub>

</div>

## 为什么需要它

六个项目，四个终端，一个问题：**3000 端口上到底跑着什么？**

然后 AI 智能体来了。每个智能体都在自己的 worktree 里后台启动一个开发服务器，然后把它忘掉。一周之后，你的 Mac 就成了一座小型数据中心。

Homeport 让它们都停靠在同一个地方。每个服务器的端口、分支和日志一目了然，点一下就能停止。智能体看到的是同一份列表，用的是同一批进程。

## 为 AI 智能体打造

| 没有 Homeport | 有了 Homeport |
|---|---|
| 智能体执行 `npm run dev &`，对话结束了进程还在 | 它调用 `start_command`，服务器出现在你的窗口里 |
| 3000 端口被占用，智能体只能猜：3001、3002、3003…… | 它能看到谁占用了端口，并用 `new_instance` 获得空闲端口 |
| 五个会话启动了同一个服务器的五个副本 | `list_commands` 会显示已在运行的那个及其链接 |
| 你把终端里的报错粘贴到对话中 | 智能体调用 `read_log` 自己读取 |
| 多个 worktree 里的智能体争抢同一个端口 | 每个 worktree 在各自的端口上运行自己的实例，互不干扰 |
| 智能体对挡路的进程一律 `kill -9` | Homeport 只允许它停止从 Homeport 启动的进程，其他进程需要你点击确认 |

**一条命令接入，无需解释。** 智能体连接时，Homeport 会告诉它该怎么做：先查看列表，在这里而不是在后台启动服务器，只停止自己启动的。你不必在 `CLAUDE.md` 或 `AGENTS.md` 里写规则。

**唯一可信的信息来源。** 智能体直接得到包含状态、端口和 URL 的结构化结果，不必再用 `ps`、`lsof` 和 `curl` 猜测。它会等到端口真正打开，所以“运行中”就是真的在运行。

**一切由你掌控。** 智能体启动、停止或添加的任何内容都会立即显示在窗口中，即使是另一个会话做的。

```bash
claude mcp add --scope user homeport -- "$(brew --prefix)/bin/homeport" mcp
```

## 安装

```bash
brew tap delpin/homeport https://github.com/delpin/homeport
brew trust delpin/homeport
brew install homeport
homeport
```

`brew trust` 是 Homebrew 自身对第三方 tap 的确认步骤（Homebrew 6 及更高版本）。应用已为 Apple 芯片和 Intel 预先构建，不需要 Xcode。`homeport` 命令会把应用放入 `~/Applications` 并打开它。

<details>
<summary><b>不使用 Homebrew</b></summary>

**下载。** 从[最新版本](https://github.com/delpin/homeport/releases/latest)下载 `Homeport.zip`（支持 Apple 芯片和 Intel），解压后将应用移到“应用程序”。应用尚未经过 Apple 公证，因此 macOS 会阻止首次启动：请打开*系统设置 → 隐私与安全性*，点按*仍要打开*。

**从源码构建。** 需要 Xcode 或其 Command Line Tools。

```bash
git clone https://github.com/delpin/homeport.git && cd homeport
./scripts/build.sh --install
```

</details>

<details>
<summary><b>更新和卸载</b></summary>

Homeport 会自行更新。新版本发布时你会收到通知，窗口和菜单栏面板中也会出现 **更新** 按钮。点按一次，它就会从 GitHub 下载新版本、校验、替换应用并重新启动。想立即检查，请选择 *Homeport → 检查更新…*。

1.2.0 及更早的版本还没有这个功能，需要手动更新一次：

```bash
brew update && brew upgrade homeport && homeport
```

更新不会中断正在运行的服务器。

```bash
brew uninstall homeport && rm -rf ~/Applications/Homeport.app
```

列表和日志会保留在 `~/Library/Application Support/Homeport`。如果不再需要，请一并删除该文件夹。

</details>

> [!NOTE]
> 应用支持简体中文、英文和俄文，并跟随 macOS 的语言。如果只想为 Homeport 选择其他语言，请打开*系统设置 → 通用 → 语言与地区 → 应用程序*。智能体收到的始终是英文。

## 功能

<img src="docs/zh/main.png" width="820" alt="主窗口：左侧是项目和 worktree，右侧是命令及其状态、端口和操作">

| | |
|---|---|
| 🚢 **所有项目集中在一个窗口** | 开发服务器、测试、构建、游戏的状态、端口、启动时间和日志：凡是能在终端里输入的命令都可以 |
| 🌿 **树状显示 git worktree** | 在任意 worktree 中运行同一个命令。创建和删除 worktree、切换分支、提交、推送和拉取，都不必离开窗口 |
| 👯 **第二个实例** | 在随机空闲端口或你指定的端口上再运行一份 |
| ⚓ **菜单栏面板** | 为常用命令加星标，即可在菜单栏中启动、停止和打开它们。面板还会显示其他正在运行的命令，并能释放你输入的任意端口 |
| 🔍 **说清楚端口被谁占用** | 看到是哪个进程、从哪个文件夹占用了端口。不是从这里启动的进程，只有在你确认后才会停止 |
| 🧹 **彻底停止** | 整个进程树一起结束，端口重新空闲 |
| ⬆️ **自动更新** | 有新版本时提醒你，点按一次即可安装，服务器不会停止 |
| 🔔 **通知** | 服务器已启动（点按即可打开）、测试通过、命令崩溃 |
| 🤖 **内置 MCP 服务器** | 为 Claude Code、Codex、Cursor 及其他任何 MCP 客户端提供七个工具。窗口关闭时也能使用 |

### 菜单栏中的收藏

点按命令旁边的星标，它就会出现在菜单栏的船锚图标下：按项目分组，并列出在各个 worktree 中运行的副本。操作时面板保持打开，也不会把窗口带到前面。

<img src="docs/zh/tray.png" width="340" alt="菜单栏面板：按项目分组的收藏命令及其端口和启动、停止按钮，其他正在运行的命令，以及用于释放端口的输入框">

- **启动和停止**：点按一次即可操作收藏的命令或它的任意副本。船锚旁的数字表示正在运行的命令数量。
- **点按端口**打开网站，**点按名称**在窗口中查看日志。
- **其他运行中**列出其余所有命令，包括智能体启动的命令。
- **释放端口**：端口被陌生进程占用？输入端口号，查看是哪个进程、来自哪个文件夹，然后停止它。如果进程又被自动拉起，面板会告诉你。
- **全部停止**会停止从 Homeport 启动的所有命令，并会先询问一次。

只要 Homeport 在运行，船锚图标就会显示，即使窗口已关闭。

### 十秒添加一个项目

把文件夹或 `package.json` 拖到窗口上。Homeport 会读取脚本，根据 lock 文件识别 npm、pnpm、yarn 或 bun，找出端口并建议名称。取消勾选不需要的即可。

<img src="docs/zh/import.png" width="560" alt="导入界面：package.json 中的脚本，带有复选框、可编辑的名称和端口">

不是 Node 项目？可以手动添加任何命令：名称、文件夹、命令行，如果是服务器再加上端口。

| 命令 | 端口 |
|---|---|
| `python3 manage.py runserver {port}` | 8000 |
| `docker compose up` | 8080 |
| `godot --path game` | |
| `cargo watch -x run` | 3000 |

`{port}` 会替换为实际端口，因此第二个实例可以直接运行。

### 日志就在手边

<img src="docs/zh/log.png" width="820" alt="命令列表下方的日志面板">

### 告别 `lsof -i :3000`

<img src="docs/zh/busy.png" width="260" alt="对话框：端口 3001 被某个已知文件夹中的 Python 占用，可以停止它并启动，或选择其他端口">

## 面向 AI 智能体的 MCP

只需接入一次，所有智能体的所有会话就能共用同一批服务器。

**Claude Code**

```bash
claude mcp add --scope user homeport -- "$(brew --prefix)/bin/homeport" mcp
```

**Codex**

```bash
codex mcp add homeport -- "$(brew --prefix)/bin/homeport" mcp
```

**Cursor 及其他客户端**

```json
{
  "mcpServers": {
    "homeport": { "command": "/opt/homebrew/bin/homeport", "args": ["mcp"] }
  }
}
```

没有通过 Homebrew 安装？命令是 `~/Applications/Homeport.app/Contents/MacOS/Homeport mcp`，其中 `~` 需要写成完整路径。

### 工具

| 工具 | 作用 |
|---|---|
| `list_commands` | 项目和命令，以及状态、端口、分支、worktree 和占用端口的进程 |
| `start_command` | 启动命令并等待端口打开。支持 `worktree`、`new_instance` 和 `port` |
| `stop_command` | 停止命令及其所有子进程，并等待端口释放 |
| `read_log` | 输出的最后几行 |
| `add_command` | 添加命令，如果项目还不存在则一并创建 |
| `update_command` | 修改名称、命令行、文件夹或端口 |
| `delete_command` | 从列表中移除已停止的命令，绝不改动项目文件 |

### 可以这样对智能体说

> *商城前端已经在运行了吗？没有的话启动它，把链接给我。*

> *把这个 worktree 和 main 同时启动，我想对比一下。*

> *API 崩溃了。看看日志，把它修好。*

> *把这个仓库里有用的脚本都添加到 Homeport。*

智能体得到的结果：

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

### 智能体不能做什么

- 停止不是从 Homeport 启动的进程。这需要在窗口中确认。
- 提交、推送、切换分支或删除 worktree。git 操作只能在窗口中进行。

它们可以添加并运行 shell 命令，就像在终端里一样。请只接入你放心让其使用终端的智能体。

### 让 Claude Code 保持同步

智能体有时会忘记 MCP，直接在终端里运行 `npm run dev`。这个钩子会把它们带回来。请将其添加到 `~/.claude/settings.json`（需要 Homeport 1.4.0 或更高版本）：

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

| 智能体 | 钩子 |
|---|---|
| 启动列表中的服务器，包括在 worktree 中 | 拒绝，并给出现成的 `start_command` 调用；如果已在运行，则给出链接 |
| 启动不在列表中的服务器 | 放行，并建议使用 `add_command` |
| 用 `kill`、`pkill` 或 `lsof … \| xargs kill` 停止从 Homeport 启动的进程 | 拒绝，并给出现成的 `stop_command` 调用 |
| 其他操作，包括测试和构建 | 不作声 |

钩子只读取命令文本，因此无法发现脚本内部启动的服务器。如果服务没有响应，它不会阻止任何操作。

## 架构

一个小巧的 Swift 程序，承担所有角色。没有 Electron，没有第三方依赖，不需要账号，没有遥测。它只为一件事联网：每天四次向 GitHub 查询是否有新版本。

```mermaid
flowchart TB
    you([你]) --> app["窗口，SwiftUI"]
    agent([AI 智能体]) -->|stdio| mcp["homeport mcp"]
    app -->|Unix 套接字| engine["后台服务<br/>运行、端口、git"]
    mcp -->|Unix 套接字| engine
    engine --> p1["npm run dev<br/>:5173"]
    engine --> p2["同一命令，worktree<br/>:5180"]
    engine --> p3["npm test"]
    engine --- files[("列表和日志")]
```

- **进程归服务所有。** 窗口和每个 MCP 会话都只是客户端，所以看到的内容始终一致。关闭窗口后，服务器继续运行。
- **按需启动**，空闲两分钟后自行退出。没有登录项。
- **进程比服务活得更久。** 每个命令都在自己的会话中运行，并直接写入日志文件。更新之后，新服务会接管已在运行的进程。
- **通过环境变量中的标记查找子进程**，而不仅仅依靠父进程 PID。自行脱离的服务器仍能被识别和停止：先发送 `SIGTERM`，六秒后发送 `SIGKILL`。
- **状态来自系统**，而不是解析输出：只有当进程树真正监听端口时，服务器才算已启动。
- **一切都留在本地。** 套接字和数据位于 `~/Library/Application Support/Homeport`，只有你能读取。

| 路径 | 内容 |
|---|---|
| `Sources/Homeport` | 窗口、菜单栏面板、表单、通知 |
| `Sources/HomeportCore/Engine.swift` | 启动、停止、跟踪进程和端口 |
| `Sources/HomeportCore/Daemon.swift`、`Wire.swift` | 服务及其套接字协议 |
| `Sources/HomeportCore/MCP.swift` | MCP 服务器 |
| `Sources/HomeportCore/Hook.swift`、`ShellText.swift` | Claude Code 钩子 |
| `Sources/HomeportCore/Git.swift` | 分支和 worktree |
| `Sources/HomeportCore/Update.swift` | 查找并安装新版本 |
| `Sources/HomeportCore/Language.swift` | 界面语言 |
| `Tests` | 真实的进程、真实的端口、临时仓库 |

## 开发

```bash
swift test --parallel      # 测试使用自己的列表，不会改动你的
./scripts/build.sh         # build/Homeport.app
```

`HOMEPORT_HOME=/some/folder` 会使用独立的列表和独立的服务，便于试验。

应用中的每条文本都同时写有三种语言：`L("Stop", "Остановить", "停止")`，缺少翻译就无法通过编译。要查看其他语言的窗口，请运行 `build/Homeport.app/Contents/MacOS/Homeport -AppleLanguages "(en)"`。

发布版本就是打标签：`git tag v1.2.3 && git push origin v1.2.3`。GitHub Actions 会构建应用、发布版本并更新 Homebrew formula。打标签前，请在 `docs/releases/v1.2.3.md` 中写明改动，它会成为发布说明。

欢迎在 [issues](https://github.com/delpin/homeport/issues) 中提出想法、报告问题或提交 pull request。

## 许可证

[MIT](LICENSE)

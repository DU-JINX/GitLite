# GitLite

GitLite 是一款独立的 IDEA 风格原生桌面 Git 工作台，支持 macOS 与 Windows。

它的设计初衷，是把 IntelliJ IDEA 中成熟、高效的 Git 工作流从 IDE 中独立出来，
让分支管理、提交历史、工作区变更和常用 Git 操作不再依赖特定开发环境。选择一个
工作区，即可在同一界面中集中管理其中的多个 Git 仓库。

它不是要隐藏 Git，也不是要用一套私有状态代替 Git。所有界面操作都对应真实的
Git 命令，底部终端则作为完整能力的补充，让可视化操作和命令行始终使用同一份
仓库状态。

macOS 版使用 SwiftUI、AppKit 和 Swift Concurrency 构建；Windows 版使用
.NET 8 与 WPF 构建。两个版本都直接调用系统 Git，不依赖 WebView 或 Node.js。

项目当前版本为 `0.3.1`，最低支持 macOS 14 或 Windows 10。

## 平台版本

| 平台 | 技术栈 | 发布包 | 状态 |
| --- | --- | --- | --- |
| macOS | SwiftUI + AppKit | `GitLite-macOS-universal.zip` | 完整版，兼容 Intel 与 Apple Silicon |
| Windows | .NET 8 + WPF | `GitLite-Windows-x64.zip` | 原生版，发布包自带 .NET 运行时 |

Windows 0.3.1 以 macOS 版为唯一界面基准，对齐窗口顶栏、真实矢量图标、三栏比例、
仓库列表、分支操作栏与层级树、日志/变更双页签、真实多轨道提交图和底部折叠终端，
同时支持浅色/深色主题及本地背景图。Windows 端提供工作区扫描、仓库切换、状态与 Diff、
Stage/Unstage、提交、分支切换与管理、Pull/Push、提交筛选和受仓库边界保护的 Git
终端；macOS 版继续提供下文列出的完整高级工作流。

## 设计目标

- **独立 Git 工作台**：将常用 Git 能力从 IDE 中独立出来，不依赖特定开发环境
- **多仓库统一管理**：通过一个工作区发现、查看和切换多个本地 Git 仓库
- **延续 IDEA 使用习惯**：保留熟悉的分支树、提交图谱、变更分组、Diff 和
  提交流程，降低切换工具的学习成本
- **界面与命令行一致**：所有状态来自真实 Git 输出，界面操作和底部终端执行
  同一套 Git 命令，不使用模拟结果或假数据兜底
- **原生且轻量**：专注 Git 工作流，不扩展成臃肿的项目管理平台
- **大仓库仍可用**：命令异步执行，并限制扫描并发、终端历史和 Diff 输出，
  避免阻塞主界面

## 功能

### 工作区与仓库

- 选择一个工作区，自动发现最多 6 层目录内的 Git 仓库
- 搜索、收藏和快速切换仓库
- 展示当前分支、上游、领先/落后提交数和变更文件数
- 在 Finder 中打开仓库
- 记忆上次工作区、仓库收藏和折叠栏快捷关键字
- 监听仓库文件变化并合并刷新事件，无需高频轮询

### 提交历史

- 展示提交图谱、分支/标签装饰、作者、时间、哈希和提交信息
- 按关键字、正则表达式、大小写、作者、日期和相对路径筛选
- 按最新或最早顺序查看提交
- 跳转到提交哈希、分支或标签
- 从指定提交新建分支或标签
- 支持 Detached HEAD 签出、Cherry-pick 和 Revert

### 分支、远程与工作树

- 浏览本地分支、远程分支和标签
- 按目录组织分支，支持搜索、收藏和“我的分支”筛选
- Fetch、Pull、Push、签出和创建跟踪分支
- 新建、重命名和安全删除本地分支
- 删除远程分支
- Merge、Rebase、更新分支及与当前分支/工作树比较
- 从指定分支创建 Git Worktree

### 工作区变更与提交

- 区分已暂存、更改、未跟踪和忽略的内容
- 按目录或模块组织文件，可展开、折叠和搜索
- Stage、Unstage、Stage All、Discard 和 Stash
- 分别查看暂存区与工作区 Diff
- 普通提交、Amend 以及提交后推送
- 复用最近的提交信息，并展示当前 Git 作者身份

### Git 终端

- 界面操作和手动命令共享同一套真实命令记录
- 流式展示标准输出、错误输出和退出码
- 支持输入 `status`、`git pull` 等 Git 子命令
- 支持带空格、引号和转义字符的参数
- 可终止当前命令，并在结束后重新读取仓库状态
- 命令始终作用于当前仓库，不允许通过 `-C`、`--git-dir`、
  `--work-tree` 或 `--exec-path` 改写目标

### 界面

- 原生深色/浅色主题
- 自定义本地背景图、可见度和模糊度
- 仓库栏、分支栏、变更栏和终端均可调整尺寸
- 成功提示、可展开的完整错误信息和一键复制

## 环境要求

### macOS

- macOS 14.0 或更高版本
- Xcode 15.3 或兼容 Swift 5.10 的 Command Line Tools
- 系统 Git

检查本机环境：

```bash
swift --version
git --version
```

GitLite 不提供交互式凭据输入。Fetch、Pull 和 Push 使用当前系统 Git 配置，
请提前配置 SSH Key、Keychain Credential Helper 或其他非交互式认证方式。

### Windows

- Windows 10 1809 或更高版本（64 位）
- Git for Windows
- 从源码构建时需要 .NET 8 SDK；Release 压缩包无需单独安装 .NET

Windows 版同样使用现有 Git Credential Manager 或 SSH 配置，不会弹出自定义
凭据输入框。

## 本地运行

macOS：

在仓库根目录执行：

```bash
swift run GitLite
```

首次启动后点击“选择工作区”，选择包含一个或多个 Git 仓库的目录。GitLite
会记住该目录，下次启动时自动恢复。

Windows：

```powershell
dotnet run --project Windows/GitLite.Windows/GitLite.Windows.csproj
```

## 构建

macOS 调试与 Release 构建：

调试构建：

```bash
swift build
```

Release 构建：

```bash
swift build -c release
```

编译后的命令行构建产物位于 `.build/release/GitLite`。如果需要标准 macOS
App Bundle，请使用项目自带的打包脚本。

Windows Release 构建：

```powershell
dotnet build Windows/GitLite.Windows/GitLite.Windows.csproj --configuration Release
```

## 打包与安装

### macOS

只生成分发产物，不影响已经安装或正在运行的 GitLite：

```bash
./scripts/package_app.sh
```

输出：

- `dist/GitLite.app`
- `dist/GitLite-macOS-<架构>.zip`

脚本会构建 Release、创建 App Bundle、执行本地签名，并校验 App 与 ZIP
解压后的签名和完整性。压缩包架构跟随当前构建机器。

明确替换 `/Applications/GitLite.app`：

```bash
./scripts/package_app.sh --install
open /Applications/GitLite.app
```

`--install` 会在产物全部校验通过后退出正在运行的已安装版本，再执行带回滚
保护的替换；默认打包不会退出或覆盖应用。当前脚本使用本地临时签名，不包含
Apple Developer ID 签名或公证流程。

CI 发布时会设置 `GITLITE_UNIVERSAL=1`，生成同时包含 `arm64` 和 `x86_64`
架构的 macOS 通用应用。

### Windows

```powershell
./scripts/package_windows.ps1
```

输出 `dist/GitLite-Windows-x64.zip`。压缩包中的 `GitLite.exe` 是自包含单文件
程序，不要求目标电脑预装 .NET；仍需安装 Git for Windows。脚本会在打包后
解压检查 `GitLite.exe`，避免上传不完整产物。

推送 `v*` 标签会触发 `.github/workflows/release.yml`，分别在 GitHub macOS 与
Windows Runner 上构建、校验并把两个 ZIP 附加到同一个 GitHub Release。

## 安全边界

- 所有 Git 操作都通过参数数组调用 macOS `/usr/bin/git` 或 Windows `git.exe`，
  不会把输入交给 Shell
- 外部继承的仓库重定向变量和 Git 配置注入变量会在启动子进程前移除
- Git 编辑器和终端凭据提示被禁用，避免后台命令挂起等待不可见输入
- 同一时间只执行一个会修改仓库的 Git 命令
- 命令失败时保留 Git 的真实错误，不伪造成功状态
- 单个界面 Diff 最多保留约 2 MB，超出部分会明确标记为截断
- 取消或超时会清理 Git 进程及其后代进程，并刷新真实仓库状态

> [!WARNING]
> 回滚已跟踪文件会丢弃工作区修改；删除未跟踪或忽略的文件/目录属于永久删除，
> 无法通过 Git 恢复。执行前请确认目标内容。

## 项目结构

```text
.
├── Package.swift
├── Resources/
│   └── Info.plist
├── Sources/GitLite/
│   ├── App/          # 应用入口与生命周期
│   ├── Models/       # 仓库、分支、提交、变更和终端模型
│   ├── Services/     # Git 调用、流式进程、工作区扫描和文件监听
│   ├── ViewModels/   # 应用状态、命令编排与刷新协调
│   └── Views/        # SwiftUI 界面与主题组件
├── Windows/
│   ├── GitLite.Windows/             # WPF 应用、Git 服务与工作区扫描
│   └── GitLite.Windows.SmokeTests/  # Windows Git 集成冒烟测试
├── .github/workflows/
│   ├── build.yml                    # 分支与 PR 双平台构建
│   └── release.yml                  # 标签触发的双平台 Release
└── scripts/
    ├── package_app.sh
    └── package_windows.ps1
```

## 技术实现

macOS：

- Swift Package Manager
- SwiftUI + AppKit
- Swift Concurrency
- `Process` + `/usr/bin/git`
- macOS FSEvents
- 本地 `UserDefaults` 持久化界面偏好

Windows：

- .NET 8 + WPF
- `ProcessStartInfo.ArgumentList` 参数化调用 Git for Windows
- 异步进程、超时与进程树取消
- `%APPDATA%/GitLite/settings.json` 持久化最近工作区
- 自包含单文件发布，不要求目标机器预装 .NET

GitLite 只读取和修改用户明确选择的本地 Git 仓库，不包含后端服务、数据库或
遥测组件。

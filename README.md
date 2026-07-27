# GitLite

GitLite 是一个面向 macOS 的原生轻量 Git 管理工具。它使用 SwiftUI 构建界面，并通过参数数组直接调用系统 Git，不经过 Shell。

## 当前能力

- 选择工作区并自动发现其中的 Git 仓库
- 展示当前分支、本地分支、远程分支、上游、领先和落后提交数
- 提交历史、工作区变更、逐文件 Diff
- Fetch、Pull、Push、Stage、Unstage、Discard、Commit、分支切换/新建/删除
- Git 命令中心：支持直接执行任意 `git` 子命令
- 黑色/白色主题
- 自定义本地背景图、背景透明度与模糊度
- 手动刷新优先，不使用高频轮询

## 构建

```bash
swift build -c release
./scripts/package_app.sh
```

可直接运行的应用位于 `dist/GitLite.app`，适合复制和分享的压缩包位于
`dist/GitLite-macOS-<架构>.zip`。默认打包不会退出或覆盖已安装应用；需要明确
替换 `/Applications/GitLite.app` 时使用：

```bash
./scripts/package_app.sh --install
```

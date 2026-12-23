import AppKit
import SwiftUI

/// 展示界面操作和手动 Git 命令的可折叠底部终端。
struct GitTerminalPanel: View {
    /// 所在内容区的总高度；面板最大高度按其比例约束。
    var containerHeight: CGFloat = .infinity

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isInputFocused: Bool
    @AppStorage("gitTerminalToolWindowExpanded") private var isExpanded = false
    @AppStorage("gitTerminalHeight") private var terminalHeight = 188.0
    @ViewState private var dragStartHeight: Double?
    /// 拖动期间实时更新的终端高度，仅在拖动结束时写回持久化存储。
    @ViewState private var liveTerminalHeight: Double?
    @ViewState private var isResizeCursorPushed = false

    private let minimumTerminalHeight = 150.0
    private let absoluteMaximumTerminalHeight = 640.0
    /// 内容区必须为工作区保留的最小高度。
    private let reservedWorkspaceHeight = 220.0

    /// 结合固定上限和容器高度得到的真实最大高度。
    private var maximumTerminalHeight: Double {
        guard containerHeight.isFinite else {
            return absoluteMaximumTerminalHeight
        }
        return max(
            minimumTerminalHeight,
            min(
                absoluteMaximumTerminalHeight,
                Double(containerHeight) - reservedWorkspaceHeight
            )
        )
    }

    /// 限制在可用范围内的当前终端高度。
    private var currentTerminalHeight: CGFloat {
        CGFloat(
            min(
                max(liveTerminalHeight ?? terminalHeight, minimumTerminalHeight),
                maximumTerminalHeight
            )
        )
    }

    /// 终端主背景色。
    private var terminalBackground: Color {
        ThemePalette(scheme: colorScheme).background
            .opacity(model.hasCustomBackground ? 0.96 : 1)
    }

    /// 终端标题和输入区域背景色。
    private var terminalChrome: Color {
        ThemePalette(scheme: colorScheme).panelStrong
    }

    /// 终端主要文本色。
    private var terminalPrimaryText: Color {
        ThemePalette(scheme: colorScheme).primaryText
    }

    /// 终端次要文本色。
    private var terminalSecondaryText: Color {
        ThemePalette(scheme: colorScheme).secondaryText
    }

    /// 终端强调色。
    private var terminalAccent: Color {
        ThemePalette(scheme: colorScheme).accent
    }

    /// 终端成功状态色。
    private var terminalSuccess: Color {
        ThemePalette(scheme: colorScheme).success
    }

    /// 终端失败状态色。
    private var terminalDanger: Color {
        ThemePalette(scheme: colorScheme).danger
    }

    var body: some View {
        VStack(spacing: 0) {
            if isExpanded {
                terminalResizeHandle()
            }
            terminalHeader()
            if isExpanded {
                terminalContent()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(height: isExpanded ? currentTerminalHeight : 36)
        .background(terminalBackground)
        .overlay(alignment: .top) {
            terminalAccent.opacity(0.50).frame(height: 1)
        }
        .clipped()
        .animation(.easeInOut(duration: 0.16), value: isExpanded)
    }

    /// 构建终端顶部可上下拖动的高度调整区域。
    ///
    /// - Returns: 带可见抓手和上下调整光标的拖动区域。
    private func terminalResizeHandle() -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
            Capsule()
                .fill(ThemePalette(scheme: colorScheme).border)
                .frame(width: 42, height: 3)
        }
        .frame(height: 8)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged(updateTerminalHeight)
                .onEnded(finishTerminalResize)
        )
        .onHover(perform: updateResizeCursor)
        .onDisappear(perform: resetResizeCursor)
        .help("上下拖动调整终端高度")
    }

    /// 构建紧凑的终端标题栏以及折叠、状态和清空操作。
    ///
    /// - Returns: 固定显示在工作区底部的终端标题栏。
    private func terminalHeader() -> some View {
        HStack(spacing: 8) {
            Button(action: toggleTerminal) {
                HStack(spacing: 7) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 21, height: 21)
                        .background(terminalAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Text("终端")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(terminalPrimaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "收起 Git 终端" : "展开 Git 终端")

            if isExpanded, let repository = model.selectedRepository {
                Text("\(repository.name)  ·  \(repository.currentBranch)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(terminalSecondaryText)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(
                        ThemePalette(scheme: colorScheme).selection.opacity(0.72)
                    )
                    .clipShape(Capsule())
            } else if let lastEntry = model.terminalEntries.last {
                Text(lastEntry.command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(terminalSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("真实 Git 命令与输出")
                    .font(.system(size: 11))
                    .foregroundStyle(terminalSecondaryText)
            }

            Spacer(minLength: 8)

            terminalStatus()

            if model.isRunningCommand {
                Button {
                    model.cancelRunningCommand()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(terminalDanger)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("终止当前 Git 命令")
            }

            if isExpanded, !model.terminalEntries.isEmpty {
                Button {
                    model.clearTerminalHistory()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(terminalSecondaryText)
                .disabled(model.isRunningCommand)
                .help("清空终端输出")
            }

            Button(action: toggleTerminal) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(terminalSecondaryText)
            .help(isExpanded ? "收起 Git 终端" : "展开 Git 终端")
        }
        .padding(.horizontal, 9)
        .frame(height: 36)
        .background(terminalChrome)
    }

    /// 构建标题栏中的最近命令状态。
    ///
    /// - Returns: 运行中、成功或失败状态；无历史时不展示内容。
    @ViewBuilder
    private func terminalStatus() -> some View {
        if model.isRunningCommand {
            ProgressView()
                .controlSize(.small)
                .tint(terminalAccent)
            Text("执行中")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(terminalSecondaryText)
        } else if let exitCode = model.terminalEntries.last?.exitCode {
            HStack(spacing: 5) {
                Circle()
                    .fill(exitCode == 0 ? terminalSuccess : terminalDanger)
                    .frame(width: 6, height: 6)
                Text(exitCode == 0 ? "成功" : "失败 · \(exitCode)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        exitCode == 0 ? terminalSuccess : terminalDanger
                    )
            }
        }
    }

    /// 构建展开后的命令历史和输入区域。
    ///
    /// - Returns: 可滚动输出以及固定在底部的命令输入框。
    private func terminalContent() -> some View {
        VStack(spacing: 0) {
            terminalHistory()
            terminalInputBar()
        }
    }

    /// 构建终端命令历史，并在新增或完成命令后滚动到底部。
    ///
    /// - Returns: 支持选择复制文本的命令输出列表。
    private func terminalHistory() -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if model.terminalEntries.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "command")
                                .foregroundStyle(terminalAccent)
                            Text("执行界面操作，或在下方输入 Git 子命令")
                                .foregroundStyle(terminalSecondaryText)
                        }
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(model.terminalEntries) { entry in
                            terminalEntry(entry)
                                .id(entry.id)
                        }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .textSelection(.enabled)
            .background(terminalBackground)
            .onChange(of: model.terminalEntries.count) { _, _ in
                scrollToLatestEntry(using: proxy)
            }
            .onChange(of: model.terminalEntries.last?.exitCode) { _, _ in
                scrollToLatestEntry(using: proxy)
            }
            .onChange(of: model.terminalEntries.last?.revision) { _, _ in
                scrollToLatestEntry(using: proxy)
            }
        }
    }

    /// 构建一条命令、输出和退出状态。
    ///
    /// - Parameter entry: 需要展示的终端历史记录。
    /// - Returns: 使用等宽字体呈现的单条终端记录。
    private func terminalEntry(_ entry: GitTerminalEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(terminalEntryColor(entry))
                .frame(width: 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(entry.startedAt.formatted(date: .omitted, time: .standard))
                    Text(entry.repositoryName)
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(terminalSecondaryText)

                Text("❯ \(entry.command)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(terminalAccent)

                if !entry.output.isEmpty {
                    GitTerminalEntryOutputView(
                        output: entry.output,
                        revision: entry.revision,
                        isRunning: entry.isRunning,
                        textColor: entry.exitCode == nil || entry.exitCode == 0
                            ? terminalPrimaryText
                            : terminalDanger
                    )
                }

                if entry.isRunning {
                    Text("正在执行…")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(terminalSecondaryText)
                } else if entry.output.isEmpty {
                    Text("(无输出)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(terminalSecondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 根据命令执行状态返回终端记录左侧颜色。
    ///
    /// - Parameter entry: 需要判断状态的终端记录。
    /// - Returns: 运行、成功或失败对应的颜色。
    private func terminalEntryColor(_ entry: GitTerminalEntry) -> Color {
        guard let exitCode = entry.exitCode else {
            return terminalAccent
        }
        return exitCode == 0 ? terminalSuccess : terminalDanger
    }

    /// 构建直接执行 Git 子命令的紧凑输入栏。
    ///
    /// - Returns: 支持回车提交和按钮运行的输入区域。
    private func terminalInputBar() -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Text("❯")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(terminalAccent)
                TextField(
                    "",
                    text: $model.terminalInput,
                    prompt: Text("输入 Git 子命令，例如 status 或 git pull")
                        .foregroundStyle(terminalSecondaryText)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(terminalPrimaryText)
                .focused($isInputFocused)
                .onSubmit {
                    runTerminalInput()
                }
                .disabled(model.selectedRepository == nil)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(ThemePalette(scheme: colorScheme).elevatedBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        ThemePalette(scheme: colorScheme).border,
                        lineWidth: 1
                    )
            )

            Button(action: runTerminalInput) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 28, height: 28)
                    .background(terminalAccent)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(
                model.isRunningCommand
                    || model.selectedRepository == nil
                    || model.terminalInput.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
            )
            .opacity(
                model.terminalInput.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty ? 0.45 : 1
            )
            .help("运行 Git 命令")
        }
        .padding(.horizontal, 9)
        .frame(height: 40)
        .background(terminalChrome)
        .overlay(alignment: .top) {
            ThemePalette(scheme: colorScheme).divider.frame(height: 1)
        }
    }

    /// 展开或收起终端，并在展开后聚焦命令输入框。
    ///
    /// - Returns: 无返回值。
    private func toggleTerminal() {
        isExpanded.toggle()
        if isExpanded {
            // 输入框随展开动画插入视图树，等下一轮主循环再聚焦，
            // 避免焦点请求发生在字段挂载之前而被系统丢弃。
            Task { @MainActor in
                isInputFocused = true
            }
        }
    }

    /// 执行当前输入并保持输入焦点。
    ///
    /// - Returns: 无返回值。
    private func runTerminalInput() {
        model.runTerminalInput()
        isInputFocused = true
    }

    /// 根据顶部抓手的拖动距离实时调整终端高度。
    ///
    /// - Parameter value: 当前拖动手势状态。
    /// - Returns: 无返回值。
    private func updateTerminalHeight(_ value: DragGesture.Value) {
        if dragStartHeight == nil {
            dragStartHeight = Double(currentTerminalHeight)
        }
        let startHeight = dragStartHeight ?? terminalHeight
        let proposedHeight = startHeight - Double(value.translation.height)
        liveTerminalHeight = min(
            max(proposedHeight, minimumTerminalHeight),
            maximumTerminalHeight
        )
    }

    /// 完成终端高度调整，写回持久化存储并清除本轮拖动基准。
    ///
    /// - Parameter value: 已结束的拖动手势状态。
    /// - Returns: 无返回值。
    private func finishTerminalResize(_ value: DragGesture.Value) {
        if let liveTerminalHeight {
            terminalHeight = liveTerminalHeight
        }
        liveTerminalHeight = nil
        dragStartHeight = nil
    }

    /// 在鼠标进入或离开抓手时切换上下调整光标。
    ///
    /// - Parameter hovering: 鼠标当前是否位于终端顶部抓手。
    /// - Returns: 无返回值。
    private func updateResizeCursor(_ hovering: Bool) {
        if hovering {
            guard !isResizeCursorPushed else {
                return
            }
            NSCursor.resizeUpDown.push()
            isResizeCursorPushed = true
        } else {
            guard isResizeCursorPushed else {
                return
            }
            NSCursor.pop()
            isResizeCursorPushed = false
        }
    }

    /// 终端关闭时恢复进入抓手前的系统光标。
    ///
    /// - Returns: 无返回值。
    private func resetResizeCursor() {
        guard isResizeCursorPushed else {
            return
        }
        isResizeCursorPushed = false
        NSCursor.pop()
    }

    /// 将终端历史滚动到最新记录。
    ///
    /// - Parameter proxy: 当前历史滚动视图代理。
    /// - Returns: 无返回值。
    private func scrollToLatestEntry(using proxy: ScrollViewProxy) {
        guard let lastEntryID = model.terminalEntries.last?.id else {
            return
        }
        // 流式输出期间直接跳转，避免动画滚动叠加造成卡顿。
        proxy.scrollTo(lastEntryID, anchor: .bottom)
    }
}

/// 单条终端记录的输出行标识。
private struct GitTerminalOutputLine: Identifiable {
    let id: Int
    let text: String
}

/// 将命令输出按行缓存并懒加载渲染，避免每个流式片段重排整段文本。
private struct GitTerminalEntryOutputView: View {
    let output: String
    /// 输出版本号；回车进度行会等长覆盖文本，长度不变但版本号会递增。
    let revision: Int
    let isRunning: Bool
    let textColor: Color

    /// 运行中的记录最多渲染的行数，防止超长输出一次性铺满视图树。
    private static let maximumRenderedLines = 1_000

    @ViewState private var lines: [GitTerminalOutputLine] = []
    @ViewState private var truncatedLineCount = 0

    var body: some View {
        Group {
            if isRunning {
                // 流式阶段按行渲染，只有变化的行需要重排。
                LazyVStack(alignment: .leading, spacing: 0) {
                    if truncatedLineCount > 0 {
                        Text("… 已省略前 \(truncatedLineCount) 行 …")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(lines) { line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(textColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onAppear(perform: rebuildLines)
                .onChange(of: revision) { _, _ in
                    rebuildLines()
                }
            } else {
                // 完成后的记录用单个文本渲染一次，恢复跨行拖选复制能力。
                Text(verbatim: output)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 在输出版本变化时重新拆分行缓存。
    ///
    /// - Returns: 无返回值。
    private func rebuildLines() {
        var allLines = output.components(separatedBy: .newlines)
        if allLines.count > Self.maximumRenderedLines {
            truncatedLineCount = allLines.count - Self.maximumRenderedLines
            allLines.removeFirst(truncatedLineCount)
        } else {
            truncatedLineCount = 0
        }
        lines = allLines
            .enumerated()
            .map { GitTerminalOutputLine(id: $0.offset, text: $0.element) }
    }
}

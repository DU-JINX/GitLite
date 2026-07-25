import AppKit
import SwiftUI

/// 所选仓库的简洁主工作区。
struct RepositoryContentView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        Group {
            if let repository = model.selectedRepository {
                switch model.activeTab {
                case .log:
                    CompactCommitHistoryScreen(repository: repository)
                case .changes:
                    CompactChangesScreen(repository: repository)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(model.hasCustomBackground ? Color.clear : palette.background)
    }
}

/// 表示从提交右键菜单打开的命名操作。
private struct CommitNamePrompt: Identifiable {
    enum Kind: Equatable {
        case branch
        case tag
    }

    let kind: Kind
    let commit: GitCommit

    var id: String {
        "\(commit.id):\(kind == .branch ? "branch" : "tag")"
    }
}

/// 表示一行提交在拓扑图中的输入、节点和输出轨道。
private struct CommitGraphLayout {
    let topLanes: [String]
    let topLaneColors: [Int]
    let bottomLanes: [String]
    let bottomLaneColors: [Int]
    let nodeLane: Int
    let nodeColor: Int
    let parentLanes: [Int]
    let parentColors: [Int]

    var laneCount: Int {
        max(topLanes.count, bottomLanes.count)
    }
}

/// IDEA 风格的提交历史页面。
private struct CompactCommitHistoryScreen: View {
    let repository: RepositorySummary

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsCommitGraph = true
    @State private var showsCommitHash = false
    @State private var isPathFilterOpen = false
    @State private var isRevisionOpen = false
    @State private var pathDraft = ""
    @State private var revisionDraft = ""
    @State private var nameDraft = ""
    @State private var namePrompt: CommitNamePrompt?
    @State private var cherryPickCandidate: GitCommit?
    @State private var revertCandidate: GitCommit?
    @State private var checkoutCandidate: GitCommit?

    private var graphLayouts: [String: CommitGraphLayout] {
        buildGraphLayouts(for: model.filteredCommits)
    }

    private var graphWidth: CGFloat {
        let maximumLaneCount = graphLayouts.values.map(\.laneCount).max() ?? 1
        return min(88, max(38, CGFloat(maximumLaneCount * 11 + 16)))
    }

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(spacing: 0) {
            CompactWorkspaceTabs {
                EmptyView()
            }
            commitFilterBar(palette: palette)
            commitGroupHeader(palette: palette)
            commitList(palette: palette)
        }
        .sheet(item: $namePrompt) { prompt in
            CompactNamePromptSheet(
                title: prompt.kind == .branch ? "从提交新建分支" : "在提交创建标签",
                placeholder: prompt.kind == .branch ? "分支名称" : "标签名称",
                value: $nameDraft,
                onCancel: {
                    namePrompt = nil
                },
                onConfirm: {
                    if prompt.kind == .branch {
                        model.createBranch(name: nameDraft, at: prompt.commit)
                    } else {
                        model.createTag(name: nameDraft, at: prompt.commit)
                    }
                    namePrompt = nil
                }
            )
        }
        .alert(
            "遴选此提交？",
            isPresented: Binding(
                get: { cherryPickCandidate != nil },
                set: { if !$0 { cherryPickCandidate = nil } }
            ),
            presenting: cherryPickCandidate
        ) { commit in
            Button("取消", role: .cancel) {
                cherryPickCandidate = nil
            }
            Button("Cherry-pick") {
                model.cherryPick(commit: commit)
                cherryPickCandidate = nil
            }
        } message: { commit in
            Text("\(commit.shortHash) \(commit.subject)")
        }
        .alert(
            "还原此提交？",
            isPresented: Binding(
                get: { revertCandidate != nil },
                set: { if !$0 { revertCandidate = nil } }
            ),
            presenting: revertCandidate
        ) { commit in
            Button("取消", role: .cancel) {
                revertCandidate = nil
            }
            Button("Revert", role: .destructive) {
                model.revert(commit: commit)
                revertCandidate = nil
            }
        } message: { commit in
            Text("\(commit.shortHash) \(commit.subject)")
        }
        .alert(
            "以分离 HEAD 签出？",
            isPresented: Binding(
                get: { checkoutCandidate != nil },
                set: { if !$0 { checkoutCandidate = nil } }
            ),
            presenting: checkoutCandidate
        ) { commit in
            Button("取消", role: .cancel) {
                checkoutCandidate = nil
            }
            Button("签出") {
                model.checkout(commit: commit)
                checkoutCandidate = nil
            }
        } message: { commit in
            Text("\(commit.shortHash) \(commit.subject)")
        }
    }

    /// 构建日志页签右侧的仓库同步操作。
    ///
    /// - Returns: 仓库同步图标区。
    private var headerActions: some View {
        HStack(spacing: 6) {
            Button {
                model.reloadLog()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help("刷新日志")
            .accessibilityLabel("刷新日志")
            .disabled(model.isLoadingLog)

            Menu {
                Button("获取 Fetch") {
                    model.fetchSelectedRepository()
                }
                Button("拉取并变基 Pull") {
                    model.pullSelectedRepository()
                }
                Button(repository.ahead > 0 ? "推送 \(repository.ahead) 个提交" : "推送 Push") {
                    model.pushSelectedRepository()
                }
                Divider()
                Button("刷新仓库状态") {
                    model.refreshSelectedRepository()
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .help("更多仓库操作")
            .accessibilityLabel("更多仓库操作")
        }
    }

    /// 构建与 IDEA Git Log 对齐的搜索、筛选和视图工具栏。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 提交筛选视图。
    private func commitFilterBar(palette: ThemePalette) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.tertiaryText)
                TextField("文本或哈希", text: $model.commitSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                Button {
                    model.logRegexEnabled.toggle()
                } label: {
                    Text(".*")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .frame(width: 22, height: 22)
                        .background(model.logRegexEnabled ? palette.selection : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("正则表达式")
                Button {
                    model.logCaseSensitive.toggle()
                } label: {
                    Text("Cc")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(model.logCaseSensitive ? palette.selection : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("区分大小写")
            }
            .padding(.horizontal, 7)
            .frame(width: 250, height: 28)
            .background(palette.background.opacity(0.84))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(model.commitSearchError == nil ? palette.border : palette.danger, lineWidth: 1)
            )

            referenceMenu(palette: palette)
            authorMenu(palette: palette)
            dateMenu(palette: palette)
            pathMenu(palette: palette)

            Spacer(minLength: 4)

            Menu {
                Toggle("显示提交图谱", isOn: $showsCommitGraph)
                Toggle("显示短哈希", isOn: $showsCommitHash)
                Divider()
                Button(model.logSortOrder == .newestFirst ? "最早在前" : "最新在前") {
                    model.logSortOrder = model.logSortOrder == .newestFirst
                        ? .oldestFirst
                        : .newestFirst
                }
            } label: {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .help("图谱和显示选项")

            Button {
                model.reloadLog()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .disabled(model.isLoadingLog)
            .help("刷新")

            Button {
                revisionDraft = ""
                isRevisionOpen.toggle()
            } label: {
                Image(systemName: "scope")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("转到哈希、分支或标签")
            .popover(isPresented: $isRevisionOpen, arrowEdge: .bottom) {
                revisionPopover(palette: palette)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .background(model.hasCustomBackground ? Color.clear : palette.panel)
        .overlay(alignment: .bottom) {
            ThemeDivider()
        }
    }

    /// 构建分支筛选菜单。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 可选择全部、本地、远程与标签引用的菜单。
    private func referenceMenu(palette: ThemePalette) -> some View {
        Menu {
            Button {
                model.setLogReferenceFilter(nil)
            } label: {
                Label("全部引用", systemImage: model.logReferenceFilter == nil ? "checkmark" : "")
            }
            Divider()
            Menu("本地") {
                ForEach(model.details?.localBranches ?? []) { branch in
                    Button(branch.name) {
                        model.setLogReferenceFilter(branch.name)
                    }
                }
            }
            Menu("远程") {
                ForEach(model.details?.remoteBranches ?? []) { branch in
                    Button(branch.name) {
                        model.setLogReferenceFilter(branch.name)
                    }
                }
            }
            if !(model.details?.tags.isEmpty ?? true) {
                Menu("标签") {
                    ForEach(model.details?.tags ?? []) { tag in
                        Button(tag.name) {
                            model.setLogReferenceFilter(tag.name)
                        }
                    }
                }
            }
        } label: {
            Text(model.logReferenceFilter ?? "分支")
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(maxWidth: 88)
        }
        .menuStyle(.borderlessButton)
        .help("按分支或标签筛选")
    }

    /// 构建作者筛选菜单。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 作者筛选菜单。
    private func authorMenu(palette: ThemePalette) -> some View {
        Menu {
            Button("所有用户") {
                model.logAuthorFilter = nil
            }
            Divider()
            ForEach(model.logAuthors, id: \.self) { author in
                Button(author) {
                    model.logAuthorFilter = author
                }
            }
        } label: {
            Text(model.logAuthorFilter ?? "用户")
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(maxWidth: 72)
        }
        .menuStyle(.borderlessButton)
        .help("按作者筛选")
    }

    /// 构建日期筛选菜单。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 日期范围筛选菜单。
    private func dateMenu(palette: ThemePalette) -> some View {
        Menu {
            ForEach(GitLogDateFilter.allCases) { filter in
                Button(filter.title) {
                    model.logDateFilter = filter
                }
            }
        } label: {
            Text(model.logDateFilter == .all ? "日期" : model.logDateFilter.title)
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(maxWidth: 76)
        }
        .menuStyle(.borderlessButton)
        .help("按日期筛选")
    }

    /// 构建路径筛选入口。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 带路径输入弹窗的菜单按钮。
    private func pathMenu(palette: ThemePalette) -> some View {
        Button {
            pathDraft = model.logPathFilter
            isPathFilterOpen.toggle()
        } label: {
            Text(model.logPathFilter.isEmpty ? "路径" : URL(fileURLWithPath: model.logPathFilter).lastPathComponent)
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(maxWidth: 80)
        }
        .buttonStyle(.plain)
        .help("按仓库相对路径筛选")
        .popover(isPresented: $isPathFilterOpen, arrowEdge: .bottom) {
            pathFilterPopover(palette: palette)
        }
    }

    /// 构建路径筛选弹窗。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 路径输入、清除和应用操作。
    private func pathFilterPopover(palette: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("仓库相对路径", text: $pathDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit {
                    applyPathFilter()
                }
            HStack {
                Button("清除") {
                    pathDraft = ""
                    applyPathFilter()
                }
                Spacer()
                Button("应用") {
                    applyPathFilter()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
    }

    /// 构建修订定位弹窗。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 哈希、分支或标签输入框。
    private func revisionPopover(palette: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("哈希、分支或标签", text: $revisionDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit {
                    goToRevision()
                }
            HStack {
                Spacer()
                Button("转到") {
                    goToRevision()
                }
                .buttonStyle(.borderedProminent)
                .disabled(revisionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    /// 应用路径筛选并关闭弹窗。
    ///
    /// - Returns: 无返回值。
    private func applyPathFilter() {
        model.setLogPathFilter(pathDraft)
        isPathFilterOpen = false
    }

    /// 定位到输入的 Git 修订并关闭弹窗。
    ///
    /// - Returns: 无返回值。
    private func goToRevision() {
        model.goToRevision(revisionDraft)
        isRevisionOpen = false
    }

    /// 构建提交表格标题。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 主题、作者和日期列标题。
    private func commitGroupHeader(palette: ThemePalette) -> some View {
        HStack(spacing: 8) {
            Text("图谱")
                .frame(width: showsCommitGraph ? graphWidth : 0, alignment: .leading)
                .opacity(showsCommitGraph ? 1 : 0)
            Text("主题")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("作者")
                .frame(width: 92, alignment: .leading)
            Button {
                model.logSortOrder = model.logSortOrder == .newestFirst
                    ? .oldestFirst
                    : .newestFirst
            } label: {
                HStack(spacing: 4) {
                    Text("日期")
                    Image(systemName: model.logSortOrder == .newestFirst ? "arrow.down" : "arrow.up")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .buttonStyle(.plain)
            .frame(width: 116, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(palette.secondaryText)
        .padding(.horizontal, 8)
        .frame(height: 25)
        .background(model.hasCustomBackground ? Color.clear : palette.elevatedBackground)
        .overlay(alignment: .bottom) {
            ThemeDivider()
        }
    }

    /// 构建提交历史列表或真实空状态。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 提交列表视图。
    @ViewBuilder
    private func commitList(palette: ThemePalette) -> some View {
        if model.isLoadingDetails || model.isLoadingLog {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.filteredCommits.isEmpty {
            ContentUnavailableView(
                model.commitSearch.isEmpty ? "没有提交记录" : "没有匹配的提交",
                systemImage: "clock.arrow.circlepath"
            )
            .font(.system(size: 14))
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(
                        Array(model.filteredCommits.enumerated()),
                        id: \.element.id
                    ) { index, commit in
                        CompactCommitRow(
                            commit: commit,
                            graphIndex: index,
                            isLast: index == model.filteredCommits.count - 1,
                            isSelected: model.selectedCommitID == commit.id,
                            isContainedInHead: model.details?
                                .headReachableCommitIDs
                                .contains(commit.id) ?? false,
                            showsGraph: showsCommitGraph,
                            showsHash: showsCommitHash,
                            graphLayout: graphLayouts[commit.id],
                            graphWidth: graphWidth,
                            onSelect: {
                                model.selectCommit(commit)
                            }
                        )
                        .contextMenu {
                            commitContextMenu(commit)
                        }
                    }
                }
            }
        }
    }

    /// 构建与 IDEA 常用提交操作一致的右键菜单。
    ///
    /// - Parameter commit: 用户右键点击的提交。
    /// - Returns: 提交复制、引用和历史修改操作。
    @ViewBuilder
    private func commitContextMenu(_ commit: GitCommit) -> some View {
        Button("复制哈希") {
            copyToPasteboard(commit.id)
        }
        Button("复制提交信息") {
            copyToPasteboard(commit.subject)
        }
        Divider()
        Button("从此新建分支…") {
            openNamePrompt(kind: .branch, commit: commit)
        }
        Button("新建标签…") {
            openNamePrompt(kind: .tag, commit: commit)
        }
        Button("以分离 HEAD 签出…") {
            checkoutCandidate = commit
        }
        Divider()
        Button("Cherry-pick…") {
            cherryPickCandidate = commit
        }
        Button("Revert…") {
            revertCandidate = commit
        }
    }

    /// 打开从提交创建分支或标签的命名弹窗。
    ///
    /// - Parameters:
    ///   - kind: 引用类型。
    ///   - commit: 引用指向的提交。
    /// - Returns: 无返回值。
    private func openNamePrompt(kind: CommitNamePrompt.Kind, commit: GitCommit) {
        nameDraft = ""
        namePrompt = CommitNamePrompt(kind: kind, commit: commit)
    }

    /// 将指定文本复制到系统剪贴板。
    ///
    /// - Parameter text: 需要复制的内容。
    /// - Returns: 无返回值。
    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 根据提交父子关系生成稳定的多轨道拓扑布局。
    ///
    /// - Parameter commits: 当前过滤和排序后的提交列表。
    /// - Returns: 以提交完整哈希为键的逐行拓扑布局。
    private func buildGraphLayouts(
        for commits: [GitCommit]
    ) -> [String: CommitGraphLayout] {
        // 1. 用活动哈希和颜色数组维护跨行延续的稳定图谱轨道。
        var activeLanes: [String] = []
        var activeLaneColors: [Int] = []
        var nextColor = 0
        var layouts: [String: CommitGraphLayout] = [:]

        for commit in commits {
            // 2. 未连接到现有轨道的引用追加到右侧，并分配一个新颜色。
            let nodeLane: Int
            if let existingLane = activeLanes.firstIndex(of: commit.id) {
                nodeLane = existingLane
            } else {
                activeLanes.append(commit.id)
                activeLaneColors.append(nextColor)
                nextColor += 1
                nodeLane = activeLanes.count - 1
            }
            let topLanes = activeLanes
            let topLaneColors = activeLaneColors
            let nodeColor = activeLaneColors[nodeLane]

            // 3. 当前提交结束后，让第一父提交继承节点颜色，其他父提交使用新颜色。
            var bottomLanes = activeLanes
            var bottomLaneColors = activeLaneColors
            bottomLanes.remove(at: nodeLane)
            bottomLaneColors.remove(at: nodeLane)
            for (parentIndex, parentHash) in commit.parentHashes.enumerated() {
                guard !bottomLanes.contains(parentHash) else {
                    continue
                }
                let insertionIndex = min(nodeLane + parentIndex, bottomLanes.count)
                bottomLanes.insert(parentHash, at: insertionIndex)
                if parentIndex == 0 {
                    bottomLaneColors.insert(nodeColor, at: insertionIndex)
                } else {
                    bottomLaneColors.insert(nextColor, at: insertionIndex)
                    nextColor += 1
                }
            }

            // 4. 保存父提交输出位置与颜色，并把输出轨道交给下一行。
            let parentLanes = commit.parentHashes.compactMap {
                bottomLanes.firstIndex(of: $0)
            }
            let parentColors = parentLanes.map { bottomLaneColors[$0] }
            layouts[commit.id] = CommitGraphLayout(
                topLanes: topLanes,
                topLaneColors: topLaneColors,
                bottomLanes: bottomLanes,
                bottomLaneColors: bottomLaneColors,
                nodeLane: nodeLane,
                nodeColor: nodeColor,
                parentLanes: parentLanes,
                parentColors: parentColors
            )
            activeLanes = bottomLanes
            activeLaneColors = bottomLaneColors
        }
        return layouts
    }
}

/// IDEA 变更树支持的分组方式。
private enum IdeaChangeGroupingMode: String, CaseIterable, Identifiable {
    case directory
    case module

    var id: String { rawValue }

    var title: String {
        switch self {
        case .directory:
            return "目录"
        case .module:
            return "模块"
        }
    }
}

/// IDEA 变更树中的一级状态分组。
private struct IdeaChangeSection: Identifiable {
    let id: String
    let title: String
    let icon: String
    let scope: ChangeDiffScope
    let changes: [WorkingTreeChange]
}

/// 构建目录树时使用的文件路径条目。
private struct IdeaChangePathEntry {
    let change: WorkingTreeChange
    let components: [String]
}

/// 变更目录树中的可见行。
private enum IdeaChangeDirectoryTreeRow: Identifiable {
    case directory(id: String, title: String, depth: Int, isExpanded: Bool)
    case file(id: String, change: WorkingTreeChange, depth: Int)

    var id: String {
        switch self {
        case let .directory(id, _, _, _):
            return id
        case let .file(id, _, _):
            return id
        }
    }
}

/// 将 IDEA 变更能力融入 GitLite 统一视觉语言的工作区页面。
private struct CompactChangesScreen: View {
    let repository: RepositorySummary

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var groupingModes: Set<IdeaChangeGroupingMode> = []
    @State private var expandedSectionIDs: Set<String> = [
        "staged", "changed", "untracked", "ignored"
    ]
    @State private var collapsedChangeGroupIDs: Set<String> = []
    @State private var amendCommit = false
    @State private var discardCandidate: WorkingTreeChange?
    @AppStorage("changesPaneWidth") private var changesPaneWidth = 380.0

    private var sections: [IdeaChangeSection] {
        let changes = model.filteredChanges
        let candidates = [
            IdeaChangeSection(
                id: "staged",
                title: "已暂存",
                icon: "checkmark.circle",
                scope: .staged,
                changes: changes.filter(\.hasStagedChanges)
            ),
            IdeaChangeSection(
                id: "changed",
                title: "更改",
                icon: "pencil",
                scope: .unstaged,
                changes: changes.filter {
                    !$0.isUntracked && !$0.isIgnored && $0.hasUnstagedChanges
                }
            ),
            IdeaChangeSection(
                id: "untracked",
                title: "未进行版本管理的文件",
                icon: "questionmark.circle",
                scope: .unstaged,
                changes: changes.filter(\.isUntracked)
            ),
            IdeaChangeSection(
                id: "ignored",
                title: "忽略的文件",
                icon: "eye.slash",
                scope: .unstaged,
                changes: changes.filter(\.isIgnored)
            )
        ]
        return candidates.filter { !$0.changes.isEmpty }
    }

    private var stagedCount: Int {
        model.details?.changes.lazy.filter(\.hasStagedChanges).count ?? 0
    }

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(spacing: 0) {
            CompactWorkspaceTabs {
                EmptyView()
            }
            GeometryReader { geometry in
                let maximumChangesWidth = max(
                    0,
                    min(720, geometry.size.width - 9)
                )
                let storedChangesWidth = CGFloat(changesPaneWidth)
                let currentChangesWidth = storedChangesWidth < 110
                    ? 0
                    : min(
                        maximumChangesWidth,
                        max(0, storedChangesWidth)
                    )
                HStack(spacing: 0) {
                    commitToolWindow(palette: palette)
                        .frame(width: currentChangesWidth)
                        .clipped()

                    ResizableVerticalDivider(
                        leadingWidth: Binding(
                            get: { currentChangesWidth },
                            set: { changesPaneWidth = Double($0) }
                        ),
                        minimumLeadingWidth: 0,
                        maximumLeadingWidth: maximumChangesWidth,
                        defaultLeadingWidth: 380,
                        collapseThreshold: 110
                    )

                    VStack(spacing: 0) {
                        CompactDiffHeader()
                        ThemeDivider()
                        CompactDiffViewer(diff: model.selectedDiff)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .clipped()
                }
            }
        }
        .alert(
            "回滚文件修改？",
            isPresented: Binding(
                get: { discardCandidate != nil },
                set: { if !$0 { discardCandidate = nil } }
            ),
            presenting: discardCandidate
        ) { change in
            Button("取消", role: .cancel) {
                discardCandidate = nil
            }
            Button("回滚", role: .destructive) {
                model.discard(change)
                discardCandidate = nil
            }
        } message: { change in
            Text(
                change.isUntracked
                    ? "未跟踪文件 \(change.path) 将被删除，此操作无法由 Git 恢复。"
                    : "\(change.path) 的工作区修改将被还原。"
            )
        }
    }

    /// 构建 GitLite 左侧变更与提交工具区。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 工具栏、变更树和提交区组合视图。
    private func commitToolWindow(palette: ThemePalette) -> some View {
        VStack(spacing: 0) {
            changeToolbar(palette: palette)
            ThemeDivider()
            changeTree(palette: palette)
            ThemeDivider()
            commitEditor(palette: palette)
        }
        .background(model.hasCustomBackground ? Color.clear : palette.panel)
    }

    /// 构建 GitLite 风格的紧凑图标工具栏。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 仅图标呈现、悬浮显示说明的操作栏。
    private func changeToolbar(palette: ThemePalette) -> some View {
        HStack(spacing: 2) {
            ideaToolbarButton(
                icon: "arrow.clockwise",
                help: "刷新",
                palette: palette
            ) {
                model.refreshSelectedRepository()
            }
            ideaToolbarButton(
                icon: "arrow.uturn.backward",
                help: "回滚选中修改",
                palette: palette
            ) {
                if model.selectedChangeDiffScope == .unstaged {
                    discardCandidate = model.selectedChange
                }
            }
            ideaToolbarButton(
                icon: "arrow.left.arrow.right",
                help: "显示差异",
                palette: palette
            ) {
                if let change = model.selectedChange {
                    model.selectChange(change, scope: model.selectedChangeDiffScope)
                }
            }
            ideaToolbarButton(
                icon: "tray.and.arrow.down",
                help: "无提示搁置",
                palette: palette
            ) {
                model.stashAllChanges()
            }

            Menu {
                Section("分组依据") {
                    Button {
                        groupingModes.removeAll()
                    } label: {
                        Label(
                            "不分组",
                            systemImage: groupingModes.isEmpty ? "checkmark" : "circle"
                        )
                    }
                    .menuActionDismissBehavior(.enabled)
                    ForEach(IdeaChangeGroupingMode.allCases) { option in
                        Toggle(
                            option.title,
                            isOn: groupingBinding(for: option)
                        )
                        .menuActionDismissBehavior(.enabled)
                    }
                }
                Section("显示") {
                    Toggle(
                        "忽略的文件",
                        isOn: Binding(
                            get: { model.showIgnoredChanges },
                            set: { model.setShowIgnoredChanges($0) }
                        )
                    )
                    .menuActionDismissBehavior(.enabled)
                }
            } label: {
                Image(systemName: "eye")
                    .font(.system(size: 13))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .help("视图选项")
            .accessibilityLabel("视图选项")

            Spacer(minLength: 6)

            ideaToolbarButton(
                icon: "chevron.up.chevron.down",
                help: "全部展开",
                palette: palette
            ) {
                expandedSectionIDs = Set(sections.map(\.id))
            }
            ideaToolbarButton(
                icon: "chevron.down.chevron.up",
                help: "全部收起",
                palette: palette
            ) {
                expandedSectionIDs.removeAll()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
    }

    /// 创建工具栏中的统一图标按钮。
    ///
    /// - Parameters:
    ///   - icon: SF Symbols 名称。
    ///   - help: 悬浮说明。
    ///   - palette: 当前主题颜色。
    ///   - action: 点击后执行的操作。
    /// - Returns: 紧凑图标按钮。
    private func ideaToolbarButton(
        icon: String,
        help: String,
        palette: ThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryText)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    /// 创建目录或模块分组的独立开关。
    ///
    /// - Parameter option: 需要读取和修改的分组方式。
    /// - Returns: 可供菜单切换的布尔绑定。
    private func groupingBinding(
        for option: IdeaChangeGroupingMode
    ) -> Binding<Bool> {
        Binding(
            get: {
                groupingModes.contains(option)
            },
            set: { isEnabled in
                if isEnabled {
                    groupingModes.insert(option)
                } else {
                    groupingModes.remove(option)
                }
            }
        )
    }

    /// 构建可展开的 GitLite 变更树。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 按暂存、修改、未跟踪和忽略分类的真实文件树。
    @ViewBuilder
    private func changeTree(palette: ThemePalette) -> some View {
        if model.isLoadingDetails {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sections.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(palette.success)
                Text("工作区干净")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        changeSection(section, palette: palette)
                    }
                }
                .padding(.vertical, 4)
            }
            .id(groupingModes)
        }
    }

    /// 构建一个可折叠的状态分组。
    ///
    /// - Parameters:
    ///   - section: 变更状态分组。
    ///   - palette: 当前主题颜色。
    /// - Returns: 分组标题以及可选的目录或模块子分组。
    private func changeSection(
        _ section: IdeaChangeSection,
        palette: ThemePalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    toggleSection(section.id)
                } label: {
                    Image(
                        systemName: expandedSectionIDs.contains(section.id)
                            ? "chevron.down"
                            : "chevron.right"
                    )
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 14, height: 24)
                }
                .buttonStyle(.plain)

                Button {
                    toggleStage(for: section)
                } label: {
                    Image(
                        systemName: section.scope == .staged
                            ? "checkmark.square.fill"
                            : "square"
                    )
                    .font(.system(size: 14))
                    .foregroundStyle(
                        section.scope == .staged ? palette.accent : palette.tertiaryText
                    )
                }
                .buttonStyle(.plain)
                .help(section.scope == .staged ? "取消暂存此组" : "暂存此组")

                Image(systemName: section.icon)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                Text(section.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Text("\(section.changes.count) 个文件")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.tertiaryText)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())

            if expandedSectionIDs.contains(section.id) {
                groupedRows(for: section, palette: palette)
            }
        }
    }

    /// 构建当前分组方式对应的文件行。
    ///
    /// - Parameters:
    ///   - section: 需要呈现的状态分组。
    ///   - palette: 当前主题颜色。
    /// - Returns: 扁平、目录或模块结构的文件行。
    @ViewBuilder
    private func groupedRows(
        for section: IdeaChangeSection,
        palette: ThemePalette
    ) -> some View {
        if groupingModes.isEmpty {
            ForEach(section.changes) { change in
                ideaChangeRow(
                    change,
                    section: section,
                    indentation: 0,
                    showsParentPath: true
                )
            }
        } else if groupingModes.contains(.module) {
            let moduleID = "\(section.id):module:\(repository.name)"
            changeGroupHeader(
                title: repository.name,
                icon: "shippingbox",
                id: moduleID,
                depth: 0,
                palette: palette
            )
            if !collapsedChangeGroupIDs.contains(moduleID) {
                if groupingModes.contains(.directory) {
                    directoryTreeRows(
                        for: section.changes,
                        section: section,
                        namespace: moduleID,
                        startDepth: 1,
                        palette: palette
                    )
                } else {
                    ForEach(sortedChanges(section.changes)) { change in
                        ideaChangeRow(
                            change,
                            section: section,
                            indentation: 18,
                            showsParentPath: true
                        )
                    }
                }
            }
        } else {
            directoryTreeRows(
                for: section.changes,
                section: section,
                namespace: section.id,
                startDepth: 0,
                palette: palette
            )
        }
    }

    /// 构建真正逐级展开的目录树。
    ///
    /// - Parameters:
    ///   - changes: 当前状态分组中的文件变更。
    ///   - section: 文件所属的一级状态分组。
    ///   - namespace: 用于生成稳定目录节点标识的命名空间。
    ///   - startDepth: 首层目录的缩进深度。
    ///   - palette: 当前主题颜色。
    /// - Returns: 可折叠目录行和只显示文件名的文件行。
    @ViewBuilder
    private func directoryTreeRows(
        for changes: [WorkingTreeChange],
        section: IdeaChangeSection,
        namespace: String,
        startDepth: Int,
        palette: ThemePalette
    ) -> some View {
        let rows = visibleDirectoryRows(
            for: changes,
            namespace: namespace,
            startDepth: startDepth
        )
        ForEach(rows) { row in
            switch row {
            case let .directory(id, title, depth, _):
                changeGroupHeader(
                    title: title,
                    icon: "folder",
                    id: id,
                    depth: depth,
                    palette: palette
                )
            case let .file(_, change, depth):
                ideaChangeRow(
                    change,
                    section: section,
                    indentation: CGFloat(depth * 18),
                    showsParentPath: false
                )
            }
        }
    }

    /// 构建可点击展开或收起的模块、目录标题。
    ///
    /// - Parameters:
    ///   - title: 分组标题。
    ///   - icon: 分组使用的 SF Symbols 名称。
    ///   - id: 分组节点的稳定标识。
    ///   - depth: 当前节点的树层级。
    ///   - palette: 当前主题颜色。
    /// - Returns: 带展开箭头的树节点标题。
    private func changeGroupHeader(
        title: String,
        icon: String,
        id: String,
        depth: Int,
        palette: ThemePalette
    ) -> some View {
        Button {
            toggleChangeGroup(id)
        } label: {
            HStack(spacing: 6) {
                Image(
                    systemName: collapsedChangeGroupIDs.contains(id)
                        ? "chevron.right"
                        : "chevron.down"
                )
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 12)
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 15)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 30 + CGFloat(depth * 18))
        .padding(.trailing, 8)
        .frame(height: 24)
    }

    /// 生成当前展开状态下可见的目录与文件行。
    ///
    /// - Parameters:
    ///   - changes: 当前状态分组中的文件列表。
    ///   - namespace: 目录节点标识的命名空间。
    ///   - startDepth: 首层目录的树层级。
    /// - Returns: 按文件路径逐层展开后的可见树行。
    private func visibleDirectoryRows(
        for changes: [WorkingTreeChange],
        namespace: String,
        startDepth: Int
    ) -> [IdeaChangeDirectoryTreeRow] {
        let entries = changes.map { change in
            IdeaChangePathEntry(
                change: change,
                components: change.path.split(separator: "/").map(String.init)
            )
        }
        return flattenDirectoryEntries(
            entries,
            namespace: namespace,
            prefix: [],
            depth: startDepth
        )
    }

    /// 递归展开文件路径并生成稳定的目录树行。
    ///
    /// - Parameters:
    ///   - entries: 当前层级尚未消费的路径条目。
    ///   - namespace: 目录节点标识的命名空间。
    ///   - prefix: 当前目录路径前缀。
    ///   - depth: 当前树层级。
    /// - Returns: 当前展开状态下的目录和文件行。
    private func flattenDirectoryEntries(
        _ entries: [IdeaChangePathEntry],
        namespace: String,
        prefix: [String],
        depth: Int
    ) -> [IdeaChangeDirectoryTreeRow] {
        var rows: [IdeaChangeDirectoryTreeRow] = []
        let directoryEntries = entries.filter { $0.components.count > 1 }
        let groupedDirectories = Dictionary(grouping: directoryEntries) {
            $0.components[0]
        }
        let directoryNames = groupedDirectories.keys.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }

        // 1. 合并没有直属文件且只有一个子目录的连续中间层。
        for directoryName in directoryNames {
            var compactedTitle = directoryName
            var compactedPrefix = prefix + [directoryName]
            var nextEntries = groupedDirectories[directoryName, default: []].map {
                IdeaChangePathEntry(
                    change: $0.change,
                    components: Array($0.components.dropFirst())
                )
            }
            while !nextEntries.contains(where: { $0.components.count <= 1 }) {
                let childDirectoryNames = Set(
                    nextEntries.compactMap { $0.components.first }
                )
                guard childDirectoryNames.count == 1,
                      let childDirectoryName = childDirectoryNames.first else {
                    break
                }
                compactedTitle += "/\(childDirectoryName)"
                compactedPrefix.append(childDirectoryName)
                nextEntries = nextEntries.map {
                    IdeaChangePathEntry(
                        change: $0.change,
                        components: Array($0.components.dropFirst())
                    )
                }
            }

            // 2. 使用压缩后的完整路径作为稳定展开标识。
            let directoryID = """
            \(namespace):directory:\(compactedPrefix.joined(separator: "/"))
            """
            let isExpanded = !collapsedChangeGroupIDs.contains(directoryID)
            rows.append(
                .directory(
                    id: directoryID,
                    title: compactedTitle,
                    depth: depth,
                    isExpanded: isExpanded
                )
            )
            if isExpanded {
                rows.append(
                    contentsOf: flattenDirectoryEntries(
                        nextEntries,
                        namespace: namespace,
                        prefix: compactedPrefix,
                        depth: depth + 1
                    )
                )
            }
        }

        // 3. 当前目录直属文件按完整相对路径稳定排序。
        let files = entries
            .filter { $0.components.count <= 1 }
            .map(\.change)
        for change in sortedChanges(files) {
            rows.append(
                .file(
                    id: "\(namespace):file:\(change.id)",
                    change: change,
                    depth: depth
                )
            )
        }
        return rows
    }

    /// 按仓库相对路径稳定排序文件变更。
    ///
    /// - Parameter changes: 需要排序的文件变更。
    /// - Returns: 按不区分大小写路径升序排列的文件集合。
    private func sortedChanges(
        _ changes: [WorkingTreeChange]
    ) -> [WorkingTreeChange] {
        changes.sorted {
            $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending
        }
    }

    /// 展开或收起目录树中的模块、目录节点。
    ///
    /// - Parameter id: 需要切换的节点标识。
    /// - Returns: 无返回值。
    private func toggleChangeGroup(_ id: String) {
        if collapsedChangeGroupIDs.contains(id) {
            collapsedChangeGroupIDs.remove(id)
        } else {
            collapsedChangeGroupIDs.insert(id)
        }
    }

    /// 创建变更树中的紧凑文件行。
    ///
    /// - Parameters:
    ///   - change: 文件变更。
    ///   - section: 文件所在状态分组。
    ///   - indentation: 目录或模块分组额外缩进。
    ///   - showsParentPath: 是否在文件名后显示完整父目录。
    /// - Returns: 带勾选暂存与右键操作的文件行。
    private func ideaChangeRow(
        _ change: WorkingTreeChange,
        section: IdeaChangeSection,
        indentation: CGFloat,
        showsParentPath: Bool
    ) -> some View {
        CompactIdeaChangeRow(
            change: change,
            scope: section.scope,
            isChecked: section.scope == .staged,
            isSelected: change.id == model.selectedChangeID
                && section.scope == model.selectedChangeDiffScope,
            indentation: indentation,
            showsParentPath: showsParentPath,
            onSelect: {
                model.selectChange(change, scope: section.scope)
            },
            onToggleStage: {
                if section.scope == .staged {
                    model.unstage(change)
                } else {
                    model.stage(change)
                }
            },
            onDiscard: {
                discardCandidate = change
            }
        )
    }

    /// 展开或收起指定状态分组。
    ///
    /// - Parameter id: 状态分组标识。
    /// - Returns: 无返回值。
    private func toggleSection(_ id: String) {
        if expandedSectionIDs.contains(id) {
            expandedSectionIDs.remove(id)
        } else {
            expandedSectionIDs.insert(id)
        }
    }

    /// 对整个状态分组执行暂存或取消暂存。
    ///
    /// - Parameter section: 用户点击勾选框的状态分组。
    /// - Returns: 无返回值。
    private func toggleStage(for section: IdeaChangeSection) {
        if section.scope == .staged {
            model.unstage(section.changes)
        } else {
            model.stage(section.changes)
        }
    }

    /// 构建与 GitLite 侧栏一致的多行提交编辑区。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 修正、历史、提交信息、作者与提交操作。
    private func commitEditor(palette: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle("修正", isOn: $amendCommit)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                Spacer()
                Menu {
                    ForEach(model.details?.commits.prefix(12) ?? []) { commit in
                        Button(commit.subject) {
                            model.commitMessage = commit.subject
                        }
                    }
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .help("提交消息历史记录")
                .accessibilityLabel("提交消息历史记录")
            }

            ZStack(alignment: .topLeading) {
                if model.commitMessage.isEmpty {
                    Text("提交消息")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.tertiaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                }
                CompactCommitMessageTextView(text: $model.commitMessage)
            }
            .frame(minHeight: 72)
            .background(
                model.hasCustomBackground
                    ? palette.elevatedBackground.opacity(0.42)
                    : palette.background
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(palette.border.opacity(0.72), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7))

            HStack(spacing: 5) {
                Image(systemName: "person")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.tertiaryText)
                Text(authorText)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 8) {
                Button("提交") {
                    model.commitStagedChanges(amend: amendCommit)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canCommit)

                Button("提交并推送…") {
                    model.commitStagedChanges(amend: amendCommit, pushAfter: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canCommit)
                Spacer()
            }
        }
        .padding(10)
        .frame(minHeight: 176)
    }

    private var canCommit: Bool {
        stagedCount > 0
            && (!model.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || amendCommit)
            && !model.isRunningCommand
    }

    private var authorText: String {
        guard let name = model.details?.authorName else {
            return "未配置 Git 作者"
        }
        guard let email = model.details?.authorEmail else {
            return name
        }
        return "\(name) <\(email)>"
    }
}

#if false
/// 已从产品中移除的旧命令中心，仅保留在条件编译区方便对照历史。
private struct CompactCommandCenterScreen: View {
    let repository: RepositorySummary

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var isConfirmingDestructiveCommand = false
    @State private var isOutputOpen = false

    private var filteredPresets: [CompactGitCommandPreset] {
        let categoryPresets = CompactGitCommandCatalog.presets.filter {
            $0.category == model.commandCategory
        }
        let search = model.commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else {
            return categoryPresets
        }
        return categoryPresets.filter {
            $0.title.localizedCaseInsensitiveContains(search)
                || $0.description.localizedCaseInsensitiveContains(search)
                || $0.command.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(spacing: 0) {
            CompactPageHeader(
                title: "命令中心",
                subtitle: "搜索命令，确认作用域后执行",
                statusColor: palette.success,
                actions: commandScopeBadge(palette: palette)
            )
            commandSearchBar(palette: palette)
            commandGroupHeader(palette: palette)
            commandList(palette: palette)
            executionSafetyCallout(palette: palette)
            commandStatusBar(palette: palette)
        }
        .sheet(isPresented: $isOutputOpen) {
            CompactCommandOutputSheet()
                .environmentObject(model)
        }
        .alert("确认执行高风险 Git 命令？", isPresented: $isConfirmingDestructiveCommand) {
            Button("取消", role: .cancel) {}
            Button("仍然执行", role: .destructive) {
                _ = model.runCommandInput(confirmed: true)
                isOutputOpen = true
            }
        } message: {
            Text("该命令可能覆盖工作区、删除引用或清理文件。请确认你理解它的影响。")
        }
    }

    /// 构建当前命令作用域。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 仓库和分支作用域徽标。
    private func commandScopeBadge(palette: ThemePalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.badge.gearshape")
                .foregroundStyle(palette.accent)
            Text(repository.name)
                .font(.system(size: 14, weight: .semibold))
            Text(repository.currentBranch)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.accent)
        }
        .foregroundStyle(palette.secondaryText)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(palette.elevatedBackground)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(palette.border, lineWidth: 1)
        )
    }

    /// 构建命令搜索和运行入口。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 命令输入视图。
    private func commandSearchBar(palette: ThemePalette) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.accent)
                TextField(
                    "搜索或输入 Git 命令，例如 git rebase --continue",
                    text: $model.commandInput
                )
                .textFieldStyle(.plain)
                .font(.system(size: 16, design: .monospaced))
                .foregroundStyle(palette.primaryText)
                .onSubmit {
                    executeCommand()
                }
                Text("⌘ K")
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(palette.selection)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(palette.elevatedBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(palette.accent.opacity(0.55), lineWidth: 1)
            )

            Button {
                executeCommand()
            } label: {
                Label("运行", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(
                model.commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || model.isRunningCommand
            )
        }
        .padding(.horizontal, 24)
        .frame(height: 70)
    }

    /// 构建当前命令分类标题。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 命令分组标题视图。
    private func commandGroupHeader(palette: ThemePalette) -> some View {
        HStack {
            Text(model.commandCategory.title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.secondaryText)
            Spacer()
            Text("点击命令填入输入框")
                .font(.system(size: 14))
                .foregroundStyle(palette.tertiaryText)
        }
        .padding(.horizontal, 24)
        .frame(height: 42)
        .background(palette.elevatedBackground)
        .overlay(alignment: .top) {
            ThemeDivider()
        }
        .overlay(alignment: .bottom) {
            ThemeDivider()
        }
    }

    /// 构建当前分类的命令列表。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 命令列表或搜索空状态。
    @ViewBuilder
    private func commandList(palette: ThemePalette) -> some View {
        if filteredPresets.isEmpty {
            ContentUnavailableView(
                "没有匹配的快捷命令",
                systemImage: "terminal",
                description: Text("仍可直接运行输入框中的任意 Git 子命令。")
            )
            .font(.system(size: 16))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filteredPresets) { preset in
                        CompactCommandRow(
                            preset: preset,
                            isSelected: model.commandInput == preset.command,
                            onSelect: {
                                model.commandInput = preset.command
                            },
                            onRun: {
                                model.commandInput = preset.command
                                executeCommand()
                            }
                        )
                    }
                }
            }
        }
    }

    /// 构建命令执行前的安全提示。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 安全提示视图。
    private func executionSafetyCallout(palette: ThemePalette) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(palette.success)
                .frame(width: 36, height: 36)
                .background(palette.success.opacity(0.13))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text("运行前先确认")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Text("显示真实命令、仓库和分支；危险操作需要二次确认")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.tertiaryText)
            }
            Spacer()
            Button("查看输出") {
                isOutputOpen = true
            }
            .buttonStyle(QuietButtonStyle())
        }
        .padding(.horizontal, 24)
        .frame(height: 70)
        .background(palette.elevatedBackground)
        .overlay(alignment: .top) {
            ThemeDivider()
        }
        .overlay(alignment: .bottom) {
            ThemeDivider()
        }
    }

    /// 构建命令中心底部状态。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 命令中心状态视图。
    private func commandStatusBar(palette: ThemePalette) -> some View {
        HStack(spacing: 8) {
            Text("\(filteredPresets.count) 个快捷入口 · 可输入任意 Git 子命令")
            Spacer()
            if model.isRunningCommand {
                ProgressView()
                    .controlSize(.small)
            } else {
                Circle()
                    .fill(palette.success)
                    .frame(width: 7, height: 7)
            }
            Text(model.isRunningCommand ? "正在执行" : "直接调用系统 Git")
        }
        .font(.system(size: 14))
        .foregroundStyle(palette.secondaryText)
        .padding(.horizontal, 24)
        .frame(height: 44)
    }

    /// 执行当前命令，并在需要时打开高风险确认。
    ///
    /// - Returns: 无返回值。
    private func executeCommand() {
        isConfirmingDestructiveCommand = model.runCommandInput()
        if !isConfirmingDestructiveCommand {
            isOutputOpen = true
        }
    }
}
#endif

/// 提交与变更的统一页签。
private struct CompactWorkspaceTabs<Actions: View>: View {
    let actions: Actions

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    /// 创建带右侧图标操作区的工作区页签。
    ///
    /// - Parameter actions: 页签右侧的图标操作。
    /// - Returns: 已配置操作区的页签视图。
    init(@ViewBuilder actions: () -> Actions) {
        self.actions = actions()
    }

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 22) {
            ForEach([WorkspaceTab.log, WorkspaceTab.changes]) { tab in
                Button {
                    model.activeTab = tab
                } label: {
                    HStack(spacing: 8) {
                        Text(tab.title)
                        if tab == .changes,
                           let count = model.details?.changes.count,
                           count > 0 {
                            Text("\(count)")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(palette.warning)
                                .padding(.horizontal, 6)
                                .frame(height: 20)
                                .background(palette.warning.opacity(0.15))
                                .clipShape(Capsule())
                        }
                    }
                    .font(.system(size: 14, weight: model.activeTab == tab ? .bold : .semibold))
                    .foregroundStyle(
                        model.activeTab == tab ? palette.primaryText : palette.secondaryText
                    )
                    .padding(.horizontal, 4)
                    .frame(height: 42)
                    .overlay(alignment: .bottom) {
                        if model.activeTab == tab {
                            palette.accent.frame(height: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer()
            actions
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(model.hasCustomBackground ? Color.clear : palette.panel)
        .overlay(alignment: .bottom) {
            ThemeDivider()
        }
    }

}

/// 提交引用在紧凑摘要和详情气泡中的语义类型。
private enum CommitDecorationKind: String, CaseIterable, Identifiable {
    case head
    case local
    case remote
    case tag

    var id: String { rawValue }

    /// 返回当前引用类型使用的主题颜色。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: HEAD、分支、远程或标签对应的语义色。
    func color(in palette: ThemePalette) -> Color {
        switch self {
        case .head, .tag:
            return palette.warning
        case .local:
            return palette.success
        case .remote:
            return palette.remote
        }
    }
}

/// 提交引用详情气泡中的一行同类引用。
private struct CommitDecorationGroup: Identifiable {
    let kind: CommitDecorationKind
    let names: [String]

    var id: String { kind.id }
}

/// IDEA 风格的提交引用摘要，悬浮时立即展示完整引用。
private struct CompactCommitDecorationSummary: View {
    let decorations: [String]

    @Environment(\.colorScheme) private var colorScheme
    @State private var showsDetails = false

    private var groups: [CommitDecorationGroup] {
        var namesByKind: [CommitDecorationKind: [String]] = [:]
        for decoration in decorations {
            if decoration.hasPrefix("HEAD -> ") {
                namesByKind[.head] = ["HEAD"]
                let branchName = decoration.replacingOccurrences(of: "HEAD -> ", with: "")
                if !namesByKind[.local, default: []].contains(branchName) {
                    namesByKind[.local, default: []].append(branchName)
                }
            } else if decoration.hasPrefix("tag: ") {
                let tagName = decoration.replacingOccurrences(of: "tag: ", with: "")
                if !namesByKind[.tag, default: []].contains(tagName) {
                    namesByKind[.tag, default: []].append(tagName)
                }
            } else if decoration.contains("/") {
                if !namesByKind[.remote, default: []].contains(decoration) {
                    namesByKind[.remote, default: []].append(decoration)
                }
            } else if !namesByKind[.local, default: []].contains(decoration) {
                namesByKind[.local, default: []].append(decoration)
            }
        }
        return CommitDecorationKind.allCases.compactMap { kind in
            guard let names = namesByKind[kind], !names.isEmpty else {
                return nil
            }
            return CommitDecorationGroup(kind: kind, names: names)
        }
    }

    private var summaryText: String {
        let headBranch = decorations.first { $0.hasPrefix("HEAD -> ") }?
            .replacingOccurrences(of: "HEAD -> ", with: "")
        let localNames = groups.first { $0.kind == .local }?.names ?? []
        let remoteNames = groups.first { $0.kind == .remote }?.names ?? []
        if let headBranch {
            if let matchingRemote = remoteNames.first(where: {
                $0.split(separator: "/").last.map(String.init) == headBranch
            }), let remoteName = matchingRemote.split(separator: "/").first {
                return "\(remoteName) & \(headBranch)"
            }
            return headBranch
        }
        if let localName = localNames.first {
            if let matchingRemote = remoteNames.first(where: {
                $0.split(separator: "/").last.map(String.init) == localName
            }), let remoteName = matchingRemote.split(separator: "/").first {
                return "\(remoteName) & \(localName)"
            }
            return localNames.prefix(2).joined(separator: " & ")
        }
        if remoteNames.count == 1 {
            return remoteNames[0]
        }
        if !remoteNames.isEmpty {
            return remoteNames.prefix(2).joined(separator: " & ")
        }
        let visibleNames = groups
            .filter { $0.kind == .tag }
            .flatMap(\.names)
        return visibleNames.prefix(2).joined(separator: " & ")
    }

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 5) {
            HStack(spacing: -4) {
                ForEach(Array(groups.prefix(3).enumerated()), id: \.element.id) { index, group in
                    Image(systemName: "tag.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(group.kind.color(in: palette))
                        .frame(width: 11, height: 13)
                        .zIndex(Double(groups.count - index))
                }
            }
            Text(summaryText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 190)
        }
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(Rectangle())
        .onHover(perform: updateHoverState)
        .popover(
            isPresented: $showsDetails,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            decorationDetails(palette: palette)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            groups
                .map { $0.names.joined(separator: ", ") }
                .joined(separator: "；")
        )
    }

    /// 构建与 IDEA 一致的完整引用悬浮详情。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 按 HEAD、本地、远程和标签分组的引用列表。
    private func decorationDetails(palette: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(groups) { group in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(group.kind.color(in: palette))
                        .frame(width: 13, height: 15)
                    Text(group.names.joined(separator: ", "))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(9)
        .frame(width: 220, alignment: .leading)
    }

    /// 根据鼠标进入或离开状态立即切换引用详情。
    ///
    /// - Parameter hovering: 鼠标当前是否停留在引用摘要区域。
    /// - Returns: 无返回值。
    private func updateHoverState(_ hovering: Bool) {
        showsDetails = hovering
    }
}

/// IDEA 风格的单行提交记录。
private struct CompactCommitRow: View {
    let commit: GitCommit
    let graphIndex: Int
    let isLast: Bool
    let isSelected: Bool
    let isContainedInHead: Bool
    let showsGraph: Bool
    let showsHash: Bool
    let graphLayout: CommitGraphLayout?
    let graphWidth: CGFloat
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 8) {
            if showsGraph {
                CompactCommitGraphCell(
                    commit: commit,
                    graphIndex: graphIndex,
                    isLast: isLast,
                    layout: graphLayout
                )
                .frame(width: graphWidth)
            }

            HStack(spacing: 6) {
                Text(commit.subject)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                if showsHash {
                    Text(commit.shortHash)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.tertiaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            if !commit.decorations.isEmpty {
                CompactCommitDecorationSummary(decorations: commit.decorations)
            }

            Text(commit.author)
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .frame(width: 92, alignment: .leading)

            Text(formattedDate(commit.authoredAt))
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .frame(width: 116, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 31)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .background(rowBackground(palette: palette))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("选择提交")) {
            onSelect()
        }
    }

    /// 计算提交行背景，选中态优先于当前 HEAD 的包含关系底色。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: IDEA 风格选中底色、包含关系深色底或透明背景。
    private func rowBackground(palette: ThemePalette) -> Color {
        if isSelected {
            return palette.selection.opacity(0.70)
        }
        if isContainedInHead {
            return palette.containedCommit
        }
        return Color.clear
    }

    /// 格式化提交时间。
    ///
    /// - Parameter date: Git 提交时间。
    /// - Returns: 今天与昨天使用相对日期，其余显示完整数字日期和时间。
    private func formattedDate(_ date: Date?) -> String {
        guard let date else {
            return "—"
        }
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) {
            return "今天 \(time)"
        }
        if calendar.isDateInYesterday(date) {
            return "昨天 \(time)"
        }
        return date.formatted(date: .numeric, time: .shortened)
    }
}

/// 提交图谱单元。
private struct CompactCommitGraphCell: View {
    let commit: GitCommit
    let graphIndex: Int
    let isLast: Bool
    let layout: CommitGraphLayout?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        GeometryReader { proxy in
            if let layout {
                ZStack {
                    passThroughPaths(layout: layout, height: proxy.size.height)
                    parentPaths(layout: layout, height: proxy.size.height)
                    Circle()
                        .fill(palette.background)
                        .frame(width: 9, height: 9)
                        .overlay(
                            Circle()
                                .stroke(color(for: layout.nodeColor), lineWidth: 2)
                        )
                        .position(
                            x: laneX(layout.nodeLane),
                            y: proxy.size.height / 2
                        )
                }
            }
        }
        .frame(height: 31)
    }

    /// 绘制输入轨道到节点或输出轨道的连续路径。
    ///
    /// - Parameters:
    ///   - layout: 当前行拓扑布局。
    ///   - height: 当前图谱单元高度。
    /// - Returns: 输入及贯穿路径视图。
    private func passThroughPaths(
        layout: CommitGraphLayout,
        height: CGFloat
    ) -> some View {
        ZStack {
            ForEach(Array(layout.topLanes.enumerated()), id: \.offset) { lane, hash in
                let laneColor = layout.topLaneColors[lane]
                if lane == layout.nodeLane {
                    Path { path in
                        path.move(to: CGPoint(x: laneX(lane), y: 0))
                        path.addLine(to: CGPoint(x: laneX(lane), y: height / 2))
                    }
                    .stroke(
                        color(for: laneColor),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                    )
                } else if let bottomLane = layout.bottomLanes.firstIndex(of: hash) {
                    Path { path in
                        path.move(to: CGPoint(x: laneX(lane), y: 0))
                        path.addCurve(
                            to: CGPoint(x: laneX(bottomLane), y: height),
                            control1: CGPoint(x: laneX(lane), y: height * 0.46),
                            control2: CGPoint(x: laneX(bottomLane), y: height * 0.54)
                        )
                    }
                    .stroke(
                        color(for: laneColor),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                    )
                }
            }
        }
    }

    /// 绘制当前节点到所有父提交输出轨道的路径。
    ///
    /// - Parameters:
    ///   - layout: 当前行拓扑布局。
    ///   - height: 当前图谱单元高度。
    /// - Returns: 父提交分叉与合并路径视图。
    private func parentPaths(
        layout: CommitGraphLayout,
        height: CGFloat
    ) -> some View {
        ZStack {
            ForEach(Array(layout.parentLanes.enumerated()), id: \.offset) { index, parentLane in
                Path { path in
                    path.move(
                        to: CGPoint(
                            x: laneX(layout.nodeLane),
                            y: height / 2
                        )
                    )
                    path.addCurve(
                        to: CGPoint(x: laneX(parentLane), y: height),
                        control1: CGPoint(x: laneX(layout.nodeLane), y: height * 0.68),
                        control2: CGPoint(x: laneX(parentLane), y: height * 0.78)
                    )
                }
                .stroke(
                    color(for: layout.parentColors[index]),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
            }
        }
    }

    /// 计算指定轨道的水平坐标。
    ///
    /// - Parameter lane: 从零开始的轨道索引。
    /// - Returns: 当前图谱单元内的 X 坐标。
    private func laneX(_ lane: Int) -> CGFloat {
        CGFloat(8 + lane * 11)
    }

    /// 根据持久化轨道颜色索引返回线路颜色。
    ///
    /// - Parameter colorIndex: 图谱布局分配的轨道颜色索引。
    /// - Returns: 当前轨道颜色。
    private func color(for colorIndex: Int) -> Color {
        let palette = ThemePalette(scheme: colorScheme)
        let colors: [Color] = [
            palette.warning,
            palette.success,
            palette.accent,
            .orange,
            palette.remote,
            .mint
        ]
        return colors[colorIndex % colors.count]
    }
}

/// 分支或标签命名弹窗。
private struct CompactNamePromptSheet: View {
    let title: String
    let placeholder: String
    @Binding var value: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            TextField(placeholder, text: $value)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .onSubmit(onConfirm)
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                Button("确定", action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 360)
        .background(palette.panelStrong)
    }
}

/// 使用 AppKit 精确控制提交消息的字体、行高和插入光标高度。
private struct CompactCommitMessageTextView: NSViewRepresentable {
    @Binding var text: String

    /// 创建文本变更协调器。
    ///
    /// - Returns: 负责把 AppKit 文本同步回 SwiftUI 绑定的协调器。
    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    /// 创建提交消息滚动输入框。
    ///
    /// - Parameter context: SwiftUI 视图创建上下文。
    /// - Returns: 包含紧凑 `NSTextView` 的原生滚动视图。
    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }
        textView.delegate = context.coordinator
        textView.string = text
        textView.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.textContainer?.lineFragmentPadding = 0
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        return scrollView
    }

    /// 将外部提交消息同步到原生文本输入框。
    ///
    /// - Parameters:
    ///   - nsView: 当前原生滚动视图。
    ///   - context: SwiftUI 更新上下文。
    /// - Returns: 无返回值。
    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else {
            return
        }
        if textView.string != text {
            textView.string = text
        }
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
    }

    /// 负责桥接 `NSTextViewDelegate` 与 SwiftUI 绑定。
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String

        /// 创建文本桥接协调器。
        ///
        /// - Parameter text: 提交消息绑定。
        /// - Returns: 已初始化的协调器。
        init(text: Binding<String>) {
            _text = text
        }

        /// 在原生文本发生变化时更新 SwiftUI 状态。
        ///
        /// - Parameter notification: AppKit 文本变更通知。
        /// - Returns: 无返回值。
        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            text = textView.string
        }
    }
}

/// IDEA 变更树中的紧凑文件行。
private struct CompactIdeaChangeRow: View {
    let change: WorkingTreeChange
    let scope: ChangeDiffScope
    let isChecked: Bool
    let isSelected: Bool
    let indentation: CGFloat
    let showsParentPath: Bool
    let onSelect: () -> Void
    let onToggleStage: () -> Void
    let onDiscard: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 6) {
            Button(action: onToggleStage) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(isChecked ? palette.accent : palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .help(isChecked ? "取消暂存" : "暂存文件")

            Button(action: onSelect) {
                HStack(spacing: 6) {
                    Image(systemName: fileIcon)
                        .font(.system(size: 12))
                        .foregroundStyle(statusColor(palette: palette))
                        .frame(width: 15)
                    Text(fileName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(statusColor(palette: palette))
                        .lineLimit(1)
                    if showsParentPath && parentPath != "." {
                        Text(parentPath)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 34 + indentation)
        .padding(.trailing, 8)
        .frame(height: 28)
        .background(isSelected ? palette.selection : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button(isChecked ? "取消暂存" : "暂存文件") {
                onToggleStage()
            }
            Button("显示差异") {
                onSelect()
            }
            Button("复制相对路径") {
                copyPath()
            }
            if scope == .unstaged && !change.isIgnored {
                Divider()
                Button("回滚…", role: .destructive) {
                    onDiscard()
                }
            }
        }
    }

    private var fileIcon: String {
        if change.isUntracked {
            return "doc.badge.plus"
        }
        if change.indexStatus == "D" || change.workTreeStatus == "D" {
            return "doc.badge.minus"
        }
        if change.indexStatus == "R" || change.workTreeStatus == "R" {
            return "arrow.left.arrow.right"
        }
        if change.isIgnored {
            return "eye.slash"
        }
        return "doc.text"
    }

    private var fileName: String {
        URL(fileURLWithPath: change.path).lastPathComponent
    }

    private var parentPath: String {
        let path = (change.path as NSString).deletingLastPathComponent
        return path.isEmpty ? "." : path
    }

    /// 根据文件状态返回语义色。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 文件状态对应的颜色。
    private func statusColor(palette: ThemePalette) -> Color {
        if change.isIgnored {
            return palette.tertiaryText
        }
        if change.indexStatus == "D" || change.workTreeStatus == "D" {
            return palette.danger
        }
        if change.isUntracked {
            return palette.danger
        }
        if scope == .staged {
            return palette.success
        }
        return palette.primaryText
    }

    /// 将仓库相对路径复制到系统剪贴板。
    ///
    /// - Returns: 无返回值。
    private func copyPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(change.path, forType: .string)
    }
}

/// 差异预览标题。
private struct CompactDiffHeader: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .foregroundStyle(palette.accent)
            if let change = model.selectedChange {
                Text(URL(fileURLWithPath: change.path).lastPathComponent)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                Text(model.selectedChangeDiffScope == .staged ? "暂存区" : change.statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Button {
                    if model.selectedChangeDiffScope == .staged {
                        model.unstage(change)
                    } else {
                        model.stage(change)
                    }
                } label: {
                    Text(model.selectedChangeDiffScope == .staged ? "取消暂存" : "暂存")
                }
                .font(.system(size: 12, weight: .semibold))
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .background(model.hasCustomBackground ? Color.clear : palette.panel)
    }
}

/// 精简 Diff 浏览器。
private struct CompactDiffViewer: View {
    let diff: String

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        Group {
            if diff.isEmpty {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 24))
                    .foregroundStyle(palette.tertiaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(
                            Array(diff.components(separatedBy: .newlines).enumerated()),
                            id: \.offset
                        ) { index, line in
                            CompactDiffLine(number: index + 1, line: line)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(diff)
                .defaultScrollAnchor(.topLeading)
            }
        }
        .background(model.hasCustomBackground ? Color.clear : palette.background)
    }
}

/// 带行号的 Diff 行。
private struct CompactDiffLine: View {
    let number: Int
    let line: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 14) {
            Text("\(number)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(palette.tertiaryText)
                .frame(width: 34, alignment: .trailing)
            Text(line.isEmpty ? " " : line)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(foregroundColor(palette: palette))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 22)
        .background(backgroundColor(palette: palette))
    }

    /// 计算 Diff 行前景色。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 与行类型对应的文本颜色。
    private func foregroundColor(palette: ThemePalette) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") {
            return palette.success
        }
        if line.hasPrefix("-") && !line.hasPrefix("---") {
            return palette.danger
        }
        if line.hasPrefix("@@") {
            return palette.accent
        }
        return palette.primaryText
    }

    /// 计算 Diff 行背景色。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 与行类型对应的背景色。
    private func backgroundColor(palette: ThemePalette) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") {
            return palette.success.opacity(0.10)
        }
        if line.hasPrefix("-") && !line.hasPrefix("---") {
            return palette.danger.opacity(0.10)
        }
        if line.hasPrefix("@@") {
            return palette.accent.opacity(0.08)
        }
        return Color.clear
    }
}

/// 固定在变更页面底部的精简提交栏。
private struct CompactCommitBar: View {
    let stagedCount: Int

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "message")
                    .foregroundStyle(palette.tertiaryText)
                TextField("提交信息", text: $model.commitMessage)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.primaryText)
                    .onSubmit {
                        model.commitStagedChanges()
                    }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(palette.background)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(palette.accent.opacity(0.55), lineWidth: 1)
            )

            Button {
                model.commitStagedChanges()
            } label: {
                Label("提交", systemImage: "checkmark.circle")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(
                stagedCount == 0
                    || model.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || model.isRunningCommand
            )
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
        .background(palette.panel)
        .overlay(alignment: .top) {
            ThemeDivider()
        }
    }
}

#if false
/// 已从产品中移除的旧命令中心列表行。
private struct CompactCommandRow: View {
    let preset: CompactGitCommandPreset
    let isSelected: Bool
    let onSelect: () -> Void
    let onRun: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 14) {
            Image(systemName: preset.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(riskColor(palette: palette))
                .frame(width: 38, height: 38)
                .background(riskColor(palette: palette).opacity(0.13))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(preset.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text(preset.command)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let risk = preset.risk {
                StatusBadge(text: risk, color: riskColor(palette: palette))
            }

            Button(action: onRun) {
                Image(systemName: "play.fill")
            }
            .buttonStyle(IconButtonStyle())
            .help("运行 \(preset.command)")
        }
        .padding(.horizontal, 24)
        .frame(height: 70)
        .background(isSelected ? palette.selection : Color.clear)
        .overlay(alignment: .bottom) {
            ThemeDivider()
        }
    }

    /// 根据命令风险返回语义色。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 命令图标和风险徽标颜色。
    private func riskColor(palette: ThemePalette) -> Color {
        guard let risk = preset.risk else {
            return palette.accent
        }
        return risk == "危险" || risk.contains("删除") ? palette.danger : palette.warning
    }
}

/// 命令输出弹窗。
private struct CompactCommandOutputSheet: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("命令输出")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text(model.commandInput.isEmpty ? "系统 Git" : model.commandInput)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer()
                if model.isRunningCommand {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("关闭") {
                    dismiss()
                }
                .buttonStyle(QuietButtonStyle())
            }
            .padding(.horizontal, 20)
            .frame(height: 68)
            .background(palette.panel)

            ThemeDivider()

            ScrollView([.horizontal, .vertical]) {
                Text(model.commandOutput)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(palette.background)
        }
        .frame(minWidth: 760, minHeight: 480)
        .background(palette.background)
    }
}
#endif

/// 变更页面的状态筛选。
private enum CompactChangeScope: String, CaseIterable, Identifiable {
    case all
    case staged
    case unstaged

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "全部变更"
        case .staged:
            return "已暂存"
        case .unstaged:
            return "未暂存"
        }
    }
}

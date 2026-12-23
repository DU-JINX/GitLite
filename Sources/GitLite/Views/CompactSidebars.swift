import AppKit
import SwiftUI

/// 表示 IDEA 分支树中可递归嵌套的分支或目录节点。
private indirect enum BranchTreeNode: Identifiable {
    case branch(GitBranch)
    case folder(id: String, name: String, children: [BranchTreeNode])

    var id: String {
        switch self {
        case .branch(let branch):
            return branch.id
        case .folder(let id, _, _):
            return "folder:\(id)"
        }
    }

    var sortName: String {
        switch self {
        case .branch(let branch):
            return branch.name.split(separator: "/").last.map(String.init) ?? branch.name
        case .folder(_, let name, _):
            return name
        }
    }

    var isCurrentBranch: Bool {
        guard case .branch(let branch) = self else {
            return false
        }
        return branch.isCurrent
    }

    var branch: GitBranch? {
        guard case .branch(let branch) = self else {
            return nil
        }
        return branch
    }
}

/// 分支树在当前展开状态下压平后的可见行。
private enum BranchTreeVisibleRow: Identifiable {
    case branch(GitBranch, displayName: String, depth: Int)
    case folder(folderID: String, name: String, depth: Int)

    var id: String {
        switch self {
        case .branch(let branch, _, _):
            return "branch:\(branch.id)"
        case .folder(let folderID, _, _):
            return folderID
        }
    }
}

/// 提交与变更页面共用的 IDEA 风格分支侧栏。
struct CompactContextSidebarView: View {
    let isCollapsed: Bool
    let onToggleCollapse: () -> Void

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var isCreatingBranch = false
    @ViewState private var newBranchName = ""
    @ViewState private var showsLocalBranches = true
    @ViewState private var showsRemoteBranches = true
    @ViewState private var showsTags = true
    @ViewState private var showsOnlyMyBranches = false
    @ViewState private var showsBranchPaneSettings = false
    @ViewState private var expandedFolders: Set<String> = []
    @ViewState private var didInitializeFolderExpansion = false
    @ViewState private var branchPendingDeletion: GitBranch?
    @ViewState private var branchPendingRebase: GitBranch?
    @ViewState private var remoteBranchPendingDeletion: GitBranch?
    @ViewState private var branchPendingRename: GitBranch?
    @ViewState private var branchCreationBase: GitBranch?
    @ViewState private var renamedBranchName = ""
    @ViewState private var worktreeSourceBranch: GitBranch?
    @ViewState private var worktreePath = ""
    @ViewState private var worktreeNewBranchName = ""
    @AppStorage("branchGroupByDirectory") private var groupsBranchesByDirectory = true
    @AppStorage("branchShowTags") private var showsTagSection = true
    @AppStorage("gitTerminalToolWindowExpanded")
    private var isTerminalExpanded = false

    private var currentLocalBranch: GitBranch? {
        model.details?.localBranches.first(where: \.isCurrent)
    }

    private var localBranchesAreVisible: Bool {
        showsLocalBranches || !model.branchSearch.isEmpty
    }

    private var remoteBranchesAreVisible: Bool {
        showsRemoteBranches || !model.branchSearch.isEmpty
    }

    private var tagsAreVisible: Bool {
        showsTags || !model.branchSearch.isEmpty
    }

    private var visibleLocalBranches: [GitBranch] {
        guard showsOnlyMyBranches else {
            return model.filteredLocalBranches
        }
        let myBranchIDs = model.details?.myBranchIDs ?? []
        return model.filteredLocalBranches.filter {
            myBranchIDs.contains($0.id)
        }
    }

    private var visibleRemoteBranches: [GitBranch] {
        guard showsOnlyMyBranches else {
            return model.filteredRemoteBranches
        }
        let myBranchIDs = model.details?.myBranchIDs ?? []
        return model.filteredRemoteBranches.filter {
            myBranchIDs.contains($0.id)
        }
    }

    /// 分支树构建输入的等值快照；任一项变化才重建树。
    private struct BranchTreeCacheInputs: Equatable {
        let localBranches: [GitBranch]
        let remoteBranches: [GitBranch]
        let groupsByDirectory: Bool
        let favoriteBranchIDs: Set<String>
        let repositoryID: String?
    }

    /// 缓存的分支树节点：树构建包含递归分组与本地化排序，
    /// 只在输入变化时重建，避免每次 model 发布都全量重算。
    @ViewState private var cachedLocalTreeNodes: [BranchTreeNode] = []
    @ViewState private var cachedRemoteTreeNodes: [BranchTreeNode] = []

    private var branchTreeCacheInputs: BranchTreeCacheInputs {
        BranchTreeCacheInputs(
            localBranches: visibleLocalBranches,
            remoteBranches: visibleRemoteBranches,
            groupsByDirectory: groupsBranchesByDirectory,
            favoriteBranchIDs: model.favoriteBranchIDs,
            repositoryID: model.selectedRepositoryID
        )
    }

    private var localTreeNodes: [BranchTreeNode] {
        cachedLocalTreeNodes
    }

    private var remoteTreeNodes: [BranchTreeNode] {
        cachedRemoteTreeNodes
    }

    /// 按最新输入重建两棵分支树缓存。
    private func rebuildBranchTrees() {
        cachedLocalTreeNodes = treeNodes(from: visibleLocalBranches)
        cachedRemoteTreeNodes = treeNodes(from: visibleRemoteBranches)
    }

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 0) {
            quickActionRail(palette: palette)
                .popover(
                    isPresented: $showsBranchPaneSettings,
                    attachmentAnchor: .rect(.bounds),
                    arrowEdge: .leading
                ) {
                    branchPaneSettings(palette: palette)
                }

            if !isCollapsed {
                palette.divider
                    .opacity(model.hasCustomBackground ? 0.55 : 1)
                    .frame(width: 1)

                VStack(spacing: 0) {
                    SearchField(
                        placeholder: "分支或标签",
                        text: $model.branchSearch,
                        showsPlaceholder: true
                    )
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .help("搜索分支或标签")

                    if model.isLoadingDetails {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                headReferenceRow(palette: palette)
                                localBranchSection(palette: palette)
                                remoteBranchSection(palette: palette)
                                tagSection(palette: palette)
                            }
                            .padding(.bottom, 8)
                        }
                    }
                }
            }
        }
        .background(model.hasCustomBackground ? Color.clear : palette.panel)
        .onAppear {
            rebuildBranchTrees()
            expandAllFoldersIfNeeded()
        }
        .onChange(of: branchTreeCacheInputs) { _, _ in
            rebuildBranchTrees()
        }
        .onChange(of: model.selectedRepositoryID) { _, _ in
            resetDefaultExpansion()
        }
        .onChange(of: model.isLoadingDetails) { _, isLoading in
            if !isLoading {
                expandAllFoldersIfNeeded()
            }
        }
        .sheet(isPresented: $isCreatingBranch) {
            CompactCreateBranchSheet(
                branchName: $newBranchName,
                onCancel: {
                    isCreatingBranch = false
                },
                onCreate: {
                    model.createBranch(name: newBranchName, from: branchCreationBase)
                    isCreatingBranch = false
                }
            )
        }
        .sheet(item: $branchPendingRename) { branch in
            CompactRenameBranchSheet(
                branchName: branch.name,
                renamedBranchName: $renamedBranchName,
                onCancel: {
                    branchPendingRename = nil
                },
                onRename: {
                    model.rename(branch: branch, to: renamedBranchName)
                    branchPendingRename = nil
                }
            )
        }
        .sheet(item: $worktreeSourceBranch) { branch in
            CompactCreateWorktreeSheet(
                sourceBranchName: branch.name,
                worktreePath: $worktreePath,
                newBranchName: $worktreeNewBranchName,
                onBrowse: chooseWorktreeDirectory,
                onCancel: {
                    worktreeSourceBranch = nil
                },
                onCreate: {
                    model.createWorktree(
                        from: branch,
                        path: worktreePath,
                        newBranchName: worktreeNewBranchName
                    )
                    worktreeSourceBranch = nil
                }
            )
        }
        .sheet(item: $model.branchComparison) { comparison in
            CompactBranchComparisonSheet(
                comparison: comparison,
                onClose: model.dismissBranchComparison
            )
        }
        .alert(
            "删除本地分支？",
            isPresented: Binding(
                get: { branchPendingDeletion != nil },
                set: { if !$0 { branchPendingDeletion = nil } }
            ),
            presenting: branchPendingDeletion
        ) { branch in
            Button("取消", role: .cancel) {
                branchPendingDeletion = nil
            }
            Button("删除", role: .destructive) {
                model.delete(branch: branch)
                branchPendingDeletion = nil
            }
        } message: { branch in
            Text("将执行 git branch -d \(branch.name)。未合并分支会由 Git 拒绝删除。")
        }
        .alert(
            "变基到 \(branchPendingRebase?.name ?? "")？",
            isPresented: Binding(
                get: { branchPendingRebase != nil },
                set: { if !$0 { branchPendingRebase = nil } }
            ),
            presenting: branchPendingRebase
        ) { branch in
            Button("取消", role: .cancel) {
                branchPendingRebase = nil
            }
            Button("变基") {
                model.rebase(onto: branch)
                branchPendingRebase = nil
            }
        }
        .alert(
            "删除远程分支？",
            isPresented: Binding(
                get: { remoteBranchPendingDeletion != nil },
                set: { if !$0 { remoteBranchPendingDeletion = nil } }
            ),
            presenting: remoteBranchPendingDeletion
        ) { branch in
            Button("取消", role: .cancel) {
                remoteBranchPendingDeletion = nil
            }
            Button("删除", role: .destructive) {
                model.deleteRemote(branch: branch)
                remoteBranchPendingDeletion = nil
            }
        } message: { branch in
            Text(branch.name)
        }
    }

    /// 构建 IDEA 风格的分支快捷操作竖栏。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 根据所选分支实时启用或禁用操作的窄栏。
    private func quickActionRail(palette: ThemePalette) -> some View {
        let selectedBranch = model.selectedBranch
        let hasSelection = selectedBranch != nil
        let canChangeRepository = !model.isRunningCommand
        let canOperateSelection = hasSelection && canChangeRepository
        let canTransferSelectedBranch = selectedBranch?.isRemote == false
            && model.synchronizationBlockReason == nil
        let canDelete = selectedBranch?.isCurrent == false && canChangeRepository
        let canCompare = selectedBranch?.isCurrent == false
        let hasMyBranches = !(model.details?.myBranchIDs.isEmpty ?? true)

        return VStack(spacing: 2) {
            CompactSidebarRailButton(
                icon: isCollapsed ? "chevron.right" : "chevron.left",
                helpText: isCollapsed ? "展开分支面板" : "收起分支面板",
                isEnabled: true,
                palette: palette,
                action: onToggleCollapse
            )

            railDivider(palette: palette)

            CompactSidebarRailButton(
                icon: "plus",
                helpText: selectedBranch.map {
                    "从 \($0.name) 新建分支"
                } ?? "请先选择分支",
                isEnabled: canOperateSelection,
                palette: palette
            ) {
                prepareBranchCreation(from: selectedBranch)
            }

            CompactSidebarRailButton(
                icon: "arrow.down.left",
                helpText: model.synchronizationBlockReason ?? selectedBranch.map {
                    $0.isCurrent ? "拉取 \($0.name)（合并，不变基）" : "更新 \($0.name)（仅快进）"
                } ?? "请先选择本地分支",
                isEnabled: canTransferSelectedBranch,
                palette: palette
            ) {
                pullSelectedBranch()
            }

            CompactSidebarRailButton(
                icon: "trash",
                helpText: selectedBranch?.isRemote == true
                    ? "删除所选远程分支"
                    : "删除所选本地分支",
                isEnabled: canDelete,
                palette: palette,
                action: prepareSelectedBranchDeletion
            )

            CompactSidebarRailButton(
                icon: "arrow.left.arrow.right",
                helpText: "与当前分支比较",
                isEnabled: canCompare,
                palette: palette
            ) {
                if let selectedBranch {
                    model.compareWithCurrent(selectedBranch)
                }
            }

            CompactSidebarRailButton(
                icon: "magnifyingglass",
                helpText: hasMyBranches
                    ? (showsOnlyMyBranches ? "显示全部分支" : "仅显示我的分支")
                    : "未检测到当前 Git 用户创建的分支",
                isEnabled: hasMyBranches,
                palette: palette,
                activeColor: showsOnlyMyBranches ? palette.accent : nil
            ) {
                toggleMyBranchesFilter()
            }

            CompactSidebarRailButton(
                icon: "arrow.up.right",
                helpText: model.synchronizationBlockReason ?? selectedBranch.map {
                    "推送 \($0.name)"
                } ?? "请先选择本地分支",
                isEnabled: canTransferSelectedBranch,
                palette: palette
            ) {
                pushSelectedBranch()
            }

            railDivider(palette: palette)

            CompactSidebarRailButton(
                icon: selectedBranch.map(model.isFavorite) == true
                    ? "star.fill"
                    : "star",
                helpText: selectedBranch.map(model.isFavorite) == true
                    ? "取消收藏所选分支"
                    : "收藏所选分支",
                isEnabled: hasSelection,
                palette: palette,
                activeColor: selectedBranch.map(model.isFavorite) == true
                    ? palette.warning
                    : nil
            ) {
                if let selectedBranch {
                    model.toggleFavorite(selectedBranch)
                }
            }

            CompactSidebarRailButton(
                icon: "scope",
                helpText: "在日志中导航到所选分支 Head",
                isEnabled: hasSelection,
                palette: palette,
                action: navigateToSelectedBranch
            )

            CompactSidebarRailButton(
                icon: "gearshape",
                helpText: "分支窗格设置",
                isEnabled: true,
                palette: palette
            ) {
                showsBranchPaneSettings = true
            }

            CompactSidebarRailButton(
                icon: "folder",
                helpText: groupsBranchesByDirectory
                    ? "取消按目录分组"
                    : "按目录分组",
                isEnabled: model.details != nil,
                palette: palette,
                activeColor: groupsBranchesByDirectory ? palette.accent : nil
            ) {
                groupsBranchesByDirectory.toggle()
                setAllSections(expanded: true)
            }

            railDivider(palette: palette)

            CompactSidebarRailButton(
                icon: "terminal",
                helpText: isTerminalExpanded ? "收起 Git 终端" : "展开 Git 终端",
                isEnabled: model.selectedRepository != nil,
                palette: palette,
                activeColor: isTerminalExpanded ? palette.accent : nil,
                isActive: isTerminalExpanded
            ) {
                isTerminalExpanded.toggle()
            }

            Spacer(minLength: 4)

            CompactSidebarRailButton(
                icon: "chevron.down.2",
                helpText: "全部展开",
                isEnabled: !isCollapsed && model.details != nil,
                palette: palette
            ) {
                setAllSections(expanded: true)
            }

            CompactSidebarRailButton(
                icon: "chevron.up.2",
                helpText: "全部收起",
                isEnabled: !isCollapsed && model.details != nil,
                palette: palette
            ) {
                setAllSections(expanded: false)
            }
        }
        .padding(.vertical, 5)
        .frame(width: 35)
        .frame(maxHeight: .infinity)
    }

    /// 构建快捷栏中的分组分割线。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 与自定义背景兼容的短分割线。
    private func railDivider(palette: ThemePalette) -> some View {
        palette.divider
            .opacity(model.hasCustomBackground ? 0.55 : 1)
            .frame(width: 18, height: 1)
            .padding(.vertical, 2)
    }

    /// 构建 IDEA 分支窗格设置。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 标签显示设置。
    private func branchPaneSettings(palette: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showsTagSection.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .opacity(showsTagSection ? 1 : 0)
                        .frame(width: 14)
                    Text("显示标签")
                    Spacer(minLength: 12)
                }
                .font(.system(size: 12))
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .frame(width: 196)
        .background(palette.panelStrong)
    }

    /// 构建与 IDEA 一致的轻量 HEAD 语义标题。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 不重复承载分支操作的 HEAD 标题行。
    private func headReferenceRow(palette: ThemePalette) -> some View {
        HStack {
            Text("HEAD(当前分支)")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.primaryText)
            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(height: 28)
        .overlay(alignment: .top) {
            ThemeDivider()
        }
    }

    /// 构建默认展开的本地分支树。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 本地分支分组及其目录。
    private func localBranchSection(palette: ThemePalette) -> some View {
        VStack(spacing: 0) {
            branchSectionHeader(
                title: "本地",
                count: visibleLocalBranches.count,
                isExpanded: localBranchesAreVisible
            ) {
                showsLocalBranches.toggle()
            }
            if localBranchesAreVisible {
                ForEach(
                    visibleBranchRows(
                        from: localTreeNodes,
                        isRemote: false,
                        depth: 0
                    )
                ) { row in
                    branchTreeRow(row, palette: palette)
                }
            }
        }
    }

    /// 构建默认展开的远程分支树。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 远程分支分组及其远程目录。
    private func remoteBranchSection(palette: ThemePalette) -> some View {
        VStack(spacing: 0) {
            branchSectionHeader(
                title: "远程",
                count: visibleRemoteBranches.count,
                isExpanded: remoteBranchesAreVisible
            ) {
                showsRemoteBranches.toggle()
            }
            if remoteBranchesAreVisible {
                ForEach(
                    visibleBranchRows(
                        from: remoteTreeNodes,
                        isRemote: true,
                        depth: 0
                    )
                ) { row in
                    branchTreeRow(row, palette: palette)
                }
            }
        }
    }

    /// 构建标签分组。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 标签树；没有标签时返回空视图。
    @ViewBuilder
    private func tagSection(palette: ThemePalette) -> some View {
        if showsTagSection, !model.filteredTags.isEmpty {
            VStack(spacing: 0) {
                branchSectionHeader(
                    title: "标签",
                    count: model.filteredTags.count,
                    isExpanded: tagsAreVisible
                ) {
                    showsTags.toggle()
                }
                if tagsAreVisible {
                    ForEach(model.filteredTags) { tag in
                        Button {
                            model.activeTab = .log
                            model.setLogReferenceFilter(tag.name)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "tag")
                                    .font(.system(size: 11))
                                    .frame(width: 16)
                                Text(tag.name)
                                    .font(.system(size: 13, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                            }
                            .foregroundStyle(palette.secondaryText)
                            .padding(.leading, 24)
                            .padding(.trailing, 8)
                            .frame(height: 27)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(
                            model.logReferenceFilter == tag.name
                                ? palette.selection
                                : Color.clear
                        )
                        .contextMenu {
                            Button("复制标签名") {
                                copyText(tag.name)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 构建一个可折叠分支分组标题。
    ///
    /// - Parameters:
    ///   - title: 分组名称。
    ///   - count: 分组条目数。
    ///   - isExpanded: 当前是否展开。
    ///   - action: 点击后的折叠切换操作。
    /// - Returns: 分组标题视图。
    private func branchSectionHeader(
        title: String,
        count: Int,
        isExpanded: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 10)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(ThemePalette(scheme: colorScheme).secondaryText)
        .accessibilityLabel("\(title)，\(count) 个条目")
    }

    /// 按当前展开状态把分支树压平成稳定标识的可见行。
    ///
    /// - Parameters:
    ///   - nodes: 当前层级的分支树节点。
    ///   - isRemote: 当前节点是否属于远程树。
    ///   - depth: 当前层级在分组标题下的目录深度。
    /// - Returns: 可交给单个 ForEach 渲染的可见行数组。
    private func visibleBranchRows(
        from nodes: [BranchTreeNode],
        isRemote: Bool,
        depth: Int
    ) -> [BranchTreeVisibleRow] {
        var rows: [BranchTreeVisibleRow] = []
        for node in nodes {
            switch node {
            case .branch(let branch):
                // 目录分组开启时目录名提供上下文，只显示最后一段；
                // 平铺模式必须保留完整名称，否则 feature/login 和
                // hotfix/login 都会显示成 login。
                rows.append(
                    .branch(
                        branch,
                        displayName: groupsBranchesByDirectory
                            ? node.sortName
                            : branch.name,
                        depth: depth
                    )
                )
            case .folder(let id, let name, let children):
                let folderID = (isRemote ? "remote:" : "local:") + id
                rows.append(
                    .folder(folderID: folderID, name: name, depth: depth)
                )
                let isExpanded = expandedFolders.contains(folderID)
                    || !model.branchSearch.isEmpty
                if isExpanded {
                    rows.append(
                        contentsOf: visibleBranchRows(
                            from: children,
                            isRemote: isRemote,
                            depth: depth + 1
                        )
                    )
                }
            }
        }
        return rows
    }

    /// 渲染压平后的分支行或目录行。
    ///
    /// - Parameters:
    ///   - row: 需要渲染的可见行。
    ///   - palette: 当前主题颜色。
    /// - Returns: 分支行或可折叠目录标题行。
    @ViewBuilder
    private func branchTreeRow(
        _ row: BranchTreeVisibleRow,
        palette: ThemePalette
    ) -> some View {
        switch row {
        case .branch(let branch, let displayName, let depth):
            branchRow(branch, displayName: displayName, indent: depth + 1)
        case .folder(let folderID, let name, let depth):
            branchFolderHeader(
                folderID: folderID,
                name: name,
                depth: depth,
                palette: palette
            )
        }
    }

    /// 构建可点击展开或收起的目录标题行。
    ///
    /// - Parameters:
    ///   - folderID: 含本地或远程前缀的目录展开状态标识。
    ///   - name: 当前层显示的目录名称。
    ///   - depth: 当前目录在分组标题下的深度。
    ///   - palette: 当前主题颜色。
    /// - Returns: 可折叠目录标题视图。
    private func branchFolderHeader(
        folderID: String,
        name: String,
        depth: Int,
        palette: ThemePalette
    ) -> some View {
        let isExpanded = expandedFolders.contains(folderID)
            || !model.branchSearch.isEmpty
        return Button {
            if expandedFolders.contains(folderID) {
                expandedFolders.remove(folderID)
            } else {
                expandedFolders.insert(folderID)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 10)
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .frame(width: 15)
                Text(name)
                    .font(.system(size: 13, design: .monospaced))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.leading, CGFloat(8 + (depth + 1) * 14))
            .padding(.trailing, 8)
            .frame(height: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.secondaryText)
    }

    /// 构建可选择但不会立即切换的分支行。
    ///
    /// - Parameters:
    ///   - branch: 需要展示的分支。
    ///   - displayName: 树中显示的相对名称。
    ///   - indent: 树层级缩进。
    /// - Returns: 带右键 Git 操作的分支行。
    private func branchRow(
        _ branch: GitBranch,
        displayName: String,
        indent: Int
    ) -> some View {
        CompactBranchRow(
            branch: branch,
            displayName: displayName,
            isSelected: model.selectedBranchID == branch.id,
            isFavorite: model.isFavorite(branch),
            leadingIndent: indent,
            onSelect: {
                model.selectBranch(branch)
            }
        )
        .contextMenu {
            if branch.isRemote {
                remoteBranchMenu(branch)
            } else if branch.isCurrent {
                currentBranchMenu(branch)
            } else {
                localBranchMenu(branch)
            }
        }
    }

    /// 根据目录分组设置生成分支树节点。
    ///
    /// - Parameter branches: 当前筛选后可见的分支。
    /// - Returns: 目录树节点或保留完整名称的扁平分支节点。
    private func treeNodes(from branches: [GitBranch]) -> [BranchTreeNode] {
        guard groupsBranchesByDirectory else {
            return branches
                .map(BranchTreeNode.branch)
                .sorted(by: branchTreeNodeComesFirst)
        }
        return branchTreeNodes(from: branches)
    }

    /// 按引用路径递归生成 IDEA 风格分支目录树。
    ///
    /// - Parameters:
    ///   - branches: 当前目录下仍待分组的分支。
    ///   - parentPath: 当前目录的完整引用路径。
    /// - Returns: 当前层按 IDEA 优先级和名称排序的节点。
    private func branchTreeNodes(
        from branches: [GitBranch],
        parentPath: String = ""
    ) -> [BranchTreeNode] {
        var directBranches: [GitBranch] = []
        var grouped: [String: [GitBranch]] = [:]
        for branch in branches {
            let prefix = parentPath.isEmpty ? "" : "\(parentPath)/"
            guard branch.name.hasPrefix(prefix) else {
                continue
            }
            let relativeName = String(branch.name.dropFirst(prefix.count))
            let components = relativeName.split(
                separator: "/",
                omittingEmptySubsequences: true
            )
            guard components.count > 1, let first = components.first else {
                directBranches.append(branch)
                continue
            }
            grouped[String(first), default: []].append(branch)
        }
        let branchNodes = directBranches.map(BranchTreeNode.branch)
        let folderNodes = grouped.keys.map { name in
            let path = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
            return BranchTreeNode.folder(
                id: path,
                name: name,
                children: branchTreeNodes(
                    from: grouped[name, default: []],
                    parentPath: path
                )
            )
        }
        return (branchNodes + folderNodes).sorted(by: branchTreeNodeComesFirst)
    }

    /// 判断两个分支树节点在 IDEA 风格列表中的先后顺序。
    ///
    /// - Parameters:
    ///   - lhs: 左侧待比较节点。
    ///   - rhs: 右侧待比较节点。
    /// - Returns: 左侧节点应排在右侧节点之前时返回 `true`。
    private func branchTreeNodeComesFirst(
        _ lhs: BranchTreeNode,
        _ rhs: BranchTreeNode
    ) -> Bool {
        let lhsPriority = branchTreePriority(lhs)
        let rhsPriority = branchTreePriority(rhs)
        if lhsPriority != rhsPriority {
            return lhsPriority < rhsPriority
        }
        return lhs.sortName.localizedCaseInsensitiveCompare(rhs.sortName) == .orderedAscending
    }

    /// 返回当前节点的 IDEA 排序优先级。
    ///
    /// - Parameter node: 需要排序的分支或目录节点。
    /// - Returns: 当前分支、收藏分支及普通节点对应的顺序值。
    private func branchTreePriority(_ node: BranchTreeNode) -> Int {
        if node.isCurrentBranch {
            return 0
        }
        if let branch = node.branch, model.isFavorite(branch) {
            return 1
        }
        return 2
    }

    /// 拉取当前工具栏选中的本地分支。
    ///
    /// - Returns: 无返回值。
    private func pullSelectedBranch() {
        guard let branch = model.selectedBranch, !branch.isRemote else {
            return
        }
        model.update(branch: branch)
    }

    /// 推送当前工具栏选中的本地分支。
    ///
    /// - Returns: 无返回值。
    private func pushSelectedBranch() {
        guard let branch = model.selectedBranch, !branch.isRemote else {
            return
        }
        model.push(branch: branch)
    }

    /// 将日志定位到当前工具栏选中的分支。
    ///
    /// - Returns: 无返回值。
    private func navigateToSelectedBranch() {
        guard let branch = model.selectedBranch else {
            return
        }
        model.navigateLogToBranchHead(branch)
    }

    /// 切换“仅显示我的分支”筛选，并保证所选分支仍然可见。
    ///
    /// - Returns: 无返回值。
    private func toggleMyBranchesFilter() {
        // 1. 切换分支归属筛选。
        showsOnlyMyBranches.toggle()

        // 2. 若原选择被筛掉，则优先选择当前分支，其次选择第一个可见分支。
        if showsOnlyMyBranches {
            let myBranchIDs = model.details?.myBranchIDs ?? []
            let selectedIsVisible = model.selectedBranch.map {
                myBranchIDs.contains($0.id)
            } ?? false
            if !selectedIsVisible {
                let fallbackBranch = model.details?.localBranches.first {
                    $0.isCurrent && myBranchIDs.contains($0.id)
                } ?? model.details?.localBranches.first {
                    myBranchIDs.contains($0.id)
                } ?? model.details?.remoteBranches.first {
                    myBranchIDs.contains($0.id)
                }
                if let fallbackBranch {
                    model.selectBranch(fallbackBranch)
                }
            }
        }

        // 3. 按新的可见分支集合重新展开目录。
        expandedFolders.removeAll()
        didInitializeFolderExpansion = false
        expandAllFoldersIfNeeded()
    }

    /// 展开或收起全部分支与目录分组。
    ///
    /// - Parameter expanded: `true` 表示全部展开，`false` 表示全部收起。
    /// - Returns: 无返回值。
    private func setAllSections(expanded: Bool) {
        showsLocalBranches = expanded
        showsRemoteBranches = expanded
        showsTags = expanded
        if expanded {
            let localIDs = folderIDs(in: localTreeNodes, prefix: "local:")
            let remoteIDs = folderIDs(in: remoteTreeNodes, prefix: "remote:")
            expandedFolders = Set(localIDs + remoteIDs)
        } else {
            expandedFolders.removeAll()
        }
    }

    /// 在仓库详情首次可用时展开全部本地与远程目录。
    ///
    /// - Returns: 无返回值。
    private func expandAllFoldersIfNeeded() {
        guard !didInitializeFolderExpansion,
              !model.isLoadingDetails,
              model.details != nil else {
            return
        }
        let localIDs = folderIDs(in: localTreeNodes, prefix: "local:")
        let remoteIDs = folderIDs(in: remoteTreeNodes, prefix: "remote:")
        expandedFolders = Set(localIDs + remoteIDs)
        didInitializeFolderExpansion = true
    }

    /// 递归收集分支树中的全部目录状态标识。
    ///
    /// - Parameters:
    ///   - nodes: 需要遍历的分支树节点。
    ///   - prefix: 本地或远程目录的状态前缀。
    /// - Returns: 包含当前层与所有子目录的展开状态标识。
    private func folderIDs(
        in nodes: [BranchTreeNode],
        prefix: String
    ) -> [String] {
        var identifiers: [String] = []
        for node in nodes {
            guard case .folder(let id, _, let children) = node else {
                continue
            }
            identifiers.append("\(prefix)\(id)")
            identifiers.append(contentsOf: folderIDs(in: children, prefix: prefix))
        }
        return identifiers
    }

    /// 在切换仓库后恢复一次性的默认全部展开状态。
    ///
    /// - Returns: 无返回值。
    private func resetDefaultExpansion() {
        showsLocalBranches = true
        showsRemoteBranches = true
        showsTags = true
        expandedFolders.removeAll()
        didInitializeFolderExpansion = false
    }

    /// 打开所选分支的删除确认。
    ///
    /// - Returns: 无返回值。
    private func prepareSelectedBranchDeletion() {
        guard let branch = model.selectedBranch, !branch.isCurrent else {
            return
        }
        if branch.isRemote {
            remoteBranchPendingDeletion = branch
        } else {
            branchPendingDeletion = branch
        }
    }

    /// 构建当前分支的右键操作。
    ///
    /// - Parameter branch: 当前本地分支。
    /// - Returns: 当前分支可执行的 Git 操作菜单。
    @ViewBuilder
    private func currentBranchMenu(_ branch: GitBranch) -> some View {
        Button("拉取（合并）") {
            model.pullSelectedRepository()
        }
        .disabled(model.synchronizationBlockReason != nil)
        Button("推送") {
            model.pushSelectedRepository()
        }
        .disabled(model.synchronizationBlockReason != nil)
        Button("获取") {
            model.fetchSelectedRepository()
        }
        Divider()
        Button("从此新建分支…") {
            prepareBranchCreation(from: branch)
        }
        Button(model.isFavorite(branch) ? "取消收藏" : "收藏") {
            model.toggleFavorite(branch)
        }
        Button("重命名…") {
            prepareBranchRename(branch)
        }
        Divider()
        Button("复制分支名") {
            copyText(branch.name)
        }
    }

    /// 构建其他本地分支的右键操作。
    ///
    /// - Parameter branch: 目标本地分支。
    /// - Returns: 本地分支可执行的 Git 操作菜单。
    @ViewBuilder
    private func localBranchMenu(_ branch: GitBranch) -> some View {
        Button("签出") {
            model.checkout(branch: branch)
        }
        Button("从 '\(branch.name)' 新建分支…") {
            prepareBranchCreation(from: branch)
        }
        Button("签出并变基到 '\(currentLocalBranch?.name ?? "HEAD")'") {
            model.checkoutAndRebase(branch: branch)
        }
        Button("签出并更新（合并）") {
            model.checkoutAndUpdate(branch: branch)
        }
        .disabled(model.synchronizationBlockReason != nil)
        Divider()
        Button("与 '\(currentLocalBranch?.name ?? "HEAD")' 比较") {
            model.compareWithCurrent(branch)
        }
        Button("显示与工作树的差异") {
            model.compareWithWorkingTree(branch)
        }
        Divider()
        Button("将 '\(currentLocalBranch?.name ?? "HEAD")' 变基到 '\(branch.name)'") {
            branchPendingRebase = branch
        }
        Button("将 '\(branch.name)' 合并到 '\(currentLocalBranch?.name ?? "HEAD")' 中") {
            model.merge(branch: branch)
        }
        Divider()
        Button("从 '\(branch.name)' 新建工作树…") {
            prepareWorktreeCreation(from: branch)
        }
        Divider()
        Button("更新") {
            model.update(branch: branch)
        }
        .disabled(model.synchronizationBlockReason != nil)
        Button("推送…") {
            model.push(branch: branch)
        }
        .disabled(model.synchronizationBlockReason != nil)
        if let upstream = branch.upstream {
            Menu("跟踪的分支 '\(upstream)'") {
                Button("在日志中显示") {
                    model.activeTab = .log
                    model.setLogReferenceFilter(upstream)
                }
                Button("与 '\(branch.name)' 比较") {
                    model.compareWithUpstream(branch)
                }
                Divider()
                Button("获取") {
                    model.fetchUpstream(for: branch)
                }
            }
        }
        Divider()
        Button("重命名…") {
            prepareBranchRename(branch)
        }
        Button("删除", role: .destructive) {
            branchPendingDeletion = branch
        }
    }

    /// 构建远程分支的右键操作。
    ///
    /// - Parameter branch: 目标远程分支。
    /// - Returns: 远程分支可执行的 Git 操作菜单。
    @ViewBuilder
    private func remoteBranchMenu(_ branch: GitBranch) -> some View {
        Button("检出为本地分支") {
            model.checkoutTracking(branch: branch)
        }
        Button("在日志中显示") {
            model.setLogReferenceFilter(branch.name)
        }
        Button("与当前分支进行比较") {
            model.compareWithCurrent(branch)
        }
        Divider()
        Button("合并到当前分支") {
            model.merge(branch: branch)
        }
        Button("当前分支变基到此…") {
            branchPendingRebase = branch
        }
        Button("获取此分支") {
            model.fetch(branch: branch)
        }
        Divider()
        Button(model.isFavorite(branch) ? "取消收藏" : "收藏") {
            model.toggleFavorite(branch)
        }
        Button("复制分支名") {
            copyText(branch.name)
        }
        Button("删除远程分支…", role: .destructive) {
            remoteBranchPendingDeletion = branch
        }
    }

    /// 打开基于指定分支的新建分支弹窗。
    ///
    /// - Parameter branch: 可选的新分支起点。
    /// - Returns: 无返回值。
    private func prepareBranchCreation(from branch: GitBranch?) {
        branchCreationBase = branch
        newBranchName = ""
        isCreatingBranch = true
    }

    /// 打开分支重命名弹窗。
    ///
    /// - Parameter branch: 需要重命名的本地分支。
    /// - Returns: 无返回值。
    private func prepareBranchRename(_ branch: GitBranch) {
        branchPendingRename = branch
        renamedBranchName = branch.name
    }

    /// 准备从指定分支创建新工作树的默认目录。
    ///
    /// - Parameter branch: 新工作树的起始分支。
    /// - Returns: 无返回值。
    private func prepareWorktreeCreation(from branch: GitBranch) {
        guard let repository = model.selectedRepository else {
            return
        }
        let safeBranchName = branch.name.replacingOccurrences(of: "/", with: "-")
        let targetName = "\(repository.name)-\(safeBranchName)"
        worktreePath = URL(fileURLWithPath: repository.path)
            .deletingLastPathComponent()
            .appendingPathComponent(targetName)
            .path
        worktreeNewBranchName = ""
        worktreeSourceBranch = branch
    }

    /// 使用系统目录选择器更新工作树目标目录。
    ///
    /// - Returns: 无返回值。
    private func chooseWorktreeDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择工作树目录"
        panel.prompt = "选择"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                return
            }
            Task { @MainActor in
                worktreePath = url.path
            }
        }
    }

    /// 将文本复制到系统剪贴板。
    ///
    /// - Parameter text: 需要复制的内容。
    /// - Returns: 无返回值。
    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// 快捷操作竖栏中的单个图标按钮。
private struct CompactSidebarRailButton: View {
    let icon: String
    let helpText: String
    let isEnabled: Bool
    let palette: ThemePalette
    var activeColor: Color?
    var isActive = false
    let action: () -> Void

    @ViewState private var isHovering = false

    var body: some View {
        Button {
            guard isEnabled else {
                return
            }
            isHovering = false
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(
                    isEnabled
                        ? (activeColor ?? palette.primaryText)
                        : palette.tertiaryText.opacity(0.42)
                )
                .frame(width: 27, height: 25)
                .background(
                    isActive && isEnabled
                        ? palette.selection
                        : isHovering && isEnabled
                            ? palette.selection.opacity(0.82)
                            : Color.clear
                )
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: updateHoverState)
        .background(
            NonBlockingTooltipAnchor(
                text: helpText,
                isPresented: isHovering
            )
        )
        .help(helpText)
        .accessibilityLabel(helpText)
        .accessibilityValue(isEnabled ? "可用" : "不可用")
    }

    /// 根据鼠标是否位于按钮上即时显示或隐藏说明。
    ///
    /// - Parameter hovering: 鼠标当前是否位于按钮区域。
    /// - Returns: 无返回值。
    private func updateHoverState(_ hovering: Bool) {
        isHovering = hovering
    }
}

/// 在独立且不接收鼠标事件的浮层中即时展示说明。
private struct NonBlockingTooltipAnchor: NSViewRepresentable {
    let text: String
    let isPresented: Bool

    /// 创建负责管理浮层窗口的协调器。
    ///
    /// - Returns: 当前说明锚点专用的协调器。
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// 创建跟随 SwiftUI 按钮尺寸的透明 AppKit 锚点。
    ///
    /// - Parameter context: 当前 representable 上下文。
    /// - Returns: 用于计算屏幕坐标的透明视图。
    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    /// 根据悬浮状态显示或隐藏非交互说明窗口。
    ///
    /// - Parameters:
    ///   - nsView: 当前透明锚点。
    ///   - context: 包含浮层协调器的上下文。
    /// - Returns: 无返回值。
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(
            text: text,
            isPresented: isPresented,
            anchorView: nsView
        )
    }

    /// 销毁锚点时同步关闭说明窗口。
    ///
    /// - Parameters:
    ///   - nsView: 即将销毁的透明锚点。
    ///   - coordinator: 当前浮层协调器。
    /// - Returns: 无返回值。
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.hide()
    }

    /// 管理单个说明窗口的创建、定位和销毁。
    final class Coordinator {
        private var panel: NSPanel?
        private var displayedText = ""

        /// 同步最新说明内容和显示状态。
        ///
        /// - Parameters:
        ///   - text: 需要展示的说明。
        ///   - isPresented: 当前是否处于悬浮状态。
        ///   - anchorView: 用于计算屏幕位置的按钮锚点。
        /// - Returns: 无返回值。
        func update(
            text: String,
            isPresented: Bool,
            anchorView: NSView
        ) {
            guard isPresented, !text.isEmpty else {
                hide()
                return
            }
            guard panel == nil || displayedText != text else {
                return
            }
            show(text: text, anchorView: anchorView)
        }

        /// 关闭并释放当前说明窗口。
        ///
        /// - Returns: 无返回值。
        func hide() {
            panel?.orderOut(nil)
            panel = nil
            displayedText = ""
        }

        /// 创建不会获取焦点或拦截点击的说明窗口。
        ///
        /// - Parameters:
        ///   - text: 需要展示的说明。
        ///   - anchorView: 用于计算屏幕位置的按钮锚点。
        /// - Returns: 无返回值。
        private func show(text: String, anchorView: NSView) {
            guard let parentWindow = anchorView.window else {
                return
            }
            hide()

            // 1. 使用系统外观创建自适应明暗主题的说明内容。
            let hostingView = NSHostingView(
                rootView: NonBlockingTooltipBubble(text: text)
            )
            hostingView.appearance = parentWindow.effectiveAppearance
            hostingView.layoutSubtreeIfNeeded()
            let fittingSize = hostingView.fittingSize

            // 2. 创建不激活应用且完全忽略鼠标事件的浮层窗口。
            let tooltipPanel = NSPanel(
                contentRect: NSRect(origin: .zero, size: fittingSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            tooltipPanel.contentView = hostingView
            tooltipPanel.appearance = parentWindow.effectiveAppearance
            tooltipPanel.isOpaque = false
            tooltipPanel.backgroundColor = .clear
            tooltipPanel.hasShadow = true
            tooltipPanel.ignoresMouseEvents = true
            tooltipPanel.hidesOnDeactivate = false
            tooltipPanel.level = .popUpMenu
            tooltipPanel.collectionBehavior = [.transient, .ignoresCycle]

            // 3. 优先放在按钮右侧，超出屏幕时自动切换到左侧并限制纵向范围。
            let localRect = anchorView.convert(anchorView.bounds, to: nil)
            let screenRect = parentWindow.convertToScreen(localRect)
            var origin = NSPoint(
                x: screenRect.maxX + 8,
                y: screenRect.midY - fittingSize.height / 2
            )
            if let visibleFrame = parentWindow.screen?.visibleFrame {
                if origin.x + fittingSize.width > visibleFrame.maxX - 8 {
                    origin.x = screenRect.minX - fittingSize.width - 8
                }
                origin.y = min(
                    max(origin.y, visibleFrame.minY + 8),
                    visibleFrame.maxY - fittingSize.height - 8
                )
            }

            // 4. 显示窗口但不改变当前按键窗口和点击目标。
            tooltipPanel.setFrameOrigin(origin)
            tooltipPanel.orderFront(nil)
            panel = tooltipPanel
            displayedText = text
        }
    }
}

/// 即时悬浮说明的主题化内容。
private struct NonBlockingTooltipBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .fixedSize()
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }
}

/// 可选择但不会在单击时签出的紧凑分支条目。
private struct CompactBranchRow: View {
    let branch: GitBranch
    let displayName: String
    let isSelected: Bool
    let isFavorite: Bool
    let leadingIndent: Int
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        Button(action: onSelect) {
            HStack(spacing: 6) {
                Image(systemName: leadingIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(
                        branch.isCurrent || isFavorite
                            ? palette.warning
                            : palette.secondaryText
                    )
                    .frame(width: 16)
                Text(displayName.isEmpty ? branch.name : displayName)
                    .font(.system(size: 13, weight: branch.isCurrent ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !branch.isRemote {
                    if branch.ahead == nil || branch.behind == nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.danger)
                            .help(branch.statusText)
                            .accessibilityLabel(branch.statusText)
                    }
                    if let behind = branch.behind, behind > 0 {
                        branchTrackingStatus(
                            kind: .incoming,
                            count: behind,
                            color: palette.accent,
                            helpText: "Pull · 落后 \(behind) 个提交"
                        )
                    }
                    if let ahead = branch.ahead, ahead > 0 {
                        branchTrackingStatus(
                            kind: .outgoing,
                            count: ahead,
                            color: palette.success,
                            helpText: "Push · 领先 \(ahead) 个提交"
                        )
                    }
                    if branch.behind == 0,
                       branch.ahead == 0,
                       branch.upstream == nil {
                        Image(systemName: "link.badge.plus")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.tertiaryText)
                            .help("未设置上游")
                            .accessibilityLabel("未设置上游")
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.leading, CGFloat(8 + leadingIndent * 14))
            .padding(.trailing, 8)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isSelected ? palette.selection : Color.clear)
        .help(branch.isCurrent ? "HEAD · 当前分支 \(branch.name)" : "单击选择，右键查看 Git 操作")
        .accessibilityLabel(
            branch.isCurrent
                ? "HEAD，当前分支 \(branch.name)"
                : "\(branch.name)，单击选择，右键查看 Git 操作"
        )
    }

    /// 返回分支行最左侧使用的 IDEA 风格图标。
    ///
    /// - Returns: 收藏分支、远程分支或普通本地分支对应的图标名称。
    private var leadingIcon: String {
        if branch.isCurrent {
            return "tag.fill"
        }
        if isFavorite {
            return "star.fill"
        }
        return branch.isRemote
            ? "point.3.connected.trianglepath.dotted"
            : "arrow.triangle.branch"
    }

    /// 构建紧跟分支名的 Pull 或 Push 数量状态。
    ///
    /// - Parameters:
    ///   - kind: Pull 或 Push 对应的 IDEA 箭头类型。
    ///   - count: 领先或落后的提交数量。
    ///   - color: 数量文本的语义颜色。
    ///   - helpText: 鼠标悬浮与无障碍说明。
    /// - Returns: 箭头与数量组成的紧凑状态视图。
    private func branchTrackingStatus(
        kind: IdeaStatusIconKind,
        count: Int,
        color: Color,
        helpText: String
    ) -> some View {
        HStack(spacing: 0) {
            IdeaStatusIcon(
                kind: kind,
                helpText: helpText,
                size: 12
            )
            Text("\(count)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(color)
        }
        .fixedSize()
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(helpText)
    }

}

/// IDEA 风格的分支与工作树 Diff 弹窗。
private struct CompactBranchComparisonSheet: View {
    let comparison: GitBranchComparison
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right")
                    .foregroundStyle(palette.accent)
                Text(comparison.title)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Button("关闭", action: onClose)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            ThemeDivider()

            if comparison.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    Text(comparison.content)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(14)
                }
                .background(palette.background)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .background(palette.panelStrong)
    }
}

/// 从指定分支创建 Git 工作树的设置弹窗。
private struct CompactCreateWorktreeSheet: View {
    let sourceBranchName: String
    @Binding var worktreePath: String
    @Binding var newBranchName: String
    let onBrowse: () -> Void
    let onCancel: () -> Void
    let onCreate: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var canCreate: Bool {
        !worktreePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            Text("从 '\(sourceBranchName)' 新建工作树")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(palette.primaryText)

            VStack(alignment: .leading, spacing: 6) {
                Text("目录")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                HStack(spacing: 8) {
                    TextField("工作树绝对路径", text: $worktreePath)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, design: .monospaced))
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(palette.background)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(palette.border, lineWidth: 1)
                        )
                    Button("选择…", action: onBrowse)
                        .buttonStyle(.bordered)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("新分支（可选）")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                TextField("留空则直接使用 \(sourceBranchName)", text: $newBranchName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(palette.background)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(palette.border, lineWidth: 1)
                    )
                    .onSubmit(onCreate)
            }

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(QuietButtonStyle())
                Button("创建", action: onCreate)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!canCreate)
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(palette.panelStrong)
    }
}

/// 精简版新建分支弹窗。
private struct CompactCreateBranchSheet: View {
    @Binding var branchName: String
    let onCancel: () -> Void
    let onCreate: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            Text("新建分支")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)
            TextField("例如 feature/git-dashboard", text: $branchName)
                .textFieldStyle(.plain)
                .font(.system(size: 14, design: .monospaced))
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(palette.background)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(palette.border, lineWidth: 1)
                )
                .onSubmit(onCreate)
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(QuietButtonStyle())
                Button("创建", action: onCreate)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(branchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(palette.panelStrong)
    }
}

/// 精简版分支重命名弹窗。
private struct CompactRenameBranchSheet: View {
    let branchName: String
    @Binding var renamedBranchName: String
    let onCancel: () -> Void
    let onRename: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名 \(branchName)")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)
            TextField("分支名称", text: $renamedBranchName)
                .textFieldStyle(.plain)
                .font(.system(size: 14, design: .monospaced))
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(palette.background)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(palette.border, lineWidth: 1)
                )
                .onSubmit(onRename)
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(QuietButtonStyle())
                Button("重命名", action: onRename)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(
                        renamedBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || renamedBranchName == branchName
                    )
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(palette.panelStrong)
    }
}

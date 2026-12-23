import AppKit
import SwiftUI

/// 位于分支侧栏外侧的真实仓库列表。
struct RepositoryListSidebarView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isCollapsed: Bool
    @ViewState private var showsUnfavoriteRepositories = false
    @ViewState private var keywordEditorRepository: RepositorySummary?
    @ViewState private var keywordDraft = ""

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        Group {
            if isCollapsed {
                collapsedContent(palette: palette)
            } else {
                expandedContent(palette: palette)
            }
        }
        .background(
            model.hasCustomBackground ? Color.clear : palette.panelStrong
        )
        .alert(
            "自定义关键字",
            isPresented: keywordEditorIsPresented
        ) {
            TextField("最多 4 个字符", text: $keywordDraft)
                .onChange(of: keywordDraft) { _, newValue in
                    keywordDraft = String(newValue.prefix(4))
                }
            Button("取消", role: .cancel) {
                closeKeywordEditor()
            }
            Button("恢复自动") {
                restoreAutomaticKeyword()
            }
            Button("保存") {
                saveCustomKeyword()
            }
        } message: {
            Text("留空保存会恢复自动关键字")
        }
    }

    /// 构建展开状态下的仓库列表。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 包含图标栏头、搜索、仓库条目和刷新入口的侧栏视图。
    private func expandedContent(palette: ThemePalette) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Spacer()
                favoriteReportButton()
                Button {
                    model.refreshWorkspace()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(IconButtonStyle())
                .help("刷新")
                .disabled(model.isScanning)
                Button {
                    isCollapsed = true
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(IconButtonStyle())
                .help("收起仓库列表")
            }
            .padding(.horizontal, 12)
            .frame(height: 44)

            SearchField(
                placeholder: "搜索仓库",
                text: $model.repositorySearch,
                showsPlaceholder: false
            )
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
                .help("搜索仓库")

            if model.isScanning {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        repositorySectionIcon(
                            systemName: "star.fill",
                            helpText: "收藏项目 · \(model.filteredFavoriteRepositories.count)",
                            palette: palette
                        )

                        ForEach(model.filteredFavoriteRepositories) { repository in
                            RepositoryListRow(repository: repository) {
                                model.selectRepository(repository)
                            }
                        }

                        unfavoriteRepositoryDisclosure(palette: palette)

                        if unfavoriteRepositoriesAreVisible {
                            ForEach(model.filteredUnfavoriteRepositories) { repository in
                                RepositoryListRow(repository: repository) {
                                    model.selectRepository(repository)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .overlay {
                    if model.filteredRepositories.isEmpty {
                        ContentUnavailableView(
                            "没有匹配仓库",
                            systemImage: "folder.badge.questionmark"
                        )
                    }
                }
            }
        }
    }

    /// 构建收起状态下的仓库快捷栏。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 可展开并可直接切换仓库的窄栏视图。
    private func collapsedContent(palette: ThemePalette) -> some View {
        VStack(spacing: 0) {
            Button {
                isCollapsed = false
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(IconButtonStyle())
            .help("展开仓库列表")
            .frame(height: 44)

            favoriteReportButton()
                .frame(height: 44)

            ThemeDivider()

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.filteredFavoriteRepositories) { repository in
                        let keyword = repositoryKeyword(
                            for: repository
                        )
                        Button {
                            model.selectRepository(repository)
                        } label: {
                            Text(keyword)
                            .font(
                                .system(
                                    size: keyword.count >= 4 ? 9 : 10,
                                    weight: .bold,
                                    design: .rounded
                                )
                            )
                            .foregroundStyle(
                                repository.id == model.selectedRepositoryID
                                    ? palette.accent
                                    : palette.secondaryText
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(width: 34, height: 34)
                            .background(
                                repository.id == model.selectedRepositoryID
                                    ? palette.selection
                                    : Color.clear
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .help(repository.name)
                        .accessibilityLabel(
                            "\(repository.name)，\(repository.currentBranch)"
                        )
                        .contextMenu {
                            Button("自定义关键字…") {
                                openKeywordEditor(for: repository)
                            }
                            if model.customKeyword(for: repository) != nil {
                                Button("恢复自动关键字") {
                                    model.setCustomKeyword("", for: repository)
                                }
                            }
                            Divider()
                            Button("选择 \(repository.name)") {
                                model.selectRepository(repository)
                            }
                        }
                    }
                }
                .padding(.vertical, 10)
            }

        }
    }

    /// 构建收藏项目报表入口，并用高亮状态表达当前所在页面。
    ///
    /// - Returns: 仅使用折线图图标的收藏项目级报表按钮。
    @ViewBuilder
    private func favoriteReportButton() -> some View {
        if model.isFavoriteReportPresented {
            Button {
                model.toggleFavoriteReport()
            } label: {
                Image(systemName: "chart.xyaxis.line")
            }
            .buttonStyle(PrimaryIconButtonStyle())
            .help("返回仓库视图")
            .accessibilityLabel("返回仓库视图")
        } else {
            Button {
                model.toggleFavoriteReport()
            } label: {
                Image(systemName: "chart.xyaxis.line")
            }
            .buttonStyle(IconButtonStyle())
            .help("收藏项目统计")
            .accessibilityLabel("收藏项目统计")
        }
    }

    /// 控制关键字编辑弹窗是否显示。
    private var keywordEditorIsPresented: Binding<Bool> {
        Binding(
            get: { keywordEditorRepository != nil },
            set: { isPresented in
                if !isPresented {
                    closeKeywordEditor()
                }
            }
        )
    }

    /// 打开指定仓库的关键字编辑弹窗。
    ///
    /// - Parameter repository: 需要自定义窄栏关键字的仓库。
    /// - Returns: 无返回值。
    private func openKeywordEditor(for repository: RepositorySummary) {
        keywordEditorRepository = repository
        keywordDraft = model.customKeyword(for: repository)
            ?? repositoryKeyword(for: repository)
    }

    /// 保存当前编辑中的仓库关键字。
    ///
    /// - Returns: 无返回值。
    private func saveCustomKeyword() {
        guard let repository = keywordEditorRepository else {
            return
        }
        model.setCustomKeyword(keywordDraft, for: repository)
        closeKeywordEditor()
    }

    /// 清除当前仓库的自定义关键字并恢复自动值。
    ///
    /// - Returns: 无返回值。
    private func restoreAutomaticKeyword() {
        guard let repository = keywordEditorRepository else {
            return
        }
        model.setCustomKeyword("", for: repository)
        closeKeywordEditor()
    }

    /// 关闭关键字编辑弹窗并清理草稿。
    ///
    /// - Returns: 无返回值。
    private func closeKeywordEditor() {
        keywordEditorRepository = nil
        keywordDraft = ""
    }

    /// 根据仓库名提取适合窄栏展示的可识别关键字。
    ///
    /// - Parameter repository: 需要显示关键字的真实仓库。
    /// - Returns: 最多四个字符的项目关键字。
    private func repositoryKeyword(
        for repository: RepositorySummary
    ) -> String {
        if let customKeyword = model.customKeyword(for: repository) {
            return customKeyword
        }
        let components = repository.name.split { character in
            "-_ .".contains(character)
        }
        guard !components.isEmpty else {
            return "?"
        }
        let normalizedComponents = components.map {
            String($0).lowercased()
        }
        let genericComponents = Set([
            "api",
            "agent",
            "front",
            "mini",
            "dev"
        ])
        let keywordComponent = normalizedComponents
            .reversed()
            .first { !genericComponents.contains($0) }
            ?? normalizedComponents[0]
        return String(keywordComponent.prefix(4)).uppercased()
    }

    /// 构建只使用图标的仓库分组标识。
    ///
    /// - Parameters:
    ///   - systemName: SF Symbols 图标名称。
    ///   - helpText: 悬浮说明与无障碍名称。
    ///   - palette: 当前主题颜色。
    /// - Returns: 紧凑的仓库分组图标。
    private func repositorySectionIcon(
        systemName: String,
        helpText: String,
        palette: ThemePalette
    ) -> some View {
        HStack {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
                .help(helpText)
                .accessibilityLabel(helpText)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
    }

    /// 构建默认收起的未收藏仓库入口。
    ///
    /// - Parameter palette: 当前主题颜色。
    /// - Returns: 可展开或收起未收藏仓库的图标按钮。
    private func unfavoriteRepositoryDisclosure(palette: ThemePalette) -> some View {
        Button {
            showsUnfavoriteRepositories.toggle()
        } label: {
            HStack {
                Image(systemName: "star.slash")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Image(
                    systemName: unfavoriteRepositoriesAreVisible
                        ? "chevron.down"
                        : "chevron.right"
                )
                .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("未收藏项目 · \(model.filteredUnfavoriteRepositories.count)")
        .accessibilityLabel(
            "未收藏项目 · \(model.filteredUnfavoriteRepositories.count)"
        )
    }

    /// 判断未收藏仓库是否需要显示。
    ///
    /// - Returns: 用户已展开或正在搜索时返回 `true`。
    private var unfavoriteRepositoriesAreVisible: Bool {
        showsUnfavoriteRepositories || !model.repositorySearch.isEmpty
    }
}

/// 仓库列表中的单个真实仓库条目。
private struct RepositoryListRow: View {
    let repository: RepositorySummary
    let action: () -> Void

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        let isSelected = repository.id == model.selectedRepositoryID
        HStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(repository.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 11, weight: .semibold))
                        Text(repository.currentBranch)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.tertiaryText)
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    if let operationState = repository.operationState {
                        StatusIcon(
                            systemName: "exclamationmark.triangle.fill",
                            color: palette.warning,
                            helpText: operationHelpText(operationState)
                        )
                    }
                    if repository.changedFiles > 0 {
                        IdeaStatusIcon(
                            kind: .modified,
                            helpText: "\(repository.changedFiles) 项未提交变更"
                        )
                    }
                    if let failure = repository.syncError {
                        StatusIcon(systemName: "exclamationmark.triangle.fill", color: palette.danger, helpText: failure)
                    } else if let ahead = repository.ahead, let behind = repository.behind {
                        if behind > 0 {
                            IdeaStatusIcon(kind: .incoming, helpText: "Pull · 落后 \(behind) 个提交")
                        }
                        if ahead > 0 {
                            IdeaStatusIcon(kind: .outgoing, helpText: "Push · 领先 \(ahead) 个提交")
                        }
                        if behind == 0, ahead == 0 {
                            StatusIcon(
                                systemName: repository.upstream == nil ? "link.badge.plus" : "checkmark.circle.fill",
                                color: repository.upstream == nil ? palette.tertiaryText : palette.success,
                                helpText: repository.syncLabel
                            )
                        }
                    }
                }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                model.toggleFavorite(repository)
            } label: {
                Image(systemName: model.isFavorite(repository) ? "star.fill" : "star")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(
                        model.isFavorite(repository)
                            ? palette.warning
                            : palette.tertiaryText
                    )
                    .frame(width: 24, height: 30)
            }
            .buttonStyle(.plain)
            .help(model.isFavorite(repository) ? "取消收藏" : "收藏项目")
            .accessibilityLabel(model.isFavorite(repository) ? "取消收藏" : "收藏项目")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 54)
        .background(isSelected ? palette.selection : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .leading) {
            if isSelected {
                palette.accent
                    .frame(width: 3, height: 34)
                    .clipShape(Capsule())
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("选择 \(repository.name)", action: action)
            Button(model.isFavorite(repository) ? "取消收藏" : "收藏项目") {
                model.toggleFavorite(repository)
            }
            Divider()
            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([
                    URL(fileURLWithPath: repository.path)
                ])
            }
        }
    }

    /// 生成仓库列表中未完成 Git 操作的悬浮说明。
    ///
    /// - Parameter operationState: 仓库当前未结束的 Git 操作。
    /// - Returns: 包含当前分支和可选冲突数量的状态说明。
    private func operationHelpText(
        _ operationState: RepositoryOperationState
    ) -> String {
        let status = operationState.statusText(currentBranch: repository.currentBranch)
        guard repository.conflictedFiles > 0 else {
            return status
        }
        return "\(status) · \(repository.conflictedFiles) 个冲突"
    }
}

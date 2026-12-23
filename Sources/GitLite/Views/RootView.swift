import AppKit
import SwiftUI

/// GitLite 的简洁双区主界面。
struct RootView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var isRepositoryListCollapsed = false
    @AppStorage("repositoryPaneWidth") private var storedRepositoryPaneWidth = 220.0
    @AppStorage("branchPaneWidth") private var storedBranchPaneWidth = 280.0
    @AppStorage("branchPaneCollapsed") private var isBranchPaneCollapsed = false
    /// 拖动期间实时更新的仓库面板宽度，仅在拖动结束时写回持久化存储。
    @ViewState private var repositoryPaneWidth = UserDefaults.standard
        .object(forKey: "repositoryPaneWidth") as? Double ?? 220.0
    /// 拖动期间实时更新的分支面板宽度，仅在拖动结束时写回持久化存储。
    @ViewState private var branchPaneWidth = UserDefaults.standard
        .object(forKey: "branchPaneWidth") as? Double ?? 280.0

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        ZStack {
            palette.background
                .ignoresSafeArea()
            customBackground
            palette.background
                .opacity(
                    !model.hasCustomBackground
                        ? 0
                        : (colorScheme == .dark ? 0.68 : 0.72)
                )
                .ignoresSafeArea()

            VStack(spacing: 0) {
                TopBarView()
                    .frame(height: 52)
                ThemeDivider()
                GeometryReader { geometry in
                    if model.isFavoriteReportPresented || model.selectedRepository != nil {
                        // 收起时仓库侧只有 1 点静态分割线，展开时是 9 点可拖动分割条。
                        let dividerWidth: CGFloat = (isRepositoryListCollapsed ? 1 : 9) + 9
                        let contentMinimumWidth: CGFloat = 320
                        let branchRailWidth: CGFloat = 36
                        let storedRepositoryWidth = CGFloat(repositoryPaneWidth)
                        let repositoryWidth = isRepositoryListCollapsed
                            ? 44.0
                            : storedRepositoryWidth < 96
                                ? 0
                                : min(
                                    480,
                                    max(
                                        0,
                                        min(
                                            storedRepositoryWidth,
                                            geometry.size.width
                                                - contentMinimumWidth
                                                - dividerWidth
                                        )
                                    )
                                )
                        let branchMaximumWidth = max(
                            branchRailWidth,
                            min(
                                520.0,
                                geometry.size.width
                                    - repositoryWidth
                                    - contentMinimumWidth
                                    - dividerWidth
                            )
                        )
                        let storedBranchWidth = CGFloat(branchPaneWidth)
                        let expandedBranchWidth = min(
                            branchMaximumWidth,
                            max(
                                branchRailWidth,
                                storedBranchWidth < 96
                                    ? 280
                                    : storedBranchWidth
                            )
                        )
                        let branchWidth = isBranchPaneCollapsed
                            ? min(branchRailWidth, branchMaximumWidth)
                            : expandedBranchWidth
                        let contextWidth = model.isFavoriteReportPresented
                            ? 0
                            : branchWidth

                        HStack(spacing: 0) {
                            RepositoryListSidebarView(
                                isCollapsed: $isRepositoryListCollapsed
                            )
                            .frame(width: repositoryWidth)
                            .clipped()
                            .animation(
                                .easeInOut(duration: 0.18),
                                value: isRepositoryListCollapsed
                            )

                            if isRepositoryListCollapsed {
                                palette.divider
                                    .frame(width: 1)
                            } else {
                                ResizableVerticalDivider(
                                    leadingWidth: Binding(
                                        get: { repositoryWidth },
                                        set: { repositoryPaneWidth = Double($0) }
                                    ),
                                    minimumLeadingWidth: 0,
                                    maximumLeadingWidth: max(
                                        0,
                                        min(
                                            480,
                                            geometry.size.width
                                                - contextWidth
                                                - contentMinimumWidth
                                                - dividerWidth
                                        )
                                    ),
                                    defaultLeadingWidth: 220,
                                    collapseThreshold: 96,
                                    onDragEnded: {
                                        storedRepositoryPaneWidth = repositoryPaneWidth
                                    }
                                )
                            }

                            if model.isFavoriteReportPresented {
                                FavoriteRepositoriesReportView()
                                    .frame(
                                        minWidth: contentMinimumWidth,
                                        maxWidth: .infinity
                                    )
                                    .clipped()
                            } else {
                                CompactContextSidebarView(
                                    isCollapsed: isBranchPaneCollapsed,
                                    onToggleCollapse: {
                                        isBranchPaneCollapsed.toggle()
                                    }
                                )
                                    .frame(width: branchWidth)
                                    .clipped()
                                    .animation(
                                        .easeInOut(duration: 0.16),
                                        value: isBranchPaneCollapsed
                                    )

                                ResizableVerticalDivider(
                                    leadingWidth: Binding(
                                        get: { branchWidth },
                                        set: { proposedWidth in
                                            if proposedWidth < 96 {
                                                if !isBranchPaneCollapsed {
                                                    isBranchPaneCollapsed = true
                                                }
                                            } else {
                                                if isBranchPaneCollapsed {
                                                    isBranchPaneCollapsed = false
                                                }
                                                branchPaneWidth = Double(proposedWidth)
                                            }
                                        }
                                    ),
                                    minimumLeadingWidth: branchRailWidth,
                                    maximumLeadingWidth: branchMaximumWidth,
                                    defaultLeadingWidth: 280,
                                    collapseThreshold: 96,
                                    onDragEnded: {
                                        storedBranchPaneWidth = branchPaneWidth
                                    }
                                )

                                RepositoryContentView()
                                    .frame(
                                        minWidth: contentMinimumWidth,
                                        maxWidth: .infinity
                                    )
                                    .clipped()
                            }
                        }
                    } else {
                        EmptyWorkspaceView()
                    }
                }
            }
            .background(Color.clear)

            NoticeOverlay()
        }
        .onAppear {
            model.restoreWorkspaceIfAvailable()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            model.refreshAfterApplicationActivation()
        }
    }

    @ViewBuilder
    private var customBackground: some View {
        if let image = model.backgroundImage {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .blur(radius: model.backgroundBlur)
                .opacity(model.backgroundOpacity)
                .allowsHitTesting(false)
                .ignoresSafeArea()
                .clipped()
        }
    }
}

/// 顶部工作区、仓库与外观工具栏。
private struct TopBarView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var isAppearanceOpen = false

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(palette.accent)
                        .frame(width: 30, height: 30)
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.white)
                }
                Text("GitLite")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(palette.primaryText)
            }
            .frame(width: 142, alignment: .leading)

            Button {
                model.chooseWorkspace()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                    Text(model.workspacePath.isEmpty ? "选择工作区" : model.workspacePath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 10)
                .frame(width: 260, height: 34)
                .background(palette.elevatedBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(palette.border, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            if let repository = model.selectedRepository,
               let operationState = repository.operationState {
                repositoryOperationStatus(
                    repository: repository,
                    operationState: operationState,
                    palette: palette
                )
            }

            Spacer()

            Button {
                model.themeMode = model.themeMode == .dark ? .light : .dark
            } label: {
                Image(systemName: model.themeMode == .dark ? "moon.fill" : "sun.max.fill")
            }
            .buttonStyle(IconButtonStyle())
            .help(model.themeMode == .dark ? "切换浅色主题" : "切换深色主题")

            Button {
                isAppearanceOpen.toggle()
            } label: {
                Image(systemName: "photo")
            }
            .buttonStyle(IconButtonStyle())
            .popover(isPresented: $isAppearanceOpen, arrowEdge: .bottom) {
                AppearanceSettingsView()
                    .environmentObject(model)
            }
        }
        .padding(.horizontal, 12)
        .background(
            model.hasCustomBackground ? Color.clear : palette.panelStrong
        )
    }

    /// 构建选中仓库未完成 Git 操作的醒目状态条。
    ///
    /// - Parameters:
    ///   - repository: 当前选中的仓库概要。
    ///   - operationState: Git 真实操作状态。
    ///   - palette: 当前主题颜色。
    /// - Returns: 包含操作名称和可选冲突数量的顶部状态视图。
    private func repositoryOperationStatus(
        repository: RepositorySummary,
        operationState: RepositoryOperationState,
        palette: ThemePalette
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .bold))
            Text(operationState.statusText(currentBranch: repository.currentBranch))
                .lineLimit(1)
            if repository.conflictedFiles > 0 {
                Text("· \(repository.conflictedFiles) 个冲突")
                    .lineLimit(1)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(palette.warning)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(palette.warning.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(palette.warning.opacity(0.38), lineWidth: 1)
        )
        .help(
            repository.conflictedFiles > 0
                ? "当前操作尚未结束，并有 \(repository.conflictedFiles) 个文件冲突"
                : "当前操作尚未结束，完成提交或退出操作后状态才会消失"
        )
        .accessibilityLabel(
            repository.conflictedFiles > 0
                ? "\(operationState.statusText(currentBranch: repository.currentBranch))，\(repository.conflictedFiles) 个冲突"
                : operationState.statusText(currentBranch: repository.currentBranch)
        )
    }
}

/// 未选择仓库时的真实空状态。
private struct EmptyWorkspaceView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(spacing: 14) {
            Image(systemName: model.workspacePath.isEmpty ? "folder.badge.plus" : "externaldrive.badge.questionmark")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(palette.tertiaryText)
            Text(model.workspacePath.isEmpty ? "选择一个工作区" : "该目录内没有发现 Git 仓库")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            Button {
                model.chooseWorkspace()
            } label: {
                Label("选择文件夹", systemImage: "folder")
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 黑白主题与自定义背景设置。
private struct AppearanceSettingsView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            Text("外观")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)

            VStack(alignment: .leading, spacing: 10) {
                Text("黑白主题")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                HStack(spacing: 10) {
                    ForEach(ThemeMode.allCases) { theme in
                        Button {
                            model.themeMode = theme
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: theme.icon)
                                Text(theme.title)
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(
                                model.themeMode == theme ? Color.white : palette.primaryText
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(
                                model.themeMode == theme ? palette.accent : palette.elevatedBackground
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(palette.border, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ThemeDivider()

            VStack(alignment: .leading, spacing: 10) {
                Text("自定义背景")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                HStack(spacing: 10) {
                    Button {
                        model.chooseBackground()
                    } label: {
                        Label(
                            model.backgroundPath.isEmpty ? "选择图片" : "更换图片",
                            systemImage: "photo"
                        )
                    }
                    .buttonStyle(QuietButtonStyle())
                    if !model.backgroundPath.isEmpty {
                        Button {
                            model.clearBackground()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(IconButtonStyle())
                    }
                }

                if !model.backgroundPath.isEmpty {
                    Text(URL(fileURLWithPath: model.backgroundPath).lastPathComponent)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }

                Text("背景可见度 \(Int(model.backgroundOpacity * 100))%")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Slider(value: $model.backgroundOpacity, in: 0.20...1)
                    .tint(palette.accent)

                Text("背景模糊 \(Int(model.backgroundBlur))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Slider(value: $model.backgroundBlur, in: 0...16)
                    .tint(palette.accent)
            }
        }
        .padding(16)
        .frame(width: 320)
        .background(palette.panelStrong)
    }
}

/// 顶部右侧的错误与成功提示。
private struct NoticeOverlay: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var isErrorExpanded = false

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack {
            HStack {
                Spacer()
                if let error = model.errorMessage {
                    let content = GitErrorNoticeFormatter.content(for: error)
                    notice(
                        title: content.title,
                        text: content.summary,
                        details: content.details,
                        icon: "exclamationmark.triangle.fill",
                        color: palette.danger,
                        allowsDetails: true
                    )
                } else if let success = model.successMessage {
                    notice(
                        title: "操作成功",
                        text: success,
                        details: nil,
                        icon: "checkmark.circle.fill",
                        color: palette.success,
                        allowsDetails: false
                    )
                }
            }
            Spacer()
        }
        .padding(.top, 54)
        .padding(.trailing, 12)
        .animation(.easeInOut(duration: 0.18), value: model.errorMessage)
        .animation(.easeInOut(duration: 0.18), value: model.successMessage)
        .onChange(of: model.errorMessage) { _, _ in
            // 新错误到来时收起详情并恢复自动隐藏计时。
            isErrorExpanded = false
            model.setErrorNoticeInspection(false)
        }
    }

    /// 构建可自动隐藏并支持完整错误详情的通知。
    ///
    /// - Parameters:
    ///   - title: 通知的简短状态标题。
    ///   - text: 默认展示的友好摘要。
    ///   - details: 展开后展示并可复制的原始详情。
    ///   - icon: SF Symbols 图标名。
    ///   - color: 语义状态色。
    ///   - allowsDetails: 是否允许展开和复制完整内容。
    /// - Returns: 可关闭的通知视图。
    private func notice(
        title: String,
        text: String,
        details: String?,
        icon: String,
        color: Color,
        allowsDetails: Bool
    ) -> some View {
        let palette = ThemePalette(scheme: colorScheme)
        let hasLongDetails = allowsDetails && details != nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 28, height: 28)
                    .background(color)
                    .clipShape(RoundedRectangle(cornerRadius: 7))

                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                Spacer()

                if hasLongDetails {
                    Button(action: toggleErrorDetails) {
                        Label(
                            isErrorExpanded ? "收起" : "完整错误",
                            systemImage: isErrorExpanded
                                ? "chevron.up"
                                : "chevron.down"
                        )
                        .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(color)
                }

                Button {
                    model.dismissNotices()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.secondaryText)
                .help("关闭提示")
            }

            if isErrorExpanded && hasLongDetails {
                ScrollView {
                    Text(details ?? text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 190)
                .padding(9)
                .background(palette.background)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(palette.border.opacity(0.75), lineWidth: 1)
                )
            } else {
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if hasLongDetails {
                HStack {
                    Text(
                        isErrorExpanded
                            ? "展开期间不会自动关闭"
                            : "错误提示将在 6 秒后自动关闭"
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(palette.tertiaryText)
                    Spacer()
                    Button(action: { copyNoticeText(details ?? text) }) {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(
            minWidth: 440,
            maxWidth: isErrorExpanded ? 720 : 580,
            alignment: .leading
        )
        .background(palette.panelStrong)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(color.opacity(0.52), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.20), radius: 18, y: 7)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// 展开或收起完整错误，并同步暂停或恢复自动隐藏计时。
    ///
    /// - Returns: 无返回值。
    private func toggleErrorDetails() {
        isErrorExpanded.toggle()
        model.setErrorNoticeInspection(isErrorExpanded)
    }

    /// 将完整通知内容复制到系统剪贴板。
    ///
    /// - Parameter text: 需要复制的通知文本。
    /// - Returns: 无返回值。
    private func copyNoticeText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

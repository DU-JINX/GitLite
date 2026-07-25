import AppKit
import SwiftUI

/// GitLite 的简洁双区主界面。
struct RootView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var isRepositoryListCollapsed = false
    @AppStorage("repositoryPaneWidth") private var repositoryPaneWidth = 220.0
    @AppStorage("branchPaneWidth") private var branchPaneWidth = 280.0
    @AppStorage("branchPaneCollapsed") private var isBranchPaneCollapsed = false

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
                    if model.selectedRepository != nil {
                        let dividerCount: CGFloat = isRepositoryListCollapsed ? 1 : 2
                        let dividerWidth = dividerCount * 9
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
                                                - branchWidth
                                                - contentMinimumWidth
                                                - dividerWidth
                                        )
                                    ),
                                    defaultLeadingWidth: 220,
                                    collapseThreshold: 96
                                )
                            }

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
                                            isBranchPaneCollapsed = true
                                        } else {
                                            isBranchPaneCollapsed = false
                                            branchPaneWidth = Double(proposedWidth)
                                        }
                                    }
                                ),
                                minimumLeadingWidth: branchRailWidth,
                                maximumLeadingWidth: branchMaximumWidth,
                                defaultLeadingWidth: 280,
                                collapseThreshold: 96
                            )

                            RepositoryContentView()
                                .frame(
                                    minWidth: contentMinimumWidth,
                                    maxWidth: .infinity
                                )
                                .clipped()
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
    @State private var isAppearanceOpen = false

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

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        VStack {
            HStack {
                Spacer()
                if let error = model.errorMessage {
                    notice(text: error, icon: "exclamationmark.triangle.fill", color: palette.danger)
                } else if let success = model.successMessage {
                    notice(text: success, icon: "checkmark.circle.fill", color: palette.success)
                }
            }
            Spacer()
        }
        .padding(.top, 54)
        .padding(.trailing, 12)
        .animation(.easeInOut(duration: 0.18), value: model.errorMessage)
        .animation(.easeInOut(duration: 0.18), value: model.successMessage)
    }

    /// 构建一条通知。
    ///
    /// - Parameters:
    ///   - text: 通知内容。
    ///   - icon: SF Symbols 图标名。
    ///   - color: 语义状态色。
    /// - Returns: 可关闭的通知视图。
    private func notice(text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemePalette(scheme: colorScheme).primaryText)
                .lineLimit(3)
            Button {
                model.dismissNotices()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemePalette(scheme: colorScheme).secondaryText)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: 520)
        .background(ThemePalette(scheme: colorScheme).panelStrong)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(color.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 20, y: 8)
    }
}

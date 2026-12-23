import SwiftUI

/// 显式使用 SwiftUI 的属性包装器。部分独立命令行工具的 SDK 声明了同名宏但未附带宏插件。
typealias ViewState<Value> = SwiftUI.State<Value>

/// GitLite 的语义化颜色集合。
struct ThemePalette {
    let background: Color
    let elevatedBackground: Color
    let panel: Color
    let panelStrong: Color
    let border: Color
    let divider: Color
    let primaryText: Color
    let secondaryText: Color
    let tertiaryText: Color
    let selection: Color
    let containedCommit: Color
    let accent: Color
    let accentSoft: Color
    let success: Color
    let warning: Color
    let remote: Color
    let danger: Color

    /// 深色主题的常量实例，避免每次 body 求值时重建颜色。
    private static let darkPalette = ThemePalette(isDark: true)

    /// 浅色主题的常量实例，避免每次 body 求值时重建颜色。
    private static let lightPalette = ThemePalette(isDark: false)

    /// 根据当前颜色模式返回缓存的完整主题。
    ///
    /// - Parameter scheme: SwiftUI 当前颜色模式。
    /// - Returns: 对应黑色或白色主题的语义颜色。
    init(scheme: ColorScheme) {
        self = scheme == .dark ? Self.darkPalette : Self.lightPalette
    }

    /// 构建一次性的主题颜色常量。
    ///
    /// - Parameter isDark: 是否生成深色主题。
    /// - Returns: 对应主题的语义颜色。
    private init(isDark: Bool) {
        if isDark {
            background = Color(red: 0.035, green: 0.051, blue: 0.075)
            elevatedBackground = Color(red: 0.048, green: 0.066, blue: 0.094)
            panel = Color(red: 0.043, green: 0.059, blue: 0.084).opacity(0.94)
            panelStrong = Color(red: 0.061, green: 0.082, blue: 0.114).opacity(0.98)
            border = Color(red: 0.13, green: 0.17, blue: 0.23)
            divider = Color.white.opacity(0.085)
            primaryText = Color(red: 0.90, green: 0.93, blue: 0.97)
            secondaryText = Color(red: 0.57, green: 0.63, blue: 0.72)
            tertiaryText = Color(red: 0.40, green: 0.46, blue: 0.55)
            selection = Color(red: 0.12, green: 0.19, blue: 0.29)
            containedCommit = Color(red: 0.105, green: 0.132, blue: 0.205).opacity(0.62)
            accent = Color(red: 0.35, green: 0.61, blue: 1.00)
            accentSoft = Color(red: 0.12, green: 0.26, blue: 0.45)
            success = Color(red: 0.31, green: 0.85, blue: 0.59)
            warning = Color(red: 0.96, green: 0.73, blue: 0.24)
            remote = Color(red: 0.70, green: 0.49, blue: 0.96)
            danger = Color(red: 1.00, green: 0.39, blue: 0.42)
        } else {
            background = Color(red: 0.94, green: 0.95, blue: 0.97)
            elevatedBackground = Color.white.opacity(0.96)
            panel = Color.white.opacity(0.91)
            panelStrong = Color.white.opacity(0.98)
            border = Color(red: 0.79, green: 0.82, blue: 0.87)
            divider = Color.black.opacity(0.075)
            primaryText = Color(red: 0.08, green: 0.11, blue: 0.16)
            secondaryText = Color(red: 0.34, green: 0.39, blue: 0.47)
            tertiaryText = Color(red: 0.49, green: 0.54, blue: 0.61)
            selection = Color(red: 0.84, green: 0.90, blue: 0.99)
            containedCommit = Color(red: 0.84, green: 0.89, blue: 0.98).opacity(0.60)
            accent = Color(red: 0.10, green: 0.42, blue: 0.92)
            accentSoft = Color(red: 0.81, green: 0.89, blue: 1.00)
            success = Color(red: 0.08, green: 0.58, blue: 0.35)
            warning = Color(red: 0.73, green: 0.45, blue: 0.04)
            remote = Color(red: 0.47, green: 0.28, blue: 0.75)
            danger = Color(red: 0.79, green: 0.18, blue: 0.22)
        }
    }
}

/// 统一的弱操作按钮样式。
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    /// 生成按钮内容。
    ///
    /// - Parameter configuration: SwiftUI 按钮配置。
    /// - Returns: 包含按压反馈的按钮视图。
    func makeBody(configuration: Configuration) -> some View {
        let palette = ThemePalette(scheme: colorScheme)
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(configuration.isPressed ? palette.selection : palette.panelStrong)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(palette.border, lineWidth: 1)
            )
    }
}

/// 统一的主操作按钮样式。
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    /// 生成按钮内容。
    ///
    /// - Parameter configuration: SwiftUI 按钮配置。
    /// - Returns: 使用主题强调色的按钮视图。
    func makeBody(configuration: Configuration) -> some View {
        let palette = ThemePalette(scheme: colorScheme)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(palette.accent.opacity(configuration.isPressed ? 0.76 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

/// 仅显示图标的主操作按钮样式。
struct PrimaryIconButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    /// 生成主操作图标按钮。
    ///
    /// - Parameter configuration: SwiftUI 按钮配置。
    /// - Returns: 使用主题强调色的方形图标按钮。
    func makeBody(configuration: Configuration) -> some View {
        let palette = ThemePalette(scheme: colorScheme)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(width: 32, height: 32)
            .background(palette.accent.opacity(configuration.isPressed ? 0.76 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

/// 紧凑图标按钮样式。
struct IconButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    /// 生成图标按钮内容。
    ///
    /// - Parameter configuration: SwiftUI 按钮配置。
    /// - Returns: 38 点方形图标按钮。
    func makeBody(configuration: Configuration) -> some View {
        let palette = ThemePalette(scheme: colorScheme)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(palette.secondaryText)
            .frame(width: 32, height: 32)
            .background(configuration.isPressed ? palette.selection : palette.panelStrong)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(palette.border, lineWidth: 1)
            )
    }
}

/// 通用搜索输入框。
struct SearchField: View {
    let placeholder: String
    @Binding var text: String
    var showsPlaceholder = true

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.tertiaryText)
            TextField(
                "",
                text: $text,
                prompt: Text(showsPlaceholder ? placeholder : "")
            )
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(palette.primaryText)
                .accessibilityLabel(placeholder)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(palette.background.opacity(0.84))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(palette.border, lineWidth: 1)
        )
    }
}

/// 使用 SF Symbols 表达状态，并通过原生悬浮提示补充说明。
struct StatusIcon: View {
    let systemName: String
    let color: Color
    let helpText: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 18, height: 18)
            .help(helpText)
            .accessibilityLabel(helpText)
    }
}

/// IDEA 风格的仓库与分支状态种类。
enum IdeaStatusIconKind {
    case modified
    case incoming
    case outgoing
}

/// 使用 IDEA 的圆点和斜向箭头表达 Git 状态。
struct IdeaStatusIcon: View {
    let kind: IdeaStatusIconKind
    let helpText: String
    let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    /// 创建一个可按场景缩放的 IDEA Git 状态图标。
    ///
    /// - Parameters:
    ///   - kind: 需要绘制的 IDEA 状态种类。
    ///   - helpText: 鼠标悬浮与无障碍说明。
    ///   - size: 图标边长，默认使用仓库列表的 16 点尺寸。
    init(
        kind: IdeaStatusIconKind,
        helpText: String,
        size: CGFloat = 16
    ) {
        self.kind = kind
        self.helpText = helpText
        self.size = size
    }

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: size / 16, y: size / 16)
            switch kind {
            case .modified:
                context.fill(
                    Path(
                        ellipseIn: CGRect(
                            x: 5,
                            y: 5,
                            width: 6,
                            height: 6
                        )
                    ),
                    with: .color(modifiedColor)
                )
            case .incoming:
                drawIncomingArrow(
                    context: &context,
                    color: incomingColor
                )
            case .outgoing:
                drawOutgoingArrow(
                    context: &context,
                    color: outgoingColor
                )
            }
        }
        .frame(width: size, height: size)
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    /// 绘制 IDEA 风格的左下更新箭头。
    ///
    /// - Parameters:
    ///   - context: 当前 Canvas 图形上下文。
    ///   - color: 箭头使用的 IDEA 语义颜色。
    /// - Returns: 无返回值。
    private func drawIncomingArrow(
        context: inout GraphicsContext,
        color: Color
    ) {
        var path = Path()
        path.move(to: CGPoint(x: 12.5, y: 3.5))
        path.addLine(to: CGPoint(x: 3.5, y: 12.5))
        path.move(to: CGPoint(x: 3.5, y: 5.5))
        path.addLine(to: CGPoint(x: 3.5, y: 12.5))
        path.addLine(to: CGPoint(x: 10.5, y: 12.5))
        context.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(
                lineWidth: 1,
                lineCap: .round,
                lineJoin: .round
            )
        )
    }

    /// 绘制 IDEA 风格的右上推送箭头。
    ///
    /// - Parameters:
    ///   - context: 当前 Canvas 图形上下文。
    ///   - color: 箭头使用的 IDEA 语义颜色。
    /// - Returns: 无返回值。
    private func drawOutgoingArrow(
        context: inout GraphicsContext,
        color: Color
    ) {
        var path = Path()
        path.move(to: CGPoint(x: 3.5, y: 12.5))
        path.addLine(to: CGPoint(x: 12.5, y: 3.5))
        path.move(to: CGPoint(x: 5.5, y: 3.5))
        path.addLine(to: CGPoint(x: 12.5, y: 3.5))
        path.addLine(to: CGPoint(x: 12.5, y: 10.5))
        context.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(
                lineWidth: 1,
                lineCap: .round,
                lineJoin: .round
            )
        )
    }

    /// IDEA 修改状态使用的蓝色。
    private var modifiedColor: Color {
        colorScheme == .dark
            ? Color(red: 0.329, green: 0.541, blue: 0.969)
            : Color(red: 0.275, green: 0.510, blue: 0.980)
    }

    /// IDEA 拉取更新状态使用的蓝色。
    private var incomingColor: Color {
        colorScheme == .dark
            ? Color(red: 0.329, green: 0.541, blue: 0.969)
            : Color(red: 0.208, green: 0.455, blue: 0.941)
    }

    /// IDEA 推送状态使用的绿色。
    private var outgoingColor: Color {
        colorScheme == .dark
            ? Color(red: 0.341, green: 0.588, blue: 0.361)
            : Color(red: 0.212, green: 0.588, blue: 0.314)
    }
}

/// 小型状态胶囊。
struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(color.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// 统一的分割线。
struct ThemeDivider: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ThemePalette(scheme: colorScheme).divider
            .opacity(model.hasCustomBackground ? 0.55 : 1)
            .frame(height: 1)
    }
}

/// 可拖动调整前置面板宽度的竖向分隔条。
struct ResizableVerticalDivider: View {
    @Binding var leadingWidth: CGFloat
    let minimumLeadingWidth: CGFloat
    let maximumLeadingWidth: CGFloat
    let defaultLeadingWidth: CGFloat
    let collapseThreshold: CGFloat
    var onDragEnded: (() -> Void)?

    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var dragOriginWidth: CGFloat?
    @ViewState private var lastExpandedWidth: CGFloat?
    @ViewState private var isCursorPushed = false

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        ZStack {
            Color.clear
            palette.divider
                .opacity(model.hasCustomBackground ? 0.62 : 1)
                .frame(width: 1)
        }
        .frame(width: 9)
        .contentShape(Rectangle())
        .onHover { isHovering in
            if isHovering {
                guard !isCursorPushed else {
                    return
                }
                NSCursor.resizeLeftRight.push()
                isCursorPushed = true
            } else {
                guard isCursorPushed else {
                    return
                }
                NSCursor.pop()
                isCursorPushed = false
            }
        }
        .onDisappear {
            guard isCursorPushed else {
                return
            }
            NSCursor.pop()
            isCursorPushed = false
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if dragOriginWidth == nil {
                        dragOriginWidth = leadingWidth
                        if leadingWidth >= collapseThreshold {
                            lastExpandedWidth = leadingWidth
                        }
                    }
                    guard let dragOriginWidth else {
                        return
                    }
                    let proposedWidth = min(
                        maximumLeadingWidth,
                        max(
                            minimumLeadingWidth,
                            dragOriginWidth + value.translation.width
                        )
                    )
                    leadingWidth = proposedWidth < collapseThreshold
                        ? minimumLeadingWidth
                        : proposedWidth
                }
                .onEnded { _ in
                    if leadingWidth >= collapseThreshold {
                        lastExpandedWidth = leadingWidth
                    }
                    dragOriginWidth = nil
                    onDragEnded?()
                }
        )
        .onTapGesture(count: 2) {
            if leadingWidth <= minimumLeadingWidth {
                leadingWidth = min(
                    maximumLeadingWidth,
                    max(
                        minimumLeadingWidth,
                        lastExpandedWidth ?? defaultLeadingWidth
                    )
                )
            } else {
                lastExpandedWidth = leadingWidth
                leadingWidth = minimumLeadingWidth
            }
            onDragEnded?()
        }
        .help("拖动调整宽度，双击收起或恢复")
        .accessibilityLabel("调整面板宽度")
        .accessibilityValue("\(Int(leadingWidth))")
    }
}

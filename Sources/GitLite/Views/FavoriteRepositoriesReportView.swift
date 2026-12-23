import Charts
import SwiftUI

/// 展示全部收藏项目中某位提交人的逐日最晚提交时间。
struct FavoriteRepositoriesReportView: View {
    @EnvironmentObject private var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var authorSearch = ""
    @ViewState private var selectedDate: Date?

    private let calendar = Calendar.current
    private let yAxisValues: [Double] = [
        4, 8, 12, 16, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
    ]

    var body: some View {
        let palette = ThemePalette(scheme: colorScheme)
        HStack(spacing: 0) {
            authorSidebar(palette: palette)
                .frame(width: 220)
            palette.divider
                .frame(width: 1)
            reportWorkspace(palette: palette)
        }
        .background(model.hasCustomBackground ? Color.clear : palette.background)
    }

    /// 构建提交人搜索与选择侧栏。
    ///
    /// - Parameter palette: 当前明暗主题颜色。
    /// - Returns: 只包含必要文字与图标的提交人列表。
    private func authorSidebar(palette: ThemePalette) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "person.2")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 32, height: 32)
                    .background(palette.panelStrong)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(palette.border, lineWidth: 1)
                    )
                Text("提交人")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text("\(model.favoriteReport?.authors.count ?? 0)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.accent)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(palette.accent.opacity(0.14))
                    .clipShape(Circle())
            }
            .padding(.horizontal, 12)
            .frame(height: 56)

            ThemeDivider()

            SearchField(placeholder: "搜索", text: $authorSearch)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)

            ThemeDivider()

            if model.isLoadingFavoriteReport, model.favoriteReport == nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredAuthors) { author in
                            authorRow(author, palette: palette)
                        }
                    }
                    .padding(8)
                }
                .overlay {
                    if filteredAuthors.isEmpty {
                        Image(systemName: "person.2.slash")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(palette.tertiaryText)
                            .help("当前范围没有提交人")
                    }
                }
            }
        }
        .background(model.hasCustomBackground ? Color.clear : palette.panelStrong)
    }

    /// 构建单个提交人选择行。
    ///
    /// - Parameters:
    ///   - author: 真实 Git 邮箱归并后的提交人。
    ///   - palette: 当前明暗主题颜色。
    /// - Returns: 名称、仓库数和最近提交时间行。
    private func authorRow(
        _ author: FavoriteReportAuthorSummary,
        palette: ThemePalette
    ) -> some View {
        let isSelected = author.id == model.favoriteReportSelectedAuthorID
        return Button {
            model.selectFavoriteReportAuthor(author.id)
            selectedDate = nil
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "person")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                    .frame(width: 32, height: 32)
                    .background(
                        isSelected
                            ? palette.accent.opacity(0.18)
                            : palette.panel.opacity(0.6)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 3) {
                    Text(author.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Text("\(author.repositoryCount) repos")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.tertiaryText)
                }

                Spacer(minLength: 4)

                Text(formatClock(author.latestAuthoredAt))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
            }
            .padding(.horizontal, 10)
            .frame(height: 54)
            .background(isSelected ? palette.selection : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .leading) {
                if isSelected {
                    palette.accent
                        .frame(width: 3, height: 34)
                        .clipShape(Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "\(author.name)，\(author.repositoryCount) 个仓库，最近提交 \(formatClock(author.latestAuthoredAt))"
        )
    }

    /// 构建报表头、工具栏、曲线和选中提交状态栏。
    ///
    /// - Parameter palette: 当前明暗主题颜色。
    /// - Returns: 收藏项目报表主工作区。
    private func reportWorkspace(palette: ThemePalette) -> some View {
        VStack(spacing: 0) {
            summaryHeader(palette: palette)
                .frame(height: 56)
            ThemeDivider()
            reportToolbar(palette: palette)
                .frame(height: 48)
            ThemeDivider()
            reportContent(palette: palette)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ThemeDivider()
            selectedCommitStatus(palette: palette)
                .frame(height: 44)
        }
    }

    /// 构建当前提交人与三个关键指标。
    ///
    /// - Parameter palette: 当前明暗主题颜色。
    /// - Returns: 图标优先的紧凑摘要栏。
    private func summaryHeader(palette: ThemePalette) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 32, height: 32)
                .background(palette.accent.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 7))

            Text(selectedAuthor?.name ?? "—")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)

            Text(model.favoriteReportRange.title)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.tertiaryText)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(palette.panelStrong)
                .clipShape(Capsule())

            Spacer()

            summaryMetric(
                icon: "clock",
                value: averageTimeText,
                color: palette.secondaryText
            )
            summaryMetric(
                icon: "moon.stars",
                value: latestTimeText,
                color: palette.warning
            )
            summaryMetric(
                icon: "calendar.badge.checkmark",
                value: "\(dailyPoints.count)",
                color: palette.success
            )
        }
        .padding(.horizontal, 14)
        .background(model.hasCustomBackground ? Color.clear : palette.background)
    }

    /// 构建一个只含图标与数字的摘要指标。
    ///
    /// - Parameters:
    ///   - icon: SF Symbols 图标名称。
    ///   - value: 指标值。
    ///   - color: 指标语义颜色。
    /// - Returns: 紧凑摘要指标。
    private func summaryMetric(
        icon: String,
        value: String,
        color: Color
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
        }
        .foregroundStyle(color)
        .frame(minWidth: 72, alignment: .leading)
    }

    /// 构建仓库范围、日期范围与刷新操作栏。
    ///
    /// - Parameter palette: 当前明暗主题颜色。
    /// - Returns: 可切换天数并刷新的真实报表工具栏。
    private func reportToolbar(palette: ThemePalette) -> some View {
        HStack(spacing: 8) {
            Label(
                "\(model.favoriteReport?.repositoryCount ?? model.filteredFavoriteRepositories.count)",
                systemImage: "star.fill"
            )
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(palette.panelStrong)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(palette.border, lineWidth: 1)
            )

            Menu {
                ForEach(FavoriteReportRange.allCases) { range in
                    Button {
                        selectedDate = nil
                        model.setFavoriteReportRange(range)
                    } label: {
                        if range == model.favoriteReportRange {
                            Label(range.title, systemImage: "checkmark")
                        } else {
                            Text(range.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "calendar")
                    Text(dateRangeText)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(palette.panelStrong)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(palette.border, lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()

            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 32, height: 32)
                .background(palette.accent.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(palette.accent.opacity(0.55), lineWidth: 1)
                )
                .help("最晚提交曲线")

            Button {
                selectedDate = nil
                model.refreshFavoriteReport()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(IconButtonStyle())
            .disabled(model.isLoadingFavoriteReport)
            .help("刷新收藏项目统计")

            Button {
                model.hideFavoriteReport()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(IconButtonStyle())
            .help("关闭报表")
        }
        .padding(.horizontal, 12)
        .background(model.hasCustomBackground ? Color.clear : palette.background)
    }

    /// 根据加载、错误和空数据状态构建报表内容。
    ///
    /// - Parameter palette: 当前明暗主题颜色。
    /// - Returns: 曲线或明确的真实状态页面。
    @ViewBuilder
    private func reportContent(palette: ThemePalette) -> some View {
        if model.isLoadingFavoriteReport, model.favoriteReport == nil {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.favoriteReportErrorMessage {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(palette.danger)
                Text("读取失败")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text(error)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.secondaryText)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.favoriteReport?.repositoryCount == 0 {
            ContentUnavailableView(
                "没有收藏项目",
                systemImage: "star.slash"
            )
            .font(.system(size: 14))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if dailyPoints.isEmpty {
            ContentUnavailableView(
                "该时间段没有提交",
                systemImage: "chart.xyaxis.line"
            )
            .font(.system(size: 14))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            latestCommitChart(palette: palette)
        }
    }

    /// 构建 04:00 切日的每日最晚提交曲线。
    ///
    /// - Parameter palette: 当前明暗主题颜色。
    /// - Returns: 含周末色带、18 点高亮和逐小时网格的交互图表。
    private func latestCommitChart(palette: ThemePalette) -> some View {
        Chart {
            RectangleMark(
                yStart: .value("18点后起点", 18),
                yEnd: .value("次日04点", 28)
            )
            .foregroundStyle(
                palette.accent.opacity(colorScheme == .dark ? 0.025 : 0.04)
            )

            ForEach(weekendDates, id: \.self) { date in
                if let endDate = calendar.date(byAdding: .day, value: 1, to: date) {
                    RectangleMark(
                        xStart: .value("周末开始", date),
                        xEnd: .value("周末结束", endDate),
                        yStart: .value("图表起点", 4),
                        yEnd: .value("图表终点", 28)
                    )
                    .foregroundStyle(
                        palette.warning.opacity(colorScheme == .dark ? 0.055 : 0.095)
                    )
                }
            }

            RectangleMark(
                yStart: .value("下班高亮开始", 17.8),
                yEnd: .value("下班高亮结束", 18.2)
            )
            .foregroundStyle(palette.success.opacity(colorScheme == .dark ? 0.10 : 0.13))

            RuleMark(y: .value("下班时间", 18))
                .foregroundStyle(palette.success.opacity(0.92))
                .lineStyle(StrokeStyle(lineWidth: 1.4))

            ForEach(dailyPoints) { point in
                LineMark(
                    x: .value("日期", point.businessDate),
                    y: .value("最晚提交", point.chartHour),
                    series: .value("连续日期", point.segmentID)
                )
                .foregroundStyle(palette.accent)
                .lineStyle(
                    StrokeStyle(
                        lineWidth: 3,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )

                PointMark(
                    x: .value("日期", point.businessDate),
                    y: .value("最晚提交", point.chartHour)
                )
                .foregroundStyle(
                    calendar.isDateInWeekend(point.businessDate)
                        ? palette.warning
                        : palette.accent
                )
                .symbolSize(calendar.isDateInWeekend(point.businessDate) ? 34 : 24)
            }

            if let selectedPoint {
                RuleMark(x: .value("选中日期", selectedPoint.businessDate))
                    .foregroundStyle(palette.warning.opacity(0.34))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                PointMark(
                    x: .value("选中日期", selectedPoint.businessDate),
                    y: .value("选中时间", selectedPoint.chartHour)
                )
                .foregroundStyle(palette.warning)
                .symbolSize(90)
                .annotation(
                    position: tooltipPosition(for: selectedPoint),
                    spacing: 10
                ) {
                    selectedPointTooltip(selectedPoint, palette: palette)
                }
            }
        }
        .chartYScale(domain: 4...28)
        .chartXScale(domain: chartDateDomain)
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: xAxisDates) { value in
                AxisGridLine()
                    .foregroundStyle(palette.divider.opacity(0.72))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(formatAxisDate(date))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(
                                calendar.isDateInWeekend(date)
                                    ? palette.warning
                                    : palette.secondaryText
                            )
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yAxisValues) { value in
                if let hour = value.as(Double.self) {
                    AxisGridLine(stroke: gridStroke(for: hour))
                        .foregroundStyle(gridColor(for: hour, palette: palette))
                    AxisValueLabel {
                        HStack(spacing: 4) {
                            Text(formatAxisHour(hour))
                            if hour == 18 {
                                Image(systemName: "sunset")
                            } else if hour == 28 {
                                Image(systemName: "moon.stars")
                            }
                        }
                        .font(.system(size: 11, weight: hour == 18 || hour == 24 ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(axisColor(for: hour, palette: palette))
                    }
                }
            }
        }
        .chartPlotStyle { plotArea in
            plotArea
                .background(
                    model.hasCustomBackground
                        ? palette.background.opacity(colorScheme == .dark ? 0.64 : 0.74)
                        : palette.background
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .chartXSelection(value: $selectedDate)
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(model.hasCustomBackground ? Color.clear : palette.background)
    }

    /// 构建选中曲线点的紧凑提示框。
    ///
    /// - Parameters:
    ///   - point: 当前选中的真实逐日最晚提交。
    ///   - palette: 当前明暗主题颜色。
    /// - Returns: 时间、日期和当日提交量提示。
    private func selectedPointTooltip(
        _ point: FavoriteReportDailyLatest,
        palette: ThemePalette
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.warning)
                .frame(width: 30, height: 30)
                .background(palette.warning.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 4) {
                Text(formatClock(point.latestCommit.authoredAt))
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                HStack(spacing: 8) {
                    Text(formatAxisDate(point.businessDate))
                        .foregroundStyle(palette.warning)
                    Label("\(point.commitCount)", systemImage: "point.3.connected.trianglepath.dotted")
                        .foregroundStyle(palette.success)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 64)
        .background(palette.panelStrong)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(palette.warning.opacity(0.65), lineWidth: 1)
        )
        .fixedSize(horizontal: true, vertical: false)
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.14), radius: 14, y: 6)
    }

    /// 根据选中日期在横轴中的位置决定提示框展开方向。
    ///
    /// - Parameter point: 当前选中的真实逐日最晚提交。
    /// - Returns: 左半区向右展开，右半区向左展开，避免超出图表边界。
    private func tooltipPosition(
        for point: FavoriteReportDailyLatest
    ) -> AnnotationPosition {
        let domain = chartDateDomain
        let midpoint = domain.lowerBound.addingTimeInterval(
            domain.upperBound.timeIntervalSince(domain.lowerBound) / 2
        )
        return point.businessDate < midpoint ? .trailing : .leading
    }

    /// 构建图表底部的选中提交详情。
    ///
    /// - Parameter palette: 当前明暗主题颜色。
    /// - Returns: 时间、日期、仓库、哈希和当日数量状态行。
    private func selectedCommitStatus(palette: ThemePalette) -> some View {
        HStack(spacing: 18) {
            if let selectedPoint {
                statusValue(
                    icon: "clock",
                    text: formatClock(selectedPoint.latestCommit.authoredAt),
                    color: palette.accent
                )
                statusValue(
                    icon: "calendar",
                    text: formatAxisDate(selectedPoint.businessDate),
                    color: palette.secondaryText
                )
                statusValue(
                    icon: "folder",
                    text: selectedPoint.latestCommit.repositoryName,
                    color: palette.primaryText
                )
                statusValue(
                    icon: "point.3.connected.trianglepath.dotted",
                    text: selectedPoint.latestCommit.shortHash,
                    color: palette.secondaryText
                )
                statusValue(
                    icon: "gauge.with.dots.needle.33percent",
                    text: "\(selectedPoint.commitCount)",
                    color: palette.success
                )
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .background(model.hasCustomBackground ? Color.clear : palette.panelStrong)
    }

    /// 构建底部状态栏中的一个图标值。
    ///
    /// - Parameters:
    ///   - icon: SF Symbols 图标名称。
    ///   - text: 真实提交属性文本。
    ///   - color: 当前属性语义颜色。
    /// - Returns: 紧凑图标值。
    private func statusValue(
        icon: String,
        text: String,
        color: Color
    ) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
    }

    /// 返回搜索条件过滤后的真实提交人。
    private var filteredAuthors: [FavoriteReportAuthorSummary] {
        let authors = model.favoriteReport?.authors ?? []
        let query = authorSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return authors
        }
        return authors.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.email.localizedCaseInsensitiveContains(query)
        }
    }

    /// 返回当前选择的提交人摘要。
    private var selectedAuthor: FavoriteReportAuthorSummary? {
        guard let authorID = model.favoriteReportSelectedAuthorID else {
            return nil
        }
        return model.favoriteReport?.authors.first { $0.id == authorID }
    }

    /// 返回当前提交人的逐日最晚提交点。
    private var dailyPoints: [FavoriteReportDailyLatest] {
        model.favoriteReportDailyLatest()
    }

    /// 返回时间选择对应的最近真实数据点；未选择时使用最后一天。
    private var selectedPoint: FavoriteReportDailyLatest? {
        guard let selectedDate else {
            return dailyPoints.last
        }
        return dailyPoints.min {
            abs($0.businessDate.timeIntervalSince(selectedDate))
                < abs($1.businessDate.timeIntervalSince(selectedDate))
        }
    }

    /// 返回图表需要着色的周末日期。
    private var weekendDates: [Date] {
        guard let report = model.favoriteReport else {
            return []
        }
        var dates: [Date] = []
        var date = calendar.startOfDay(for: report.rangeStart)
        let endDate = AppViewModel.favoriteReportBusinessDate(for: report.rangeEnd, calendar: calendar)
        while date <= endDate {
            if calendar.isDateInWeekend(date) {
                dates.append(date)
            }
            guard let nextDate = calendar.date(byAdding: .day, value: 1, to: date) else {
                break
            }
            date = nextDate
        }
        return dates
    }

    /// 返回随报表范围变化的横轴日期刻度。
    private var xAxisDates: [Date] {
        guard let report = model.favoriteReport else {
            return []
        }
        let dayStride: Int
        switch model.favoriteReportRange {
        case .sevenDays:
            dayStride = 1
        case .thirtyDays:
            dayStride = 3
        case .ninetyDays:
            dayStride = 7
        }
        var dates: [Date] = []
        var date = calendar.startOfDay(for: report.rangeStart)
        let endDate = AppViewModel.favoriteReportBusinessDate(for: report.rangeEnd, calendar: calendar)
        while date <= endDate {
            dates.append(date)
            guard let nextDate = calendar.date(
                byAdding: .day,
                value: dayStride,
                to: date
            ) else {
                break
            }
            date = nextDate
        }
        if let lastDate = dates.last,
           !calendar.isDate(lastDate, inSameDayAs: endDate) {
            dates.append(endDate)
        }
        return dates
    }

    /// 返回横轴完整时间范围并为最后一天留出宽度。
    private var chartDateDomain: ClosedRange<Date> {
        guard let report = model.favoriteReport else {
            let now = Date()
            return now...now
        }
        let endDate = calendar.date(
            byAdding: .day,
            value: 1,
            to: AppViewModel.favoriteReportBusinessDate(for: report.rangeEnd, calendar: calendar)
        ) ?? report.rangeEnd
        return calendar.startOfDay(for: report.rangeStart)...endDate
    }

    /// 返回摘要中的平均最晚提交时间。
    private var averageTimeText: String {
        guard !dailyPoints.isEmpty else {
            return "—"
        }
        let average = dailyPoints.map(\.chartHour).reduce(0, +)
            / Double(dailyPoints.count)
        return formatChartHour(average)
    }

    /// 返回摘要中的最晚纪录。
    private var latestTimeText: String {
        guard let point = dailyPoints.max(by: { $0.chartHour < $1.chartHour }) else {
            return "—"
        }
        return formatClock(point.latestCommit.authoredAt)
    }

    /// 返回工具栏中的真实日期范围。
    private var dateRangeText: String {
        guard let report = model.favoriteReport else {
            return model.favoriteReportRange.title
        }
        return "\(formatAxisDate(report.rangeStart)) – \(formatAxisDate(AppViewModel.favoriteReportBusinessDate(for: report.rangeEnd, calendar: calendar)))"
    }

    /// 根据小时刻度返回主题网格颜色。
    ///
    /// - Parameters:
    ///   - hour: 4—28 连续小时刻度。
    ///   - palette: 当前明暗主题颜色。
    /// - Returns: 18 点、24 点和普通小时的层级颜色。
    private func gridColor(
        for hour: Double,
        palette: ThemePalette
    ) -> Color {
        if hour == 18 {
            return palette.success.opacity(0.92)
        }
        if hour == 24 {
            return palette.accent.opacity(0.72)
        }
        if hour >= 18 {
            return palette.border.opacity(hour.truncatingRemainder(dividingBy: 2) == 0 ? 0.88 : 0.62)
        }
        return palette.divider.opacity(0.78)
    }

    /// 根据小时刻度返回主题文字颜色。
    ///
    /// - Parameters:
    ///   - hour: 4—28 连续小时刻度。
    ///   - palette: 当前明暗主题颜色。
    /// - Returns: 18 点、24 点和普通刻度的语义颜色。
    private func axisColor(
        for hour: Double,
        palette: ThemePalette
    ) -> Color {
        if hour == 18 {
            return palette.success
        }
        if hour == 24 {
            return palette.accent
        }
        if hour == 28 {
            return palette.warning
        }
        return hour >= 18
            ? palette.primaryText.opacity(0.82)
            : palette.tertiaryText
    }

    /// 根据小时层级返回网格线宽。
    ///
    /// - Parameter hour: 4—28 连续小时刻度。
    /// - Returns: 18 点和 24 点更强，其余小时保持细线。
    private func gridStroke(for hour: Double) -> StrokeStyle {
        StrokeStyle(lineWidth: hour == 18 || hour == 24 ? 1.2 : 0.7)
    }

    /// 格式化真实提交时间为 24 小时时钟。
    ///
    /// - Parameter date: 真实提交时间。
    /// - Returns: HH:mm 文本。
    private func formatClock(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle()
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
        )
    }

    /// 格式化连续小时数为正常 24 小时时钟。
    ///
    /// - Parameter hour: 4—28 的连续小数小时。
    /// - Returns: 对应 HH:mm 文本。
    private func formatChartHour(_ hour: Double) -> String {
        let totalMinutes = Int((hour * 60).rounded()) % (24 * 60)
        return String(
            format: "%02d:%02d",
            totalMinutes / 60,
            totalMinutes % 60
        )
    }

    /// 格式化横轴日期。
    ///
    /// - Parameter date: 需要显示的日期。
    /// - Returns: MM/dd 文本。
    private func formatAxisDate(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle()
                .month(.twoDigits)
                .day(.twoDigits)
        )
    }

    /// 格式化 4—28 小时轴刻度。
    ///
    /// - Parameter hour: 连续小时刻度。
    /// - Returns: 24 保持 24，25—28 映射为 01—04。
    private func formatAxisHour(_ hour: Double) -> String {
        let value = Int(hour.rounded())
        if value == 24 {
            return "24"
        }
        return String(format: "%02d", value > 24 ? value - 24 : value)
    }
}

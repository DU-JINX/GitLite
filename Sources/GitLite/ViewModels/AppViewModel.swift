import AppKit
import Foundation
import UniformTypeIdentifiers

/// 管理 GitLite 的工作区状态与所有用户操作。
@MainActor
final class AppViewModel: ObservableObject {
    @Published private(set) var repositories: [RepositorySummary] = []
    @Published private(set) var details: RepositoryDetails? {
        didSet {
            recomputeFilteredCommits()
        }
    }
    @Published private(set) var selectedRepositoryID: String?
    @Published private(set) var selectedChangeID: String?
    @Published private(set) var selectedChangeDiffScope: ChangeDiffScope = .unstaged
    @Published private(set) var selectedBranchID: String?
    @Published private(set) var selectedCommitID: String?
    @Published private(set) var selectedDiff = ""
    @Published private(set) var favoriteRepositoryIDs: Set<String>
    @Published private(set) var favoriteBranchIDs: Set<String>
    @Published private(set) var repositoryKeywords: [String: String]
    @Published private(set) var isScanning = false
    @Published private(set) var isLoadingDetails = false
    @Published private(set) var isLoadingLog = false
    @Published private(set) var isRunningCommand = false
    @Published private(set) var showIgnoredChanges = false
    @Published private(set) var terminalEntries: [GitTerminalEntry] = []
    @Published var activeTab: WorkspaceTab = .log
    @Published var repositorySearch = ""
    @Published var branchSearch = ""
    @Published var commitSearch = "" {
        didSet {
            guard commitSearch != oldValue else {
                return
            }
            recomputeFilteredCommits()
        }
    }
    @Published var logReferenceFilter: String?
    @Published var logAuthorFilter: String? {
        didSet {
            guard logAuthorFilter != oldValue else {
                return
            }
            recomputeFilteredCommits()
        }
    }
    @Published var logDateFilter: GitLogDateFilter = .all {
        didSet {
            guard logDateFilter != oldValue else {
                return
            }
            recomputeFilteredCommits()
        }
    }
    @Published var logPathFilter = ""
    @Published var logRegexEnabled = false {
        didSet {
            guard logRegexEnabled != oldValue else {
                return
            }
            recomputeFilteredCommits()
        }
    }
    @Published var logCaseSensitive = false {
        didSet {
            guard logCaseSensitive != oldValue else {
                return
            }
            recomputeFilteredCommits()
        }
    }
    @Published var logSortOrder: GitLogSortOrder = .newestFirst {
        didSet {
            guard logSortOrder != oldValue else {
                return
            }
            recomputeFilteredCommits()
        }
    }
    /// 当前筛选条件下的日志列表；仅在输入变化时重算，避免视图每次访问都重新过滤。
    @Published private(set) var filteredCommits: [GitCommit] = []
    @Published var changeSearch = ""
    @Published var commitMessage = ""
    @Published var terminalInput = ""
    @Published var branchComparison: GitBranchComparison?
    @Published var errorMessage: String? {
        didSet {
            scheduleErrorNoticeDismissal(for: errorMessage)
        }
    }
    @Published var successMessage: String? {
        didSet {
            scheduleSuccessNoticeDismissal(for: successMessage)
        }
    }
    @Published var themeMode: ThemeMode {
        didSet {
            defaults.set(themeMode.rawValue, forKey: Keys.themeMode)
        }
    }
    @Published var backgroundPath: String {
        didSet {
            defaults.set(backgroundPath, forKey: Keys.backgroundPath)
        }
    }
    @Published private(set) var backgroundImage: NSImage?
    @Published var backgroundOpacity: Double {
        didSet {
            defaults.set(backgroundOpacity, forKey: Keys.backgroundOpacity)
        }
    }
    @Published var backgroundBlur: Double {
        didSet {
            defaults.set(backgroundBlur, forKey: Keys.backgroundBlur)
        }
    }

    private enum Keys {
        static let workspacePath = "workspacePath"
        static let selectedRepositoryPath = "selectedRepositoryPath"
        static let themeMode = "themeMode"
        static let backgroundPath = "backgroundPath"
        static let backgroundOpacity = "backgroundOpacity"
        static let backgroundBlur = "backgroundBlur"
        static let favoriteRepositoryIDs = "favoriteRepositoryIDs"
        static let favoriteBranchIDs = "favoriteBranchIDs"
        static let repositoryKeywords = "repositoryKeywords"
    }

    private let defaults: UserDefaults
    private let gitService = GitService()
    private let workspaceScanner = WorkspaceScanner()
    private var detailsTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private var externalRefreshTask: Task<Void, Never>?
    private var repositoryWatcher: RepositoryFileWatcher?
    private var ignoreRepositoryEventsUntil = Date.distantPast
    private var pendingRepositoryFileEventID: String?
    private var repositoryEventRetryTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var logLoadGeneration = 0
    private var detailsLoadGeneration = 0
    private var workspaceLoadGeneration = 0
    /// 应用是否已进入退出清理阶段；置位后不再启动扫描或文件监听。
    private var isTerminated = false
    private var errorNoticeDismissalTask: Task<Void, Never>?
    private var successNoticeDismissalTask: Task<Void, Never>?
    /// 等待合并写入终端的输出块，按终端记录分组。
    private var pendingTerminalChunks: [UUID: String] = [:]
    private var terminalFlushTask: Task<Void, Never>?
    private static let terminalEntryLimit = 200
    private static let terminalOutputCharacterLimit = 300_000
    /// 超过上限该余量后才触发一次截断，避免每个输出块都搬移整串文本。
    private static let terminalOutputTrimMargin = 20_000
    /// 单次截断后的目标长度，低于上限以便下次继续累积。
    private static let terminalOutputTrimTarget = 240_000
    private static let terminalTruncationMarker = "… 前部输出过长，已省略 …\n"
    /// 选中文件 Diff 的加载占位文本。
    private static let diffLoadingPlaceholder = "正在读取 Diff…"
    /// 匹配 CSI 形式的 ANSI 转义序列（如 `\u{1B}[32m`、`\u{1B}[2K`）。
    private static let ansiEscapeExpression = try? NSRegularExpression(
        pattern: "\u{1B}\\[[0-9;:?]*[ -/]*[@-~]"
    )

    /// 创建应用状态并加载持久化外观设置。
    ///
    /// - Parameter defaults: 用于保存工作区与外观配置的用户默认值。
    /// - Returns: 已初始化的应用状态对象。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.favoriteRepositoryIDs = Set(
            defaults.stringArray(forKey: Keys.favoriteRepositoryIDs) ?? []
        )
        self.favoriteBranchIDs = Set(
            defaults.stringArray(forKey: Keys.favoriteBranchIDs) ?? []
        )
        self.repositoryKeywords = defaults.dictionary(
            forKey: Keys.repositoryKeywords
        ) as? [String: String] ?? [:]
        let storedTheme = defaults.string(forKey: Keys.themeMode) ?? ThemeMode.dark.rawValue
        self.themeMode = ThemeMode(rawValue: storedTheme) ?? .dark
        let storedBackgroundPath = defaults.string(forKey: Keys.backgroundPath) ?? ""
        self.backgroundPath = storedBackgroundPath
        self.backgroundImage = nil
        let storedOpacity = defaults.object(forKey: Keys.backgroundOpacity) as? Double
        self.backgroundOpacity = min(max(storedOpacity ?? 0.72, 0.20), 1)
        let storedBlur = defaults.object(forKey: Keys.backgroundBlur) as? Double
        self.backgroundBlur = min(max(storedBlur ?? 2, 0), 16)
        // 背景图片改为后台读取，避免启动时在主线程同步解码大图。
        loadBackgroundImage(from: storedBackgroundPath)
    }

    /// 在后台读取背景图片数据，再回到主线程解码并发布。
    ///
    /// - Parameter path: 背景图片的绝对路径；为空时不执行任何操作。
    /// - Returns: 无返回值；读取完成时若路径已变化则丢弃结果。
    private func loadBackgroundImage(from path: String) {
        guard !path.isEmpty else {
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            let data = try? Data(contentsOf: URL(fileURLWithPath: path))
            await MainActor.run { [weak self] in
                guard let self, self.backgroundPath == path else {
                    return
                }
                self.backgroundImage = data.flatMap { NSImage(data: $0) }
            }
        }
    }

    var workspacePath: String {
        defaults.string(forKey: Keys.workspacePath) ?? ""
    }

    /// 当前是否存在可正常渲染的自定义背景。
    var hasCustomBackground: Bool {
        backgroundImage != nil
    }

    var selectedRepository: RepositorySummary? {
        repositories.first { $0.id == selectedRepositoryID }
    }

    var selectedChange: WorkingTreeChange? {
        details?.changes.first { $0.id == selectedChangeID }
    }

    var selectedBranch: GitBranch? {
        let branches = (details?.localBranches ?? []) + (details?.remoteBranches ?? [])
        return branches.first { $0.id == selectedBranchID }
    }

    var selectedCommit: GitCommit? {
        details?.commits.first { $0.id == selectedCommitID }
    }

    var filteredRepositories: [RepositorySummary] {
        guard !repositorySearch.isEmpty else {
            return repositories
        }
        return repositories.filter {
            $0.name.localizedCaseInsensitiveContains(repositorySearch)
                || $0.path.localizedCaseInsensitiveContains(repositorySearch)
        }
    }

    var filteredFavoriteRepositories: [RepositorySummary] {
        filteredRepositories.filter { favoriteRepositoryIDs.contains($0.id) }
    }

    var filteredUnfavoriteRepositories: [RepositorySummary] {
        filteredRepositories.filter { !favoriteRepositoryIDs.contains($0.id) }
    }

    var filteredLocalBranches: [GitBranch] {
        filterBranches(details?.localBranches ?? [])
    }

    var filteredRemoteBranches: [GitBranch] {
        filterBranches(details?.remoteBranches ?? [])
    }

    var filteredTags: [GitTag] {
        guard !branchSearch.isEmpty else {
            return details?.tags ?? []
        }
        return (details?.tags ?? []).filter {
            $0.name.localizedCaseInsensitiveContains(branchSearch)
        }
    }

    var logAuthors: [String] {
        Array(Set(details?.commits.map(\.author) ?? [])).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    var commitSearchError: String? {
        guard logRegexEnabled, !commitSearch.isEmpty else {
            return nil
        }
        do {
            _ = try NSRegularExpression(
                pattern: commitSearch,
                options: logCaseSensitive ? [] : [.caseInsensitive]
            )
            return nil
        } catch {
            return "正则表达式无效"
        }
    }

    /// 依据当前输入重算日志筛选结果。
    ///
    /// - Returns: 无返回值；结果写入 `filteredCommits`，正则只在输入变化时编译一次。
    private func recomputeFilteredCommits() {
        var commits = details?.commits ?? []
        if let logAuthorFilter {
            commits = commits.filter { $0.author == logAuthorFilter }
        }
        if let cutoffDate = logDateFilter.cutoffDate() {
            commits = commits.filter {
                guard let authoredAt = $0.authoredAt else {
                    return false
                }
                return authoredAt >= cutoffDate
            }
        }
        if !commitSearch.isEmpty {
            if logRegexEnabled {
                guard let expression = try? NSRegularExpression(
                    pattern: commitSearch,
                    options: logCaseSensitive ? [] : [.caseInsensitive]
                ) else {
                    filteredCommits = []
                    return
                }
                commits = commits.filter {
                    let content = commitSearchContent(for: $0)
                    let range = NSRange(content.startIndex..., in: content)
                    return expression.firstMatch(in: content, range: range) != nil
                }
            } else {
                commits = commits.filter {
                    let content = commitSearchContent(for: $0)
                    if logCaseSensitive {
                        return content.contains(commitSearch)
                    }
                    return content.localizedCaseInsensitiveContains(commitSearch)
                }
            }
        }
        if logSortOrder == .oldestFirst {
            commits.reverse()
        }
        filteredCommits = commits
    }

    var filteredChanges: [WorkingTreeChange] {
        guard !changeSearch.isEmpty else {
            return details?.changes ?? []
        }
        return (details?.changes ?? []).filter {
            $0.path.localizedCaseInsensitiveContains(changeSearch)
                || $0.statusText.localizedCaseInsensitiveContains(changeSearch)
        }
    }

    /// 在首次显示时恢复上次工作区。
    ///
    /// - Returns: 无返回值；有保存路径时自动扫描。
    func restoreWorkspaceIfAvailable() {
        guard repositories.isEmpty, !workspacePath.isEmpty else {
            return
        }
        Task {
            await loadWorkspace(path: workspacePath)
        }
    }

    /// 打开目录选择器并加载用户选择的工作区。
    ///
    /// - Returns: 无返回值；取消选择时保持现状。
    func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.title = "选择包含 Git 项目的文件夹"
        panel.prompt = "选择文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if !workspacePath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: workspacePath)
        }
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            Task { @MainActor [weak self] in
                await self?.loadWorkspace(path: url.path)
            }
        }
    }

    /// 打开图片选择器并保存自定义背景。
    ///
    /// - Returns: 无返回值；取消选择时保持现状。
    func chooseBackground() {
        let panel = NSOpenPanel()
        panel.title = "选择 GitLite 背景图"
        panel.prompt = "使用此图片"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            // 在后台读取图片数据，主线程只负责发布结果，避免同步解码卡顿。
            Task.detached(priority: .userInitiated) { [weak self] in
                let data = try? Data(contentsOf: url)
                await MainActor.run { [weak self] in
                    guard let self else {
                        return
                    }
                    guard let data, let image = NSImage(data: data) else {
                        self.errorMessage = "无法读取所选图片。"
                        return
                    }
                    self.backgroundImage = image
                    self.backgroundPath = url.path
                    self.backgroundOpacity = max(self.backgroundOpacity, 0.72)
                    self.successMessage = "背景图片已更新。"
                }
            }
        }
    }

    /// 清除自定义背景。
    ///
    /// - Returns: 无返回值。
    func clearBackground() {
        backgroundImage = nil
        backgroundPath = ""
        successMessage = "已恢复纯色背景。"
    }

    /// 加载指定工作区中的全部仓库。
    ///
    /// - Parameter path: 工作区绝对路径。
    /// - Returns: 无返回值；状态通过发布属性更新。
    func loadWorkspace(path: String) async {
        // 1. 应用退出后不再启动扫描；后一次加载取代仍在进行的前一次。
        guard !isTerminated else {
            return
        }
        workspaceLoadGeneration &+= 1
        let generation = workspaceLoadGeneration

        // 2. 切换到扫描状态并清理旧提示。
        isScanning = true
        defer {
            // 只有仍是最新一次加载时才结束扫描状态，避免被新加载抢先复位。
            if generation == workspaceLoadGeneration {
                isScanning = false
            }
        }
        repositoryWatcher?.stop()
        repositoryWatcher = nil
        pendingRepositoryFileEventID = nil
        repositoryEventRetryTask?.cancel()
        repositoryEventRetryTask = nil
        errorMessage = nil
        successMessage = nil
        let previousSelection = defaults.string(forKey: Keys.selectedRepositoryPath)

        do {
            // 3. 扫描真实仓库并保存工作区路径。
            let scanResult = try await workspaceScanner.scan(
                workspaceURL: URL(fileURLWithPath: path)
            )
            // 扫描期间可能已开始新加载或进入退出流程，过期结果直接丢弃。
            guard generation == workspaceLoadGeneration, !isTerminated else {
                return
            }
            let foundRepositories = scanResult.repositories
            repositories = foundRepositories
            let previousWorkspacePath = defaults.string(forKey: Keys.workspacePath)
            defaults.set(path, forKey: Keys.workspacePath)
            // 只有重扫同一工作区且扫描完整成功时才修剪收藏与关键字：
            // 切换工作区或部分目录读取失败时，缺席仓库并不代表已被删除。
            if previousWorkspacePath == path, scanResult.warnings.isEmpty {
                pruneRepositoryMetadata(existingIDs: Set(foundRepositories.map(\.id)))
            }

            // 4. 优先恢复上次仓库，否则选择第一个仓库。
            let nextSelection = foundRepositories.first(where: { $0.id == previousSelection })
                ?? foundRepositories.first(where: { favoriteRepositoryIDs.contains($0.id) })
                ?? foundRepositories.first
            if selectedRepositoryID != nextSelection?.id {
                // 切换到不同仓库时清空旧的日志范围过滤，
                // 避免残留引用在新仓库上触发 unknown revision 报错。
                resetLogFilters()
            }
            selectedRepositoryID = nextSelection?.id
            defaults.set(nextSelection?.id, forKey: Keys.selectedRepositoryPath)

            // 5. 加载所选仓库详情或呈现真实空状态。
            if let nextSelection {
                startWatching(repository: nextSelection)
                await loadDetails(for: nextSelection)
                guard generation == workspaceLoadGeneration, !isTerminated else {
                    return
                }
            } else {
                details = nil
                selectedChangeID = nil
                selectedDiff = ""
            }
            if !scanResult.warnings.isEmpty, errorMessage == nil {
                let preview = scanResult.warnings.prefix(3).joined(separator: "\n")
                let remainder = scanResult.warnings.count - min(
                    scanResult.warnings.count,
                    3
                )
                errorMessage = remainder > 0
                    ? "扫描完成，但有 \(scanResult.warnings.count) 个目录读取失败：\n\(preview)\n另有 \(remainder) 个错误。"
                    : "扫描完成，但有目录读取失败：\n\(preview)"
            }
        } catch {
            guard generation == workspaceLoadGeneration, !isTerminated else {
                return
            }
            repositories = []
            details = nil
            errorMessage = error.localizedDescription
        }
    }

    /// 清理已不存在仓库的收藏与关键字，避免持久化数据无限增长。
    ///
    /// - Parameter existingIDs: 本次扫描得到的全部仓库标识。
    /// - Returns: 无返回值；有变化时同步写回用户默认值。
    private func pruneRepositoryMetadata(existingIDs: Set<String>) {
        let staleFavorites = favoriteRepositoryIDs.subtracting(existingIDs)
        if !staleFavorites.isEmpty {
            favoriteRepositoryIDs.subtract(staleFavorites)
            defaults.set(
                Array(favoriteRepositoryIDs).sorted(),
                forKey: Keys.favoriteRepositoryIDs
            )
        }
        let staleKeywordIDs = repositoryKeywords.keys.filter { !existingIDs.contains($0) }
        if !staleKeywordIDs.isEmpty {
            for repositoryID in staleKeywordIDs {
                repositoryKeywords.removeValue(forKey: repositoryID)
            }
            defaults.set(repositoryKeywords, forKey: Keys.repositoryKeywords)
        }
        // 分支收藏键格式为 “仓库标识|分支标识”，同样清理已消失仓库的条目。
        let staleBranchKeys = favoriteBranchIDs.filter { key in
            !existingIDs.contains { key.hasPrefix($0 + "|") }
        }
        if !staleBranchKeys.isEmpty {
            favoriteBranchIDs.subtract(staleBranchKeys)
            defaults.set(
                Array(favoriteBranchIDs).sorted(),
                forKey: Keys.favoriteBranchIDs
            )
        }
    }

    /// 刷新当前工作区。
    ///
    /// - Returns: 无返回值。
    func refreshWorkspace() {
        guard !workspacePath.isEmpty else {
            return
        }
        Task {
            await loadWorkspace(path: workspacePath)
        }
    }

    /// 选择一个仓库并读取详情。
    ///
    /// - Parameter repository: 用户点击的仓库概要。
    /// - Returns: 无返回值。
    func selectRepository(_ repository: RepositorySummary) {
        guard repository.id != selectedRepositoryID || details == nil else {
            return
        }
        resetLogFilters()
        selectedRepositoryID = repository.id
        defaults.set(repository.id, forKey: Keys.selectedRepositoryPath)
        startWatching(repository: repository)
        detailsTask?.cancel()
        detailsTask = Task {
            await loadDetails(for: repository)
        }
    }

    /// 判断仓库是否已收藏。
    ///
    /// - Parameter repository: 需要检查的仓库。
    /// - Returns: 仓库已收藏时返回 `true`。
    func isFavorite(_ repository: RepositorySummary) -> Bool {
        favoriteRepositoryIDs.contains(repository.id)
    }

    /// 切换仓库收藏状态并持久化。
    ///
    /// - Parameter repository: 需要收藏或取消收藏的仓库。
    /// - Returns: 无返回值。
    func toggleFavorite(_ repository: RepositorySummary) {
        if favoriteRepositoryIDs.contains(repository.id) {
            favoriteRepositoryIDs.remove(repository.id)
        } else {
            favoriteRepositoryIDs.insert(repository.id)
        }
        defaults.set(Array(favoriteRepositoryIDs).sorted(), forKey: Keys.favoriteRepositoryIDs)
    }

    /// 读取仓库由用户设置的窄栏关键字。
    ///
    /// - Parameter repository: 需要读取关键字的仓库。
    /// - Returns: 已保存的关键字；未自定义时返回 `nil`。
    func customKeyword(for repository: RepositorySummary) -> String? {
        repositoryKeywords[repository.id]
    }

    /// 保存或清除仓库窄栏关键字。
    ///
    /// - Parameters:
    ///   - keyword: 用户输入的关键字；空字符串表示恢复自动关键字。
    ///   - repository: 需要更新关键字的仓库。
    /// - Returns: 无返回值。
    func setCustomKeyword(
        _ keyword: String,
        for repository: RepositorySummary
    ) {
        let normalizedKeyword = String(
            keyword
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(4)
        )
        if normalizedKeyword.isEmpty {
            repositoryKeywords.removeValue(forKey: repository.id)
        } else {
            repositoryKeywords[repository.id] = normalizedKeyword
        }
        defaults.set(repositoryKeywords, forKey: Keys.repositoryKeywords)
    }

    /// 选择分支供 IDEA 风格工具栏和右键操作使用。
    ///
    /// - Parameter branch: 用户单击的本地或远程分支。
    /// - Returns: 无返回值；不会切换工作区分支。
    func selectBranch(_ branch: GitBranch) {
        selectedBranchID = branch.id
    }

    /// 判断当前仓库中的分支是否已收藏。
    ///
    /// - Parameter branch: 需要检查的分支。
    /// - Returns: 分支已收藏时返回 `true`。
    func isFavorite(_ branch: GitBranch) -> Bool {
        guard let repository = selectedRepository else {
            return false
        }
        return favoriteBranchIDs.contains(branchFavoriteKey(repository: repository, branch: branch))
    }

    /// 切换分支收藏状态并持久化。
    ///
    /// - Parameter branch: 需要收藏或取消收藏的分支。
    /// - Returns: 无返回值。
    func toggleFavorite(_ branch: GitBranch) {
        guard let repository = selectedRepository else {
            return
        }
        let key = branchFavoriteKey(repository: repository, branch: branch)
        if favoriteBranchIDs.contains(key) {
            favoriteBranchIDs.remove(key)
        } else {
            favoriteBranchIDs.insert(key)
        }
        defaults.set(Array(favoriteBranchIDs).sorted(), forKey: Keys.favoriteBranchIDs)
    }

    /// 选择提交日志的引用范围并重新读取真实 Git 日志。
    ///
    /// - Parameter reference: 分支、标签、哈希或比较表达式；空表示全部引用。
    /// - Returns: 无返回值。
    func setLogReferenceFilter(_ reference: String?) {
        logReferenceFilter = reference
        reloadLog()
    }

    /// 应用仓库相对路径筛选并重新读取 Git 日志。
    ///
    /// - Parameter path: 仓库相对路径；空字符串表示全部路径。
    /// - Returns: 无返回值。
    func setLogPathFilter(_ path: String) {
        logPathFilter = path.trimmingCharacters(in: .whitespacesAndNewlines)
        reloadLog()
    }

    /// 重新读取当前日志范围。
    ///
    /// - Returns: 无返回值。
    func reloadLog() {
        guard let repository = selectedRepository else {
            return
        }
        Task {
            await loadScopedLog(for: repository)
        }
    }

    /// 选择一条提交记录。
    ///
    /// - Parameter commit: 用户单击的提交。
    /// - Returns: 无返回值。
    func selectCommit(_ commit: GitCommit) {
        selectedCommitID = commit.id
    }

    /// 导航到指定哈希、分支或标签。
    ///
    /// - Parameter revision: Git 可解析的修订表达式。
    /// - Returns: 无返回值。
    func goToRevision(_ revision: String) {
        let trimmed = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let repository = selectedRepository else {
            return
        }
        // 参与日志加载代数，避免与其他日志读取互相覆盖结果。
        logLoadGeneration &+= 1
        let generation = logLoadGeneration
        isLoadingLog = true
        Task {
            // 无论从哪条路径退出，只要仍是最新一次加载就复位标记，
            // 避免自动刷新被永久禁用。
            defer {
                if generation == logLoadGeneration {
                    isLoadingLog = false
                }
            }
            do {
                // 1. 解析修订并优先在当前日志中直接选中，保持现有日志范围。
                let resolvedCommits = try await gitService.readCommits(
                    at: URL(fileURLWithPath: repository.path),
                    reference: trimmed,
                    path: nil,
                    maxCount: 1
                )
                guard generation == logLoadGeneration,
                      selectedRepositoryID == repository.id else {
                    return
                }
                guard let commit = resolvedCommits.first else {
                    errorMessage = "未找到 \(trimmed)。"
                    return
                }
                if details?.commits.contains(where: { $0.id == commit.id }) == true {
                    selectedCommitID = commit.id
                    successMessage = "已定位到 \(commit.shortHash)。"
                    return
                }

                // 2. 当前日志不含该提交时，加载以该修订为起点的完整历史，
                //    并把它记录为日志范围，让后续自动刷新保持这一视图。
                let commits = try await gitService.readCommits(
                    at: URL(fileURLWithPath: repository.path),
                    reference: trimmed,
                    path: nil,
                    maxCount: 500
                )
                guard generation == logLoadGeneration,
                      selectedRepositoryID == repository.id else {
                    return
                }
                logReferenceFilter = trimmed
                replaceCommits(commits, generation: generation)
                selectedCommitID = commit.id
                successMessage = "已定位到 \(commit.shortHash)。"
            } catch {
                guard generation == logLoadGeneration,
                      selectedRepositoryID == repository.id else {
                    return
                }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 将日志定位到指定分支的 Head，同时尽量保留当前日志范围。
    ///
    /// - Parameter branch: 需要定位的本地或远程分支。
    /// - Returns: 无返回值。
    func navigateLogToBranchHead(_ branch: GitBranch) {
        guard let repository = selectedRepository else {
            return
        }
        activeTab = .log
        // 参与日志加载代数，避免与其他日志读取互相覆盖结果。
        logLoadGeneration &+= 1
        let generation = logLoadGeneration
        isLoadingLog = true
        Task {
            // 所有退出路径统一复位加载标记，且不干扰更新的日志加载。
            defer {
                if generation == logLoadGeneration {
                    isLoadingLog = false
                }
            }
            do {
                // 1. 读取真实分支 Head，并优先在当前日志数据中选中它。
                let headCommits = try await gitService.readCommits(
                    at: URL(fileURLWithPath: repository.path),
                    reference: branch.name,
                    path: nil,
                    maxCount: 1
                )
                guard generation == logLoadGeneration,
                      selectedRepositoryID == repository.id,
                      let headCommit = headCommits.first else {
                    return
                }
                if details?.commits.contains(where: { $0.id == headCommit.id }) == true {
                    selectedCommitID = headCommit.id
                    return
                }

                // 2. 当前日志不含该 Head 时，读取该分支历史并选中首条真实提交。
                let branchCommits = try await gitService.readCommits(
                    at: URL(fileURLWithPath: repository.path),
                    reference: branch.name,
                    path: nil,
                    maxCount: 500
                )
                guard generation == logLoadGeneration,
                      selectedRepositoryID == repository.id else {
                    return
                }
                logReferenceFilter = branch.name
                replaceCommits(branchCommits, generation: generation)
                selectedCommitID = headCommit.id
            } catch {
                guard generation == logLoadGeneration,
                      selectedRepositoryID == repository.id else {
                    return
                }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 以当前分支和所选分支的对称差异展示比较日志。
    ///
    /// - Parameter branch: 需要与 HEAD 比较的分支。
    /// - Returns: 无返回值。
    func compareWithCurrent(_ branch: GitBranch) {
        guard !branch.isCurrent else {
            return
        }
        setLogReferenceFilter("HEAD...\(branch.name)")
    }

    /// 刷新当前仓库详情与概要。
    ///
    /// - Returns: 无返回值。
    func refreshSelectedRepository() {
        guard let repository = selectedRepository else {
            return
        }
        Task {
            await refresh(repository: repository)
        }
    }

    /// 应用重新回到前台时刷新当前仓库的真实状态。
    ///
    /// - Returns: 无返回值；命令或扫描进行中不会启动并发刷新。
    func refreshAfterApplicationActivation() {
        // “今天/最近 7 天”等日期筛选基于计算时刻的截止时间；
        // 应用重新激活（可能已跨天）时刷新一次，避免筛选结果悄悄过期。
        if logDateFilter != .all {
            recomputeFilteredCommits()
        }
        guard let repository = selectedRepository,
              !isRunningCommand,
              !isScanning,
              !isLoadingDetails,
              !isLoadingLog else {
            return
        }
        externalRefreshTask?.cancel()
        repositoryEventRetryTask?.cancel()
        repositoryEventRetryTask = nil
        pendingRepositoryFileEventID = nil
        externalRefreshTask = Task {
            await refresh(repository: repository)
        }
    }

    /// 执行 Fetch。
    ///
    /// - Returns: 无返回值。
    func fetchSelectedRepository() {
        runAndRefresh(arguments: ["fetch", "--all", "--prune"])
    }

    /// 使用 rebase 拉取当前分支，避免自动产生合并提交。
    ///
    /// - Returns: 无返回值。
    func pullSelectedRepository() {
        guard selectedRepository?.isDetached == false else {
            errorMessage = "当前处于 Detached HEAD，请先创建或切换到本地分支后再拉取。"
            return
        }
        runAndRefresh(arguments: ["pull", "--rebase", "--autostash"])
    }

    /// 推送当前分支；没有上游时使用仓库中明确可判断的首选远程。
    ///
    /// - Returns: 无返回值。
    func pushSelectedRepository() {
        guard let repository = selectedRepository else {
            return
        }
        guard !repository.isDetached else {
            errorMessage = "当前处于 Detached HEAD，请先创建或切换到本地分支后再推送。"
            return
        }
        guard let arguments = currentPushArguments(for: repository) else {
            return
        }
        runAndRefresh(arguments: arguments)
    }

    /// 切换到指定本地分支。
    ///
    /// - Parameter branch: 目标本地分支。
    /// - Returns: 无返回值。
    func checkout(branch: GitBranch) {
        guard !branch.isRemote, !branch.isCurrent else {
            return
        }
        runAndRefresh(arguments: ["switch", branch.name])
    }

    /// 签出指定本地分支，并将其变基到操作前的当前分支。
    ///
    /// - Parameter branch: 需要签出并变基的本地分支。
    /// - Returns: 无返回值。
    func checkoutAndRebase(branch: GitBranch) {
        guard !branch.isRemote,
              !branch.isCurrent,
              let repository = selectedRepository else {
            return
        }
        // Detached HEAD 时 currentBranch 不是有效分支名，无法作为变基目标。
        guard !repository.isDetached else {
            errorMessage = "当前处于 Detached HEAD，无法确定变基目标，请先切换到本地分支。"
            return
        }
        runSequenceAndRefresh(
            argumentsSequence: [
                ["switch", branch.name],
                ["rebase", repository.currentBranch]
            ]
        )
    }

    /// 签出指定本地分支，并从其上游拉取最新提交。
    ///
    /// - Parameter branch: 需要签出并更新的本地分支。
    /// - Returns: 无返回值。
    func checkoutAndUpdate(branch: GitBranch) {
        guard !branch.isRemote, !branch.isCurrent else {
            return
        }
        runSequenceAndRefresh(
            argumentsSequence: [
                ["switch", branch.name],
                ["pull", "--rebase", "--autostash"]
            ]
        )
    }

    /// 基于指定分支或当前 HEAD 新建并切换分支。
    ///
    /// - Parameters:
    ///   - name: 新分支名称。
    ///   - branch: 可选的起始分支；为空时使用当前 HEAD。
    /// - Returns: 无返回值。
    func createBranch(name: String, from branch: GitBranch? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "分支名称不能为空。"
            return
        }
        var arguments = ["switch", "-c", trimmed]
        if let branch {
            arguments.append(branch.name)
        }
        runAndRefresh(arguments: arguments)
    }

    /// 重命名指定本地分支。
    ///
    /// - Parameters:
    ///   - branch: 需要重命名的本地分支。
    ///   - name: 新分支名称。
    /// - Returns: 无返回值。
    func rename(branch: GitBranch, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isRemote, !trimmed.isEmpty, trimmed != branch.name else {
            return
        }
        let arguments = branch.isCurrent
            ? ["branch", "-m", trimmed]
            : ["branch", "-m", branch.name, trimmed]
        runAndRefresh(arguments: arguments)
    }

    /// 将指定分支合并到当前分支。
    ///
    /// - Parameter branch: 需要合并的本地或远程分支。
    /// - Returns: 无返回值。
    func merge(branch: GitBranch) {
        guard !branch.isCurrent else {
            return
        }
        runAndRefresh(arguments: ["merge", "--no-edit", branch.name])
    }

    /// 中止当前仓库尚未结束的 Git 操作。
    ///
    /// - Returns: 无返回值；没有进行中操作时显示真实状态错误。
    func abortCurrentRepositoryOperation() {
        guard let operationState = selectedRepository?.operationState else {
            errorMessage = "当前仓库没有可中止的 Git 操作。"
            return
        }
        let arguments: [String]
        switch operationState {
        case .merge:
            arguments = ["merge", "--abort"]
        case .rebase:
            arguments = ["rebase", "--abort"]
        case .cherryPick:
            arguments = ["cherry-pick", "--abort"]
        case .revert:
            arguments = ["revert", "--abort"]
        }
        runAndRefresh(arguments: arguments)
    }

    /// 将当前分支变基到指定分支。
    ///
    /// - Parameter branch: 变基目标分支。
    /// - Returns: 无返回值。
    func rebase(onto branch: GitBranch) {
        guard !branch.isCurrent else {
            return
        }
        runAndRefresh(arguments: ["rebase", branch.name])
    }

    /// 使用指定本地分支的上游引用更新该分支。
    ///
    /// - Parameter branch: 需要更新的本地分支。
    /// - Returns: 无返回值。
    func update(branch: GitBranch) {
        guard !branch.isRemote else {
            return
        }
        if branch.isCurrent {
            pullSelectedRepository()
            return
        }
        guard let upstream = branch.upstream,
              let parts = remoteParts(reference: upstream) else {
            errorMessage = "\(branch.name) 未设置上游分支。"
            return
        }
        runAndRefresh(
            arguments: [
                "fetch",
                parts.remote,
                "\(parts.branch):\(branch.name)"
            ]
        )
    }

    /// 推送指定本地分支。
    ///
    /// - Parameter branch: 需要推送的本地分支。
    /// - Returns: 无返回值。
    func push(branch: GitBranch) {
        guard !branch.isRemote, let repository = selectedRepository else {
            return
        }
        if branch.isCurrent {
            pushSelectedRepository()
            return
        }
        guard let arguments = pushArguments(for: branch, repository: repository) else {
            return
        }
        runAndRefresh(arguments: arguments)
    }

    /// 获取指定本地分支对应的上游远程引用。
    ///
    /// - Parameter branch: 已配置上游的本地分支。
    /// - Returns: 无返回值。
    func fetchUpstream(for branch: GitBranch) {
        guard !branch.isRemote,
              let upstream = branch.upstream,
              let parts = remoteParts(reference: upstream) else {
            errorMessage = "\(branch.name) 未设置上游分支。"
            return
        }
        runAndRefresh(arguments: ["fetch", parts.remote, parts.branch])
    }

    /// 在日志页比较本地分支与其上游分支。
    ///
    /// - Parameter branch: 已配置上游的本地分支。
    /// - Returns: 无返回值。
    func compareWithUpstream(_ branch: GitBranch) {
        guard !branch.isRemote, let upstream = branch.upstream else {
            return
        }
        activeTab = .log
        setLogReferenceFilter("\(branch.name)...\(upstream)")
    }

    /// 读取指定分支与当前工作树之间的统一 Diff。
    ///
    /// - Parameter branch: 需要与工作树比较的本地分支。
    /// - Returns: 无返回值；加载状态与结果写入 `branchComparison`。
    func compareWithWorkingTree(_ branch: GitBranch) {
        guard !branch.isRemote, let repository = selectedRepository else {
            return
        }
        // 1. 立即打开只读结果窗口，并展示真实加载状态。
        let comparisonID = "\(repository.id)|\(branch.id)"
        let title = "\(branch.name) 与工作树的差异"
        branchComparison = GitBranchComparison(
            id: comparisonID,
            title: title,
            content: "正在读取 Diff…",
            isLoading: true
        )
        Task {
            do {
                // 2. 使用 Git 生成分支提交与当前索引、工作树的完整差异。
                let result = try await gitService.runLimitedOutput(
                    arguments: [
                        "diff",
                        "--no-ext-diff",
                        "--no-color",
                        branch.name,
                        "--"
                    ],
                    at: URL(fileURLWithPath: repository.path),
                    maximumOutputBytes: 2_000_000
                )
                guard result.exitCode == 0 else {
                    throw GitLiteError.commandFailed(
                        command: result.command,
                        message: result.standardError.isEmpty
                            ? "退出码 \(result.exitCode)"
                            : result.standardError
                    )
                }
                guard selectedRepositoryID == repository.id else {
                    return
                }
                // 3. 仅展示 Git 的真实有界输出；服务层在进程运行期间持续排空管道，
                //    超过 2 MB 的部分不会进入内存。
                let content = result.standardOutput
                branchComparison = GitBranchComparison(
                    id: comparisonID,
                    title: title,
                    content: content.isEmpty ? "没有差异。" : content,
                    isLoading: false
                )
            } catch {
                // 4. 保留错误语义，不使用演示结果兜底。
                branchComparison = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 关闭分支与工作树的 Diff 结果窗口。
    ///
    /// - Returns: 无返回值。
    func dismissBranchComparison() {
        branchComparison = nil
    }

    /// 从指定分支创建新的 Git 工作树。
    ///
    /// - Parameters:
    ///   - branch: 工作树的起始分支。
    ///   - path: 新工作树的绝对目录。
    ///   - newBranchName: 可选的新分支名；为空时直接检出起始分支。
    /// - Returns: 无返回值。
    func createWorktree(
        from branch: GitBranch,
        path: String,
        newBranchName: String?
    ) {
        let normalizedPath = NSString(
            string: path.trimmingCharacters(in: .whitespacesAndNewlines)
        ).expandingTildeInPath
        guard !branch.isRemote, !normalizedPath.isEmpty else {
            errorMessage = "请选择工作树目录。"
            return
        }
        guard normalizedPath.hasPrefix("/") else {
            errorMessage = "工作树目录必须是绝对路径。"
            return
        }
        var arguments = ["worktree", "add"]
        if let newBranchName {
            let normalizedBranchName = newBranchName.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if !normalizedBranchName.isEmpty {
                arguments += ["-b", normalizedBranchName]
            }
        }
        arguments += [normalizedPath, branch.name]
        runAndRefresh(arguments: arguments)
    }

    /// 将远程分支检出为同名本地跟踪分支。
    ///
    /// - Parameter branch: 需要检出的远程分支。
    /// - Returns: 无返回值。
    func checkoutTracking(branch: GitBranch) {
        guard branch.isRemote, let parts = remoteParts(for: branch) else {
            return
        }
        runAndRefresh(
            arguments: ["switch", "--track", "-c", parts.branch, branch.name]
        )
    }

    /// 获取指定远程分支的最新引用。
    ///
    /// - Parameter branch: 需要获取的远程分支。
    /// - Returns: 无返回值。
    func fetch(branch: GitBranch) {
        guard branch.isRemote, let parts = remoteParts(for: branch) else {
            return
        }
        runAndRefresh(arguments: ["fetch", parts.remote, parts.branch])
    }

    /// 删除指定远程分支。
    ///
    /// - Parameter branch: 需要删除的远程分支。
    /// - Returns: 无返回值。
    func deleteRemote(branch: GitBranch) {
        guard branch.isRemote, let parts = remoteParts(for: branch) else {
            return
        }
        runAndRefresh(
            arguments: ["push", parts.remote, "--delete", parts.branch]
        ) { [weak self] in
            self?.clearDeletedBranchSelection(branch)
        }
    }

    /// 删除指定本地分支。
    ///
    /// - Parameter branch: 要删除的本地分支。
    /// - Returns: 无返回值。
    func delete(branch: GitBranch) {
        guard !branch.isRemote, !branch.isCurrent else {
            return
        }
        runAndRefresh(arguments: ["branch", "-d", branch.name]) { [weak self] in
            self?.clearDeletedBranchSelection(branch)
        }
    }

    /// 从指定提交创建并切换到新分支。
    ///
    /// - Parameters:
    ///   - name: 新分支名称。
    ///   - commit: 分支起点提交。
    /// - Returns: 无返回值。
    func createBranch(name: String, at commit: GitCommit) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "分支名称不能为空。"
            return
        }
        runAndRefresh(arguments: ["switch", "-c", trimmed, commit.id])
    }

    /// 在指定提交创建标签。
    ///
    /// - Parameters:
    ///   - name: 标签名称。
    ///   - commit: 标签指向的提交。
    /// - Returns: 无返回值。
    func createTag(name: String, at commit: GitCommit) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "标签名称不能为空。"
            return
        }
        runAndRefresh(arguments: ["tag", trimmed, commit.id])
    }

    /// 以分离 HEAD 方式检出指定提交。
    ///
    /// - Parameter commit: 需要检出的提交。
    /// - Returns: 无返回值。
    func checkout(commit: GitCommit) {
        runAndRefresh(arguments: ["switch", "--detach", commit.id])
    }

    /// 将指定提交遴选到当前分支。
    ///
    /// - Parameter commit: 需要 cherry-pick 的提交。
    /// - Returns: 无返回值。
    func cherryPick(commit: GitCommit) {
        runAndRefresh(arguments: ["cherry-pick", commit.id])
    }

    /// 通过新提交还原指定提交。
    ///
    /// - Parameter commit: 需要 revert 的提交。
    /// - Returns: 无返回值。
    func revert(commit: GitCommit) {
        runAndRefresh(arguments: ["revert", "--no-edit", commit.id])
    }

    /// 选择变更文件并加载指定范围的 Diff。
    ///
    /// - Parameters:
    ///   - change: 用户选择的文件变更。
    ///   - scope: 可选 Diff 范围；为空时按文件状态自动选择。
    /// - Returns: 无返回值。
    func selectChange(
        _ change: WorkingTreeChange,
        scope: ChangeDiffScope? = nil
    ) {
        // 没有选中仓库时不改写选择状态，避免“正在读取”占位符永久停留。
        guard let repository = selectedRepository else {
            return
        }
        let nextScope = scope
            ?? (change.hasStagedChanges && !change.hasUnstagedChanges ? .staged : .unstaged)
        selectedChangeID = change.id
        selectedChangeDiffScope = nextScope
        selectedDiff = Self.diffLoadingPlaceholder
        let repositoryID = repository.id
        let changeID = change.id
        diffTask?.cancel()
        diffTask = Task {
            do {
                let diff = try await gitService.readDiff(
                    for: change,
                    scope: nextScope,
                    at: URL(fileURLWithPath: repository.path)
                )
                guard !Task.isCancelled,
                      selectedRepositoryID == repositoryID,
                      selectedChangeID == changeID,
                      selectedChangeDiffScope == nextScope else {
                    return
                }
                selectedDiff = diff
            } catch {
                guard !Task.isCancelled,
                      selectedRepositoryID == repositoryID,
                      selectedChangeID == changeID,
                      selectedChangeDiffScope == nextScope else {
                    return
                }
                selectedDiff = ""
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 暂存指定文件。
    ///
    /// - Parameter change: 要加入暂存区的文件。
    /// - Returns: 无返回值。
    func stage(_ change: WorkingTreeChange) {
        stage([change])
    }

    /// 暂存一组文件，忽略文件会使用 Git 的强制加入参数。
    ///
    /// - Parameter changes: 要加入暂存区的文件集合。
    /// - Returns: 无返回值。
    func stage(_ changes: [WorkingTreeChange]) {
        let regularPaths = changes.filter { !$0.isIgnored }.map(\.path)
        let ignoredPaths = changes.filter(\.isIgnored).map(\.path)
        var sequence: [[String]] = []
        if !regularPaths.isEmpty {
            sequence.append(["add", "--"] + regularPaths)
        }
        if !ignoredPaths.isEmpty {
            sequence.append(["add", "-f", "--"] + ignoredPaths)
        }
        runSequenceAndRefresh(argumentsSequence: sequence)
    }

    /// 从暂存区移除指定文件。
    ///
    /// - Parameter change: 要取消暂存的文件。
    /// - Returns: 无返回值。
    func unstage(_ change: WorkingTreeChange) {
        unstage([change])
    }

    /// 从暂存区移除一组文件。
    ///
    /// - Parameter changes: 需要取消暂存的文件集合。
    /// - Returns: 无返回值。
    func unstage(_ changes: [WorkingTreeChange]) {
        let paths = changes.filter(\.hasStagedChanges).map(\.path)
        guard !paths.isEmpty, let repository = selectedRepository else {
            return
        }
        let arguments = repository.hasCommits
            ? ["restore", "--staged", "--"] + paths
            : ["reset", "--"] + paths
        runAndRefresh(arguments: arguments)
    }

    /// 放弃指定文件在目标区域中的修改。
    ///
    /// - Parameters:
    ///   - change: 已由界面确认的文件变更。
    ///   - scope: 用户执行撤销时选中的暂存区或工作区。
    /// - Returns: 无返回值。
    func discard(_ change: WorkingTreeChange, scope: ChangeDiffScope) {
        // 1. 冲突状态不自动选边，避免撤销时覆盖用户的合并结果。
        guard !change.isConflicted else {
            // 冲突文件直接 restore 会报晦涩的 “needs merge” 错误；
            // 选边覆盖又可能悄悄丢掉用户已完成的合并工作，改为明确提示。
            errorMessage = "\(change.path) 处于合并冲突状态，请先解决冲突或使用 merge --abort 放弃合并。"
            return
        }
        // 2. 按未跟踪、忽略、暂存和未暂存四类状态生成精确命令。
        let arguments: [String]
        if change.isIgnored {
            guard scope == .unstaged else {
                errorMessage = "\(change.path) 不在暂存区，无法撤销暂存修改。"
                return
            }
            // 忽略文件不在索引中，restore 会失败；必须用 clean -x 才能删除。
            arguments = ["clean", "-f", "-d", "-x", "--", change.path]
        } else if change.isUntracked {
            guard scope == .unstaged else {
                errorMessage = "\(change.path) 不在暂存区，无法撤销暂存修改。"
                return
            }
            // -d 允许清理未跟踪的目录。
            arguments = ["clean", "-f", "-d", "--", change.path]
        } else if scope == .staged {
            guard change.hasStagedChanges, let repository = selectedRepository else {
                errorMessage = "\(change.path) 没有可撤销的暂存修改。"
                return
            }
            if repository.hasCommits {
                // 3. 已暂存修改以 HEAD 为唯一恢复源，确保索引与工作区一致。
                // 同时恢复索引和工作区；重命名必须把原路径一起恢复。
                var paths = [change.path]
                if let originalPath = change.originalPath, originalPath != change.path {
                    paths.append(originalPath)
                }
                arguments = ["restore", "--source=HEAD", "--staged", "--worktree", "--"] + paths
            } else {
                // 初始提交前没有 HEAD，已暂存内容只能从索引和工作区一并移除。
                arguments = ["rm", "-r", "-f", "--", change.path]
            }
        } else {
            guard change.hasUnstagedChanges else {
                errorMessage = "\(change.path) 没有可撤销的工作区修改。"
                return
            }
            arguments = ["restore", "--worktree", "--", change.path]
        }
        // 4. 仅执行通过状态校验的真实 Git 命令，并在完成后刷新界面。
        runAndRefresh(arguments: arguments)
    }

    /// 暂存全部变更。
    ///
    /// - Returns: 无返回值。
    func stageAll() {
        runAndRefresh(arguments: ["add", "-A"])
    }

    /// 使用 Git stash 搁置当前仓库的已跟踪和未跟踪变更。
    ///
    /// - Returns: 无返回值。
    func stashAllChanges() {
        runAndRefresh(
            arguments: ["stash", "push", "--include-untracked", "-m", "GitLite 搁置"]
        )
    }

    /// 切换是否在 IDEA 变更树中显示忽略文件。
    ///
    /// - Parameter isVisible: 是否显示忽略文件。
    /// - Returns: 无返回值；会重新读取当前仓库状态。
    func setShowIgnoredChanges(_ isVisible: Bool) {
        guard showIgnoredChanges != isVisible, let repository = selectedRepository else {
            return
        }
        showIgnoredChanges = isVisible
        Task {
            await refresh(repository: repository)
        }
    }

    /// 提交已暂存变更，并可选择修正提交或随后推送。
    ///
    /// - Parameters:
    ///   - amend: 是否修正上一次提交。
    ///   - pushAfter: 提交成功后是否立即推送当前分支。
    /// - Returns: 无返回值；成功后清空提交信息。
    func commitStagedChanges(
        amend: Bool = false,
        pushAfter: Bool = false
    ) {
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || amend else {
            errorMessage = "请输入提交信息。"
            return
        }
        var commitArguments = ["commit"]
        if amend {
            commitArguments.append("--amend")
        }
        if message.isEmpty {
            commitArguments.append("--no-edit")
        } else {
            commitArguments += ["-m", message]
        }
        guard pushAfter, let repository = selectedRepository else {
            runAndRefresh(arguments: commitArguments) { [weak self] in
                self?.commitMessage = ""
            }
            return
        }
        guard !repository.isDetached else {
            errorMessage = "Detached HEAD 可以提交，但不能直接“提交并推送”；请先创建本地分支。"
            return
        }
        guard var pushArguments = currentPushArguments(for: repository) else {
            return
        }
        if amend {
            // 修正提交会改写已推送的历史，使用带保护的安全强推。
            pushArguments.insert("--force-with-lease", at: 1)
        }
        runSequenceAndRefresh(
            argumentsSequence: [commitArguments, pushArguments],
            stepCompletion: { [weak self] index, _ in
                if index == 0 {
                    self?.commitMessage = ""
                }
            }
        ) { [weak self] in
            self?.commitMessage = ""
        }
    }

    /// 执行底部终端输入的 Git 子命令。
    ///
    /// - Returns: 无返回值；命令、输出和退出码会写入终端历史。
    func runTerminalInput() {
        let input = terminalInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            return
        }
        guard !isRunningCommand else {
            return
        }
        do {
            let arguments = try gitService.parseCommandInput(input)
            terminalInput = ""
            runAndRefresh(arguments: arguments)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 清空已完成的终端命令历史。
    ///
    /// - Returns: 无返回值；命令执行期间不会清除正在更新的记录。
    func clearTerminalHistory() {
        guard !isRunningCommand else {
            return
        }
        terminalEntries.removeAll()
    }

    /// 终止当前正在执行的 Git 命令或命令序列。
    ///
    /// - Returns: 无返回值；进程取消完成后会刷新真实仓库状态。
    func cancelRunningCommand() {
        guard isRunningCommand else {
            return
        }
        commandTask?.cancel()
    }

    /// 在窗口关闭或应用退出前停止监听、后台读取和 Git 子进程。
    ///
    /// - Returns: 无返回值；所有任务均通过取消机制结束，不修改仓库内容。
    func prepareForTermination() {
        // 1. 标记进入退出阶段，阻止扫描完成后重新启动文件监听。
        isTerminated = true

        // 2. 先停止会继续产生刷新请求的文件监听。
        repositoryWatcher?.stop()
        repositoryWatcher = nil

        // 3. 取消仍可能访问仓库或网络的任务。
        commandTask?.cancel()
        detailsTask?.cancel()
        diffTask?.cancel()
        externalRefreshTask?.cancel()
        repositoryEventRetryTask?.cancel()
        repositoryEventRetryTask = nil
        pendingRepositoryFileEventID = nil

        // 4. 取消只负责界面提示的延迟任务。
        errorNoticeDismissalTask?.cancel()
        successNoticeDismissalTask?.cancel()
        terminalFlushTask?.cancel()

        // 5. 使已发出的异步刷新与扫描结果失效。
        refreshGeneration &+= 1
        logLoadGeneration &+= 1
        detailsLoadGeneration &+= 1
        workspaceLoadGeneration &+= 1
    }

    /// 清除当前提示。
    ///
    /// - Returns: 无返回值。
    func dismissNotices() {
        errorMessage = nil
        successMessage = nil
    }

    /// 在用户展开错误详情时暂停自动隐藏，收起后重新计时。
    ///
    /// - Parameter isInspecting: 用户当前是否正在查看完整错误。
    /// - Returns: 无返回值。
    func setErrorNoticeInspection(_ isInspecting: Bool) {
        if isInspecting {
            errorNoticeDismissalTask?.cancel()
        } else {
            scheduleErrorNoticeDismissal(for: errorMessage)
        }
    }

    /// 为最新错误提示安排六秒后的自动隐藏。
    ///
    /// - Parameter message: 当前错误提示；为空时仅取消之前的隐藏任务。
    /// - Returns: 无返回值。
    private func scheduleErrorNoticeDismissal(for message: String?) {
        errorNoticeDismissalTask?.cancel()
        guard let message else {
            errorNoticeDismissalTask = nil
            return
        }
        errorNoticeDismissalTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(6))
            } catch {
                return
            }
            guard let self, self.errorMessage == message else {
                return
            }
            self.errorMessage = nil
        }
    }

    /// 为最新成功提示安排三秒后的自动隐藏。
    ///
    /// - Parameter message: 当前成功提示；为空时仅取消之前的隐藏任务。
    /// - Returns: 无返回值。
    private func scheduleSuccessNoticeDismissal(for message: String?) {
        successNoticeDismissalTask?.cancel()
        guard let message else {
            successNoticeDismissalTask = nil
            return
        }
        successNoticeDismissalTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            guard let self, self.successMessage == message else {
                return
            }
            self.successMessage = nil
        }
    }

    /// 生成提交搜索使用的统一文本。
    ///
    /// - Parameter commit: 需要参与搜索的提交。
    /// - Returns: 主题、作者、哈希和引用装饰拼接后的文本。
    private func commitSearchContent(for commit: GitCommit) -> String {
        [
            commit.subject,
            commit.author,
            commit.id,
            commit.shortHash,
            commit.decorations.joined(separator: " ")
        ].joined(separator: "\n")
    }

    /// 生成仓库内唯一的分支收藏键。
    ///
    /// - Parameters:
    ///   - repository: 分支所属仓库。
    ///   - branch: 需要生成收藏键的分支。
    /// - Returns: 可持久化的仓库与分支组合键。
    private func branchFavoriteKey(
        repository: RepositorySummary,
        branch: GitBranch
    ) -> String {
        "\(repository.id)|\(branch.id)"
    }

    /// 重置 IDEA 日志的范围与内容筛选。
    ///
    /// - Returns: 无返回值。
    private func resetLogFilters() {
        logLoadGeneration &+= 1
        isLoadingLog = false
        logReferenceFilter = nil
        logAuthorFilter = nil
        logDateFilter = .all
        logPathFilter = ""
        commitSearch = ""
        selectedBranchID = nil
        selectedCommitID = nil
    }

    /// 读取当前引用和路径范围内的日志。
    ///
    /// - Parameter repository: 日志所属仓库。
    /// - Returns: 无返回值；结果写入当前详情。
    private func loadScopedLog(for repository: RepositorySummary) async {
        logLoadGeneration &+= 1
        let generation = logLoadGeneration
        let reference = logReferenceFilter
        let path = logPathFilter
        isLoadingLog = true
        // 任何提前返回路径都必须复位加载标记，否则自动刷新会被永久禁用。
        defer {
            if generation == logLoadGeneration {
                isLoadingLog = false
            }
        }
        do {
            let commits = try await gitService.readCommits(
                at: URL(fileURLWithPath: repository.path),
                reference: reference,
                path: path.isEmpty ? nil : path,
                maxCount: 500
            )
            guard generation == logLoadGeneration,
                  selectedRepositoryID == repository.id,
                  logReferenceFilter == reference,
                  logPathFilter == path else {
                return
            }
            replaceCommits(commits, generation: generation)
            if let selectedCommitID,
               commits.contains(where: { $0.id == selectedCommitID }) {
                self.selectedCommitID = selectedCommitID
            } else {
                selectedCommitID = nil
            }
        } catch where generation == logLoadGeneration {
            errorMessage = error.localizedDescription
        } catch {
            return
        }
    }

    /// 在保留分支、标签和工作区变更的前提下替换日志记录，并重算 HEAD 可达集合。
    ///
    /// - Parameters:
    ///   - commits: 新的日志提交列表。
    ///   - generation: 调用方持有的日志加载代数，用于丢弃过期结果。
    /// - Returns: 无返回值。
    private func replaceCommits(
        _ commits: [GitCommit],
        generation: Int
    ) {
        // HEAD 可达集合只随 HEAD 移动变化，与展示哪些提交无关；
        // HEAD 移动的场景（提交、切分支等）都会触发详情重载并重算该集合，
        // 因此这里直接沿用现有集合，避免每次日志替换都额外执行 rev-list。
        guard generation == logLoadGeneration, let details else {
            return
        }
        self.details = RepositoryDetails(
            localBranches: details.localBranches,
            remoteBranches: details.remoteBranches,
            myBranchIDs: details.myBranchIDs,
            tags: details.tags,
            commits: commits,
            headReachableCommitIDs: details.headReachableCommitIDs,
            changes: details.changes,
            authorName: details.authorName,
            authorEmail: details.authorEmail
        )
    }

    /// 过滤分支列表。
    ///
    /// - Parameter branches: 原始分支列表。
    /// - Returns: 匹配当前搜索词的分支。
    private func filterBranches(_ branches: [GitBranch]) -> [GitBranch] {
        guard !branchSearch.isEmpty else {
            return branches
        }
        return branches.filter {
            $0.name.localizedCaseInsensitiveContains(branchSearch)
                || ($0.upstream?.localizedCaseInsensitiveContains(branchSearch) ?? false)
        }
    }

    /// 删除分支成功后清理指向该分支的选择和日志范围。
    ///
    /// - Parameter branch: 已被 Git 成功删除的本地或远程分支。
    /// - Returns: 无返回值；后续刷新会选择真实存在的当前分支。
    private func clearDeletedBranchSelection(_ branch: GitBranch) {
        // 1. 清除已经失效的分支选择，让刷新流程选择当前本地分支。
        if selectedBranchID == branch.id {
            selectedBranchID = nil
        }

        // 2. 仅在日志范围真实引用被删分支时移除筛选，保留其他手动范围。
        guard let logReferenceFilter else {
            return
        }
        let comparedReferences = logReferenceFilter.components(separatedBy: "...")
        if comparedReferences.contains(branch.name) {
            self.logReferenceFilter = nil
            selectedCommitID = nil
        }
    }

    /// 生成当前分支的安全推送参数。
    ///
    /// - Parameter repository: 当前所选仓库概要。
    /// - Returns: 已有上游时返回普通推送；首次推送无法唯一确定远程时返回空并提示用户。
    private func currentPushArguments(
        for repository: RepositorySummary
    ) -> [String]? {
        if repository.upstream != nil {
            return ["push"]
        }
        guard let remote = repository.preferredPushRemote else {
            errorMessage = repository.remoteNames.isEmpty
                ? "当前仓库没有可用远程，请先通过 Git 配置远程。"
                : "当前仓库有多个远程且没有 origin，请先在终端明确执行 git push -u <远程> <分支>。"
            return nil
        }
        return ["push", "-u", remote, repository.currentBranch]
    }

    /// 生成指定非当前本地分支的安全推送参数。
    ///
    /// - Parameters:
    ///   - branch: 需要推送的本地分支。
    ///   - repository: 分支所属仓库概要。
    /// - Returns: 优先遵循该分支上游；首次推送无法唯一确定远程时返回空并提示用户。
    private func pushArguments(
        for branch: GitBranch,
        repository: RepositorySummary
    ) -> [String]? {
        if let upstream = branch.upstream {
            guard let parts = remoteParts(reference: upstream) else {
                return nil
            }
            return [
                "push",
                parts.remote,
                "\(branch.name):\(parts.branch)"
            ]
        }
        guard let remote = repository.preferredPushRemote else {
            errorMessage = repository.remoteNames.isEmpty
                ? "当前仓库没有可用远程，请先通过 Git 配置远程。"
                : "\(branch.name) 没有上游，且仓库存在多个候选远程，请在终端明确指定远程。"
            return nil
        }
        return ["push", "-u", remote, "\(branch.name):\(branch.name)"]
    }

    /// 拆分远程分支的远程名与分支名。
    ///
    /// - Parameter branch: 名称格式为 `remote/branch` 的远程分支。
    /// - Returns: 可用于 Git 参数的远程名和分支名；格式无效时返回空。
    private func remoteParts(for branch: GitBranch) -> (remote: String, branch: String)? {
        remoteParts(reference: branch.name)
    }

    /// 拆分远程引用中的远程名和分支名。
    ///
    /// - Parameter reference: 名称格式为 `remote/branch` 的远程引用。
    /// - Returns: 可用于 Git 参数的远程名和分支名；格式无效时返回空。
    private func remoteParts(
        reference: String
    ) -> (remote: String, branch: String)? {
        let parts = reference.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            errorMessage = "无法识别远程分支：\(reference)"
            return nil
        }
        return (parts[0], parts[1])
    }

    /// 读取指定仓库详情。
    ///
    /// - Parameter repository: 目标仓库概要。
    /// - Returns: 无返回值。
    private func loadDetails(for repository: RepositorySummary) async {
        // 后一次加载取代前一次，旧任务的结果与错误都不再落地。
        detailsLoadGeneration &+= 1
        let generation = detailsLoadGeneration
        isLoadingDetails = true
        details = nil
        selectedChangeID = nil
        selectedCommitID = nil
        selectedDiff = ""
        // 只要仍是最新一次加载，任何退出路径都复位加载标记。
        defer {
            if generation == detailsLoadGeneration {
                isLoadingDetails = false
            }
        }
        do {
            let loadedDetails = try await gitService.readDetails(
                at: URL(fileURLWithPath: repository.path),
                includeIgnored: showIgnoredChanges
            )
            guard !Task.isCancelled,
                  generation == detailsLoadGeneration,
                  selectedRepositoryID == repository.id else {
                return
            }
            details = loadedDetails
            selectedBranchID = loadedDetails.localBranches.first(where: \.isCurrent)?.id
            if let firstChange = loadedDetails.changes.first {
                selectChange(firstChange)
            }
        } catch {
            // 已取消或已被更新加载取代时，不再向界面写入过期错误。
            guard !Task.isCancelled,
                  generation == detailsLoadGeneration,
                  selectedRepositoryID == repository.id else {
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    /// 刷新仓库概要与详情。
    ///
    /// - Parameter repository: 需要刷新的仓库。
    /// - Returns: 无返回值。
    private func refresh(repository: RepositorySummary) async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        ignoreRepositoryEventsUntil = Date().addingTimeInterval(2)
        // 刷新自身会写入 .git（如 index），这些文件事件在刷新结束后才陆续到达；
        // 结束时再延长抑制窗口，避免耗时刷新形成自触发的循环。
        defer {
            if generation == refreshGeneration {
                extendRepositoryEventSuppression(by: 1)
            }
        }
        do {
            async let refreshedSummary = gitService.readSummary(
                at: URL(fileURLWithPath: repository.path)
            )
            async let refreshedDetails = gitService.readDetails(
                at: URL(fileURLWithPath: repository.path),
                includeIgnored: showIgnoredChanges
            )
            let (summary, loadedDetails) = try await (refreshedSummary, refreshedDetails)
            // 已被取消的刷新不再落地任何状态，也不再调度后续任务。
            guard !Task.isCancelled, generation == refreshGeneration else {
                return
            }
            if let index = repositories.firstIndex(where: { $0.id == repository.id }) {
                repositories[index] = summary
            }
            guard selectedRepositoryID == repository.id else {
                return
            }
            let hasScopedLog = logReferenceFilter != nil || !logPathFilter.isEmpty
            if hasScopedLog, let currentDetails = details {
                // 日志处于范围模式时保留当前提交列表，避免先闪现全量日志
                // 再被范围日志替换；分支、变更等其余详情立即更新。
                details = RepositoryDetails(
                    localBranches: loadedDetails.localBranches,
                    remoteBranches: loadedDetails.remoteBranches,
                    myBranchIDs: loadedDetails.myBranchIDs,
                    tags: loadedDetails.tags,
                    commits: currentDetails.commits,
                    headReachableCommitIDs: loadedDetails.headReachableCommitIDs,
                    changes: loadedDetails.changes,
                    authorName: loadedDetails.authorName,
                    authorEmail: loadedDetails.authorEmail
                )
            } else {
                details = loadedDetails
            }
            if selectedBranch == nil {
                selectedBranchID = loadedDetails.localBranches.first(where: \.isCurrent)?.id
            }
            if hasScopedLog {
                await loadScopedLog(for: repository)
                guard !Task.isCancelled, generation == refreshGeneration else {
                    return
                }
            } else if selectedCommitID != nil && selectedCommit == nil {
                selectedCommitID = nil
            }
            if let selectedChangeID,
               let currentChange = loadedDetails.changes.first(where: { $0.id == selectedChangeID }) {
                let preservedScope: ChangeDiffScope
                if selectedChangeDiffScope == .staged && currentChange.hasStagedChanges {
                    preservedScope = .staged
                } else if selectedChangeDiffScope == .unstaged && currentChange.hasUnstagedChanges {
                    preservedScope = .unstaged
                } else if currentChange.hasStagedChanges {
                    // 暂存后原工作区范围已经不存在，自动跟随同一文件到暂存区。
                    preservedScope = .staged
                } else {
                    preservedScope = .unstaged
                }
                if preservedScope == selectedChangeDiffScope {
                    // 选中文件与范围都未变化时静默重读 Diff，
                    // 避免每次文件事件都闪现“正在读取”占位符。
                    reloadSelectedDiffSilently(
                        for: currentChange,
                        scope: preservedScope,
                        repository: repository
                    )
                } else {
                    selectChange(currentChange, scope: preservedScope)
                }
            } else if let firstChange = loadedDetails.changes.first {
                selectChange(firstChange)
            } else {
                self.selectedChangeID = nil
                selectedDiff = ""
            }
        } catch where generation == refreshGeneration && !Task.isCancelled {
            errorMessage = error.localizedDescription
        } catch {
            return
        }
    }

    /// 把文件事件抑制窗口至少延长到指定秒数之后。
    ///
    /// - Parameter seconds: 从当前时刻起需要抑制的时长。
    /// - Returns: 无返回值；已有更晚的窗口时保持不变。
    private func extendRepositoryEventSuppression(by seconds: TimeInterval) {
        let until = Date().addingTimeInterval(seconds)
        if until > ignoreRepositoryEventsUntil {
            ignoreRepositoryEventsUntil = until
        }
    }

    /// 在不重置占位内容的情况下重新读取当前选中文件的 Diff。
    ///
    /// - Parameters:
    ///   - change: 仍处于选中状态的文件变更。
    ///   - scope: 需要读取的 Diff 范围。
    ///   - repository: 变更所属仓库。
    /// - Returns: 无返回值；仅在内容变化时发布，读取失败时保留现有内容。
    private func reloadSelectedDiffSilently(
        for change: WorkingTreeChange,
        scope: ChangeDiffScope,
        repository: RepositorySummary
    ) {
        let repositoryID = repository.id
        let changeID = change.id
        diffTask?.cancel()
        diffTask = Task {
            do {
                let diff = try await gitService.readDiff(
                    for: change,
                    scope: scope,
                    at: URL(fileURLWithPath: repository.path)
                )
                guard !Task.isCancelled,
                      selectedRepositoryID == repositoryID,
                      selectedChangeID == changeID,
                      selectedChangeDiffScope == scope else {
                    return
                }
                if diff != selectedDiff {
                    selectedDiff = diff
                }
            } catch {
                // 静默刷新失败时保留当前 Diff，不打断用户；
                // 但若现有内容还是加载占位符（上一次读取被取消），
                // 必须替换掉它，避免“正在读取”永久停留。
                guard !Task.isCancelled,
                      selectedRepositoryID == repositoryID,
                      selectedChangeID == changeID,
                      selectedDiff == Self.diffLoadingPlaceholder else {
                    return
                }
                selectedDiff = error.localizedDescription
            }
        }
    }

    /// 切换为监听指定仓库的递归文件变化。
    ///
    /// - Parameter repository: 需要自动刷新的仓库概要。
    /// - Returns: 无返回值；旧仓库监听会先被释放。
    private func startWatching(repository: RepositorySummary) {
        // 退出清理后不再重建监听，防止迟到的扫描结果复活文件监听。
        guard !isTerminated else {
            return
        }
        pendingRepositoryFileEventID = nil
        repositoryEventRetryTask?.cancel()
        repositoryEventRetryTask = nil
        repositoryWatcher?.stop()
        let repositoryID = repository.id
        let watcher = RepositoryFileWatcher(
            repositoryPath: repository.path
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleRepositoryFileEvent(repositoryID: repositoryID)
            }
        }
        repositoryWatcher = watcher
        watcher.start()
    }

    /// 合并外部文件事件并刷新仍处于选中状态的仓库。
    ///
    /// - Parameter repositoryID: 产生文件事件时所监听的仓库标识。
    /// - Returns: 无返回值；繁忙或抑制窗口内的事件会延后合并交付。
    private func handleRepositoryFileEvent(repositoryID: String) {
        guard !isTerminated,
              repositoryID == selectedRepositoryID,
              let repository = selectedRepository else {
            return
        }
        guard Date() >= ignoreRepositoryEventsUntil,
              !isRunningCommand,
              !isScanning,
              !isLoadingDetails,
              !isLoadingLog else {
            // 加载或抑制期间的事件不能直接丢弃；保留最后一个仓库标识，
            // 等当前操作结束或抑制窗口到期后补刷真实状态。
            pendingRepositoryFileEventID = repositoryID
            schedulePendingRepositoryFileEventRetry()
            return
        }
        pendingRepositoryFileEventID = nil
        repositoryEventRetryTask?.cancel()
        repositoryEventRetryTask = nil
        externalRefreshTask?.cancel()
        externalRefreshTask = Task {
            await refresh(repository: repository)
        }
    }

    /// 安排一次延迟重试，交付加载期间暂存的仓库文件事件。
    ///
    /// - Returns: 无返回值；同一时刻只保留一个重试任务。
    private func schedulePendingRepositoryFileEventRetry() {
        guard repositoryEventRetryTask == nil,
              pendingRepositoryFileEventID != nil,
              !isTerminated else {
            return
        }
        let delaySeconds = max(
            0.55,
            ignoreRepositoryEventsUntil.timeIntervalSinceNow
        )
        repositoryEventRetryTask = Task { [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(delaySeconds * 1_000_000_000)
                )
            } catch {
                return
            }
            guard let self else {
                return
            }
            self.repositoryEventRetryTask = nil
            guard let repositoryID = self.pendingRepositoryFileEventID else {
                return
            }
            self.handleRepositoryFileEvent(repositoryID: repositoryID)
        }
    }

    /// 执行 Git 操作并刷新仓库。
    ///
    /// - Parameters:
    ///   - arguments: Git 参数数组。
    ///   - completion: 成功后执行的可选主线程回调。
    /// - Returns: 无返回值。
    private func runAndRefresh(
        arguments: [String],
        completion: (() -> Void)? = nil
    ) {
        guard let repository = selectedRepository else {
            errorMessage = "请先选择仓库。"
            return
        }
        guard !isRunningCommand else {
            errorMessage = "已有 Git 命令正在执行，请稍候。"
            return
        }
        isRunningCommand = true
        errorMessage = nil
        successMessage = nil
        commandTask = Task {
            var operationError: String?
            do {
                let result = try await executeTrackedGitCommand(
                    arguments: arguments,
                    repository: repository
                )
                // 用户可能已切换仓库，成功回调与提示都只能修改命令所属仓库的界面。
                if selectedRepositoryID == repository.id {
                    completion?()
                    successMessage = "\(result.command) 执行完成。"
                }
            } catch {
                operationError = error.localizedDescription
            }
            await refreshAfterTrackedCommand(repository: repository)
            if let operationError, selectedRepositoryID == repository.id {
                errorMessage = operationError
            }
            isRunningCommand = false
            commandTask = nil
        }
    }

    /// 在命令任务内刷新仓库；任务被取消时改用独立任务执行。
    ///
    /// 用户取消命令后当前任务已带取消标记，直接刷新会在取消守卫处
    /// 丢弃全部结果，导致界面停留在命令中断前的旧状态。
    ///
    /// - Parameter repository: 命令作用的仓库。
    /// - Returns: 无返回值。
    private func refreshAfterTrackedCommand(repository: RepositorySummary) async {
        if Task.isCancelled {
            Task { [weak self] in
                await self?.refresh(repository: repository)
            }
        } else {
            await refresh(repository: repository)
        }
    }

    /// 按顺序执行多个 Git 操作，并在全部成功后刷新仓库。
    ///
    /// - Parameters:
    ///   - argumentsSequence: 按执行顺序排列的 Git 参数数组。
    ///   - stepCompletion: 每一步成功后执行的可选主线程回调。
    ///   - completion: 全部成功后执行的可选主线程回调。
    /// - Returns: 无返回值。
    private func runSequenceAndRefresh(
        argumentsSequence: [[String]],
        stepCompletion: ((Int, GitCommandResult) -> Void)? = nil,
        completion: (() -> Void)? = nil
    ) {
        guard !argumentsSequence.isEmpty else {
            return
        }
        guard let repository = selectedRepository else {
            errorMessage = "请先选择仓库。"
            return
        }
        guard !isRunningCommand else {
            errorMessage = "已有 Git 命令正在执行，请稍候。"
            return
        }
        // 1. 锁定仓库并清除上一轮命令提示。
        isRunningCommand = true
        errorMessage = nil
        successMessage = nil
        commandTask = Task {
            var operationError: String?
            do {
                var lastCommand = ""
                // 2. 严格按顺序执行命令，任一步失败立即停止。
                for (index, arguments) in argumentsSequence.enumerated() {
                    let result = try await executeTrackedGitCommand(
                        arguments: arguments,
                        repository: repository
                    )
                    lastCommand = result.command
                    if selectedRepositoryID == repository.id {
                        stepCompletion?(index, result)
                    }
                }
                // 3. 应用成功后的界面状态；用户已切换仓库时不再展示提示。
                if selectedRepositoryID == repository.id {
                    completion?()
                    successMessage = "\(lastCommand) 执行完成。"
                }
            } catch {
                operationError = error.localizedDescription
            }
            // 4. 无论全部成功、部分失败还是被取消，都重新读取真实仓库状态。
            await refreshAfterTrackedCommand(repository: repository)
            if let operationError, selectedRepositoryID == repository.id {
                errorMessage = operationError
            }
            isRunningCommand = false
            commandTask = nil
        }
    }

    /// 执行一条 Git 命令并同步维护终端中的运行状态。
    ///
    /// - Parameters:
    ///   - arguments: 不包含 Git 可执行文件本身的参数数组。
    ///   - repository: 命令作用的仓库。
    /// - Returns: Git 原始执行结果。
    private func executeTrackedGitCommand(
        arguments: [String],
        repository: RepositorySummary
    ) async throws -> GitCommandResult {
        let entryID = beginTerminalCommand(
            command: gitService.formattedCommand(arguments: arguments),
            repository: repository
        )
        do {
            let result = try await gitService.runStreaming(
                arguments: arguments,
                at: URL(fileURLWithPath: repository.path)
            ) { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.appendTerminalOutput(id: entryID, chunk: chunk)
                }
            }
            completeTerminalCommand(id: entryID, result: result)
            guard result.exitCode == 0 else {
                let message = result.standardError.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                throw GitLiteError.commandFailed(
                    command: result.command,
                    message: message.isEmpty
                        ? "退出码 \(result.exitCode)"
                        : message
                )
            }
            return result
        } catch {
            failTerminalCommandIfNeeded(id: entryID, error: error)
            throw error
        }
    }

    /// 在终端中插入一条正在执行的命令。
    ///
    /// - Parameters:
    ///   - command: 已格式化的完整 Git 命令。
    ///   - repository: 命令作用的仓库。
    /// - Returns: 用于回填输出和退出码的记录标识。
    private func beginTerminalCommand(
        command: String,
        repository: RepositorySummary
    ) -> UUID {
        // 1. 控制历史数量，避免长时间运行后无限占用内存。
        if terminalEntries.count >= Self.terminalEntryLimit {
            terminalEntries.removeFirst(
                terminalEntries.count - Self.terminalEntryLimit + 1
            )
        }
        // 2. 立即展示命令，让用户在执行完成前也能看到真实操作。
        let entry = GitTerminalEntry(
            id: UUID(),
            repositoryName: repository.name,
            command: command,
            startedAt: Date(),
            output: "",
            exitCode: nil
        )
        terminalEntries.append(entry)
        return entry.id
    }

    /// 用 Git 原始结果完成一条终端记录。
    ///
    /// - Parameters:
    ///   - id: 正在执行的终端记录标识。
    ///   - result: Git 标准输出、标准错误和退出码。
    /// - Returns: 无返回值。
    private func completeTerminalCommand(
        id: UUID,
        result: GitCommandResult
    ) {
        flushPendingTerminalChunks()
        guard let index = terminalEntries.firstIndex(where: { $0.id == id }) else {
            return
        }
        // 最终覆盖同样经过 ANSI 清理、回车重放和截断，
        // 避免命令结束时把流式阶段清理好的内容替换回乱码原文。
        terminalEntries[index].output = Self.renderedTerminalText(
            from: result.displayOutput
        )
        terminalEntries[index].exitCode = result.exitCode
        terminalEntries[index].revision &+= 1
    }

    /// 把原始命令输出渲染为终端可直接展示的纯文本。
    ///
    /// - Parameter text: 可能包含 ANSI 转义与回车进度行的原始输出。
    /// - Returns: 清理并按需截断后的文本。
    private static func renderedTerminalText(from text: String) -> String {
        var output = ""
        appendRenderedTerminalChunk(text, to: &output)
        return output
    }

    /// 将单个输出块渲染并追加到已有终端文本上。
    ///
    /// - Parameters:
    ///   - chunk: 新收到的原始输出块。
    ///   - output: 追加目标；回车会原地覆盖其最后一行。
    /// - Returns: 无返回值；超过上限时会一次性截断到目标长度。
    private static func appendRenderedTerminalChunk(
        _ chunk: String,
        to output: inout String
    ) {
        // 1. 去掉 ANSI 转义序列，并把 \r\n 归一为普通换行。
        let sanitized = strippingANSIEscapeSequences(from: chunk)
            .replacingOccurrences(of: "\r\n", with: "\n")
        guard !sanitized.isEmpty else {
            return
        }
        if sanitized.contains("\r") {
            // 2. 回车表示进度行原地覆盖：清掉当前行已有内容，让后续文本原地更新，
            //    避免 “Receiving objects: N%” 之类的进度输出不断堆叠。
            for character in sanitized {
                if character == "\r" {
                    if let lastNewline = output.lastIndex(of: "\n") {
                        output.removeSubrange(output.index(after: lastNewline)...)
                    } else {
                        output.removeAll(keepingCapacity: true)
                    }
                } else {
                    output.append(character)
                }
            }
        } else {
            output.append(sanitized)
        }
        // 3. 超出上限一个余量后再一次性截断到目标长度，
        //    避免每个输出块都整串搬移，也不会反复吞掉截断提示。
        //    先用 O(1) 的 UTF-8 字节数做粗判（字节数 ≥ 字符数），
        //    绝大多数块无需走 O(n) 的字符计数。
        guard output.utf8.count > terminalOutputCharacterLimit + terminalOutputTrimMargin else {
            return
        }
        if output.count > terminalOutputCharacterLimit + terminalOutputTrimMargin {
            if output.hasPrefix(terminalTruncationMarker) {
                output.removeFirst(terminalTruncationMarker.count)
            }
            let excess = output.count - terminalOutputTrimTarget
            if excess > 0 {
                output.removeFirst(excess)
                // 对齐到下一行开头，避免留下半行残余。
                if let firstNewline = output.firstIndex(of: "\n") {
                    output.removeSubrange(...firstNewline)
                }
                output = terminalTruncationMarker + output
            }
        }
    }

    /// 将 Git 进程的实时输出追加到对应终端记录。
    ///
    /// - Parameters:
    ///   - id: 正在执行的终端记录标识。
    ///   - chunk: 本次收到的标准输出或标准错误文本。
    /// - Returns: 无返回值；超过单条限制时保留最新内容。
    private func appendTerminalOutput(
        id: UUID,
        chunk: String
    ) {
        guard !chunk.isEmpty else {
            return
        }
        // 高频输出（clone/fetch 进度）按 50 毫秒窗口合并后再发布，
        // 否则每个管道块都会触发一次全局 @Published 更新，拖慢整个界面。
        pendingTerminalChunks[id, default: ""].append(chunk)
        guard terminalFlushTask == nil else {
            return
        }
        terminalFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            self?.flushPendingTerminalChunks()
        }
    }

    /// 把待合并的输出块一次性写入对应终端记录。
    ///
    /// - Returns: 无返回值。
    private func flushPendingTerminalChunks() {
        terminalFlushTask?.cancel()
        terminalFlushTask = nil
        guard !pendingTerminalChunks.isEmpty else {
            return
        }
        let chunks = pendingTerminalChunks
        pendingTerminalChunks = [:]
        for (id, chunk) in chunks {
            guard let index = terminalEntries.firstIndex(where: { $0.id == id }),
                  terminalEntries[index].isRunning else {
                continue
            }
            var output = terminalEntries[index].output
            Self.appendRenderedTerminalChunk(chunk, to: &output)
            terminalEntries[index].output = output
            terminalEntries[index].revision &+= 1
        }
    }

    /// 去掉文本中的 ANSI 转义序列。
    ///
    /// - Parameter text: 可能包含转义序列的原始输出。
    /// - Returns: 适合纯文本终端展示的内容。
    private static func strippingANSIEscapeSequences(from text: String) -> String {
        guard text.contains("\u{1B}"), let expression = ansiEscapeExpression else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return expression.stringByReplacingMatches(
            in: text,
            range: range,
            withTemplate: ""
        )
    }

    /// 在命令尚未生成 Git 结果时记录调用异常。
    ///
    /// - Parameters:
    ///   - id: 正在执行的终端记录标识。
    ///   - error: Git 服务抛出的调用异常。
    /// - Returns: 无返回值。
    private func failTerminalCommandIfNeeded(id: UUID, error: Error) {
        flushPendingTerminalChunks()
        guard let index = terminalEntries.firstIndex(where: { $0.id == id }),
              terminalEntries[index].isRunning else {
            return
        }
        if !terminalEntries[index].output.isEmpty,
           !terminalEntries[index].output.hasSuffix("\n") {
            terminalEntries[index].output.append("\n")
        }
        terminalEntries[index].output.append(error.localizedDescription)
        terminalEntries[index].exitCode = -1
        terminalEntries[index].revision &+= 1
    }
}

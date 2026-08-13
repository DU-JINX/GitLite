import Foundation
import Darwin

/// 通过参数数组调用本机 Git，并将原始结果转换为界面模型。
struct GitService: Sendable {
    /// 命令输入解析时所处的引号状态。
    private enum CommandQuote {
        case single
        case double
    }

    /// 读取仓库概要。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 当前分支、上游、领先/落后和变更数量。
    func readSummary(at repositoryURL: URL) async throws -> RepositorySummary {
        // execute 已完全非阻塞，这里不再包一层 Task.detached：
        // detached 任务不继承取消，会让上层的 Task.cancel 全部失效。
        // 1. 验证仓库并解析仓库根目录。
        let rootResult = await Self.execute(arguments: ["rev-parse", "--show-toplevel"], in: repositoryURL)
        let rootPath = try Self.requireSuccess(rootResult)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rootPath.isEmpty else {
            throw GitLiteError.invalidRepository(repositoryURL.path)
        }

        // 2. 读取当前分支；分离头指针时退回短提交哈希。
        let branchResult = await Self.execute(arguments: ["symbolic-ref", "--short", "-q", "HEAD"], in: repositoryURL)
        let isDetached = branchResult.exitCode != 0
        let currentBranch: String
        if isDetached {
            currentBranch = try Self.requireSuccess(
                await Self.execute(arguments: ["rev-parse", "--short", "HEAD"], in: repositoryURL)
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            currentBranch = branchResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 3. 读取上游关系、远程列表与领先/落后数量。
        let upstreamResult = await Self.execute(
            arguments: ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
            in: repositoryURL
        )
        let upstream = upstreamResult.exitCode == 0
            ? upstreamResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let remoteOutput = try Self.requireSuccess(
            await Self.execute(arguments: ["remote"], in: repositoryURL)
        )
        let remoteNames = remoteOutput
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .sorted()
        let hasCommits = await Self.execute(
            arguments: ["rev-parse", "--verify", "--quiet", "HEAD"],
            in: repositoryURL
        ).exitCode == 0
        let counts = try await Self.readAheadBehind(
            localReference: "HEAD",
            upstream: upstream,
            repositoryURL: repositoryURL
        )

        // 4. 并发读取真实工作区与未完成 Git 操作；工作区与详情页使用同一套
        //    porcelain 解析规则，保证变更、冲突角标和文件列表一致。
        async let changesTask = Self.readChanges(
            repositoryURL: repositoryURL,
            includeIgnored: false
        )
        async let operationStateTask = Self.readOperationState(
            repositoryURL: repositoryURL
        )
        let changes = try await changesTask
        let operationState = try await operationStateTask
        let normalizedRoot = URL(fileURLWithPath: rootPath).standardizedFileURL
        return RepositorySummary(
            id: normalizedRoot.path,
            name: normalizedRoot.lastPathComponent,
            path: normalizedRoot.path,
            currentBranch: currentBranch,
            upstream: upstream,
            remoteNames: remoteNames,
            ahead: counts.ahead,
            behind: counts.behind,
            changedFiles: changes.count,
            conflictedFiles: changes.lazy.filter(\.isConflicted).count,
            operationState: operationState,
            isDetached: isDetached,
            hasCommits: hasCommits
        )
    }

    /// 读取仓库中尚未结束的 Git 操作。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: Merge、Rebase、Cherry-pick 或 Revert 状态；普通状态返回空。
    private static func readOperationState(
        repositoryURL: URL
    ) async throws -> RepositoryOperationState? {
        // 1. MERGE_HEAD 是合并流程尚未提交或尚未解决冲突的权威标记。
        if await referenceExists("MERGE_HEAD", repositoryURL: repositoryURL) {
            return .merge
        }

        // 2. Rebase 使用目录记录进度，必须通过 git-path 解析，
        //    才能兼容 .git 为文件的 Worktree 仓库。
        let hasMergeRebase = try await gitPathExists(
            "rebase-merge",
            repositoryURL: repositoryURL
        )
        let hasApplyRebase = try await gitPathExists(
            "rebase-apply",
            repositoryURL: repositoryURL
        )
        if hasMergeRebase || hasApplyRebase {
            return .rebase
        }

        // 3. 单次或序列 Cherry-pick 停顿时会保留 CHERRY_PICK_HEAD。
        if await referenceExists("CHERRY_PICK_HEAD", repositoryURL: repositoryURL) {
            return .cherryPick
        }

        // 4. Revert 停顿时会保留 REVERT_HEAD；其余情况即为普通状态。
        if await referenceExists("REVERT_HEAD", repositoryURL: repositoryURL) {
            return .revert
        }
        return nil
    }

    /// 判断指定伪引用是否存在。
    ///
    /// - Parameters:
    ///   - reference: 需要验证的 Git 伪引用名称。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 引用存在且可解析时返回 `true`。
    private static func referenceExists(
        _ reference: String,
        repositoryURL: URL
    ) async -> Bool {
        await execute(
            arguments: ["rev-parse", "--verify", "--quiet", reference],
            in: repositoryURL
        ).exitCode == 0
    }

    /// 判断 Git 管理目录中的操作状态路径是否存在。
    ///
    /// - Parameters:
    ///   - path: 传给 `git rev-parse --git-path` 的相对状态路径。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 解析后的文件或目录真实存在时返回 `true`。
    private static func gitPathExists(
        _ path: String,
        repositoryURL: URL
    ) async throws -> Bool {
        let output = try requireSuccess(
            await execute(
                arguments: ["rev-parse", "--git-path", path],
                in: repositoryURL
            )
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedURL = URL(fileURLWithPath: output, relativeTo: repositoryURL)
            .standardizedFileURL
        return FileManager.default.fileExists(atPath: resolvedURL.path)
    }

    /// 读取所选仓库的分支、提交、身份和文件变更。
    ///
    /// - Parameters:
    ///   - repositoryURL: Git 仓库目录。
    ///   - includeIgnored: 是否把被 Git 忽略的文件加入变更列表。
    /// - Returns: 仓库完整详情。
    func readDetails(
        at repositoryURL: URL,
        includeIgnored: Bool = false
    ) async throws -> RepositoryDetails {
        // 1. 相互独立的读取并发执行；各命令均为只读且不会争抢索引锁，
        //    大仓库上可显著缩短一次刷新的总耗时。
        async let localBranchesTask = Self.readLocalBranches(repositoryURL: repositoryURL)
        async let remoteBranchesTask = Self.readRemoteBranches(repositoryURL: repositoryURL)
        async let tagsTask = Self.readTags(repositoryURL: repositoryURL)
        async let commitsTask = Self.readCommits(
            repositoryURL: repositoryURL,
            reference: nil,
            path: nil,
            maxCount: 500
        )
        async let headReachableTask = Self.readHeadReachableCommitIDs(
            repositoryURL: repositoryURL
        )
        async let changesTask = Self.readChanges(
            repositoryURL: repositoryURL,
            includeIgnored: includeIgnored
        )
        async let identityTask = Self.readUserIdentity(repositoryURL: repositoryURL)

        let localBranches = try await localBranchesTask
        let remoteBranches = try await remoteBranchesTask
        let tags = try await tagsTask
        let commits = try await commitsTask
        let headReachableCommitIDs = try await headReachableTask
        let changes = try await changesTask
        let identity = await identityTask

        // 2. 分支归属识别依赖分支列表与提交邮箱，最后串行执行。
        let myBranchIDs = await Self.readMyBranchIDs(
            localBranches: localBranches,
            remoteBranches: remoteBranches,
            authorEmail: identity.email,
            repositoryURL: repositoryURL
        )
        return RepositoryDetails(
            localBranches: localBranches,
            remoteBranches: remoteBranches,
            myBranchIDs: myBranchIDs,
            tags: tags,
            commits: commits,
            headReachableCommitIDs: headReachableCommitIDs,
            changes: changes,
            authorName: identity.name,
            authorEmail: identity.email
        )
    }

    /// 根据本地分支最早的 Reflog 身份识别当前 Git 用户创建的分支。
    ///
    /// - Parameters:
    ///   - localBranches: 仓库中的全部本地分支。
    ///   - remoteBranches: 仓库中的全部远程分支。
    ///   - authorEmail: 当前仓库配置的 `user.email`。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 当前用户创建的本地分支及其同名远程跟踪分支标识集合。
    private static func readMyBranchIDs(
        localBranches: [GitBranch],
        remoteBranches: [GitBranch],
        authorEmail: String?,
        repositoryURL: URL
    ) async -> Set<String> {
        guard let authorEmail = authorEmail?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !authorEmail.isEmpty else {
            return []
        }
        let normalizedEmail = authorEmail.lowercased()
        var branchIDs: Set<String> = []
        var localBranchNames: Set<String> = []

        // 1. 一次读取全部 Reflog，并用同一引用最早的记录识别创建身份。
        let reflogResult = await execute(
            arguments: ["reflog", "show", "--all", "--format=%gD%x09%gE"],
            in: repositoryURL
        )
        guard reflogResult.exitCode == 0 else {
            return []
        }
        var creatorEmails: [String: String] = [:]
        for line in reflogResult.standardOutput.split(whereSeparator: \.isNewline) {
            let fields = String(line).components(separatedBy: "\t")
            guard fields.count >= 2,
                  let reference = fields[0].components(separatedBy: "@{").first,
                  reference.hasPrefix("refs/heads/") else {
                continue
            }
            creatorEmails[reference] = fields[1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        }
        for branch in localBranches {
            let reference = "refs/heads/\(branch.name)"
            guard creatorEmails[reference] == normalizedEmail else {
                continue
            }
            branchIDs.insert(branch.id)
            localBranchNames.insert(branch.name)
        }

        // 2. IDEA 同时保留这些本地分支对应的同名远程跟踪引用。
        for branch in remoteBranches {
            let parts = branch.name.split(separator: "/", maxSplits: 1)
            guard parts.count == 2,
                  localBranchNames.contains(String(parts[1])) else {
                continue
            }
            branchIDs.insert(branch.id)
        }
        return branchIDs
    }

    /// 读取当前 HEAD 能够到达的全部提交，用于复现 IDEA 的包含关系底色。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 当前 HEAD 祖先链上的完整提交哈希集合；空仓库返回空集合。
    private static func readHeadReachableCommitIDs(
        repositoryURL: URL
    ) async throws -> Set<String> {
        let headResult = await execute(
            arguments: ["rev-parse", "--verify", "--quiet", "HEAD"],
            in: repositoryURL
        )
        guard headResult.exitCode == 0 else {
            return []
        }
        // 日志最多展示 500 条提交，这里留出充足余量即可覆盖包含关系判断，
        // 避免在超大仓库上每次刷新都遍历完整历史。
        let output = try requireSuccess(
            await execute(
                arguments: ["rev-list", "--max-count=4000", "HEAD"],
                in: repositoryURL
            )
        )
        return Set(
            output
                .split(whereSeparator: \.isNewline)
                .map(String.init)
        )
    }

    /// 按引用和路径读取 IDEA 风格日志列表。
    ///
    /// - Parameters:
    ///   - repositoryURL: Git 仓库目录。
    ///   - reference: 可选分支、标签、哈希或比较表达式；为空时读取全部引用。
    ///   - path: 可选仓库相对路径。
    ///   - maxCount: 最大提交数量。
    /// - Returns: 符合范围条件的真实提交记录。
    func readCommits(
        at repositoryURL: URL,
        reference: String?,
        path: String?,
        maxCount: Int = 500
    ) async throws -> [GitCommit] {
        try await Self.readCommits(
            repositoryURL: repositoryURL,
            reference: reference,
            path: path,
            maxCount: maxCount
        )
    }

    /// 执行任意 Git 子命令。
    ///
    /// - Parameters:
    ///   - arguments: 不含 `git` 本身的参数数组。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 命令退出码以及标准输出和错误输出。
    func run(arguments: [String], at repositoryURL: URL) async throws -> GitCommandResult {
        guard !arguments.isEmpty else {
            throw GitLiteError.invalidCommand("请输入 Git 子命令。")
        }
        return await Self.execute(arguments: arguments, in: repositoryURL)
    }

    /// 执行可实时输出且可被任务取消的 Git 子命令。
    ///
    /// - Parameters:
    ///   - arguments: 不含 `git` 本身的参数数组。
    ///   - repositoryURL: Git 仓库目录。
    ///   - outputHandler: 标准输出或错误输出有增量时执行的回调。
    /// - Returns: 命令退出码以及完整标准输出和错误输出。
    func runStreaming(
        arguments: [String],
        at repositoryURL: URL,
        outputHandler: @escaping @Sendable (String) -> Void
    ) async throws -> GitCommandResult {
        guard !arguments.isEmpty else {
            throw GitLiteError.invalidCommand("请输入 Git 子命令。")
        }
        let command = Self.formattedCommand(arguments: arguments)
        let session = GitStreamingProcessSession(
            arguments: arguments,
            repositoryURL: repositoryURL,
            command: command,
            outputHandler: outputHandler
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.start(continuation: continuation)
            }
        } onCancel: {
            session.cancel()
        }
    }

    /// 执行只保留开头有限输出的 Git 子命令。
    ///
    /// 进程输出会被持续排空，超过限制的部分直接丢弃，因此不会因为完整
    /// Diff 等超大结果耗尽内存或阻塞管道。
    ///
    /// - Parameters:
    ///   - arguments: 不含 `git` 本身的参数数组。
    ///   - repositoryURL: Git 仓库目录。
    ///   - maximumOutputBytes: 标准输出和标准错误各自最多保留的字节数。
    /// - Returns: 命令退出码以及有界的标准输出和错误输出。
    func runLimitedOutput(
        arguments: [String],
        at repositoryURL: URL,
        maximumOutputBytes: Int
    ) async throws -> GitCommandResult {
        guard !arguments.isEmpty else {
            throw GitLiteError.invalidCommand("请输入 Git 子命令。")
        }
        guard maximumOutputBytes > 0 else {
            throw GitLiteError.invalidCommand("输出限制必须大于零。")
        }
        let command = Self.formattedCommand(arguments: arguments)
        let session = GitStreamingProcessSession(
            arguments: arguments,
            repositoryURL: repositoryURL,
            command: command,
            outputHandler: { _ in },
            maximumCapturedBytes: maximumOutputBytes,
            keepsLatestCapturedOutput: false
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.start(continuation: continuation)
            }
        } onCancel: {
            session.cancel()
        }
    }

    /// 将终端输入解析为不经过 Shell 的 Git 参数数组。
    ///
    /// - Parameter input: 可带 `git` 前缀、空格、引号和转义字符的用户输入。
    /// - Returns: 不包含 Git 可执行文件本身的参数数组。
    func parseCommandInput(_ input: String) throws -> [String] {
        var tokens = try Self.tokenizeCommandInput(input)
        if tokens.first == "$" {
            tokens.removeFirst()
        }
        if tokens.first == "git" || tokens.first == "/usr/bin/git" {
            tokens.removeFirst()
        }
        guard !tokens.isEmpty else {
            throw GitLiteError.invalidCommand("请输入 Git 子命令。")
        }
        let repositoryOverrideOptions = ["-C", "--git-dir", "--work-tree", "--exec-path"]
        guard !tokens.contains(where: { token in
            repositoryOverrideOptions.contains(token)
                || repositoryOverrideOptions.contains(where: { token.hasPrefix("\($0)=") })
        }) else {
            throw GitLiteError.invalidCommand("终端命令只能作用于当前仓库，不能覆盖仓库路径或 Git 执行路径。")
        }
        return tokens
    }

    /// 生成终端中展示的可读 Git 命令。
    ///
    /// - Parameter arguments: 不包含 Git 可执行文件本身的参数数组。
    /// - Returns: 对空格和特殊字符完成引用的命令文本。
    func formattedCommand(arguments: [String]) -> String {
        Self.formattedCommand(arguments: arguments)
    }

    /// 界面中单个 Diff 最多保留的输出字节数。
    private static let maximumDisplayedDiffBytes = 2_000_000

    /// 读取某个文件的 Diff。
    ///
    /// - Parameters:
    ///   - change: 工作区文件变更。
    ///   - scope: 需要查看暂存区还是工作区部分。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 未着色且有界的统一 Diff 文本。
    func readDiff(
        for change: WorkingTreeChange,
        scope: ChangeDiffScope,
        at repositoryURL: URL
    ) async throws -> String {
        if change.isIgnored {
            return "忽略文件不进入普通 Git Diff。"
        }
        if change.isUntracked {
            // 用 --no-index 生成未跟踪文件的新增 Diff；有差异时退出码为 1，属于正常情况。
            let result = try await runLimitedOutput(
                arguments: [
                    "diff", "--no-index", "--no-ext-diff", "--no-color",
                    "--", "/dev/null", change.path
                ],
                at: repositoryURL,
                maximumOutputBytes: Self.maximumDisplayedDiffBytes
            )
            if result.exitCode == 0 || result.exitCode == 1 {
                return result.standardOutput
            }
            return try Self.requireSuccess(result)
        }
        let arguments = scope == .staged
            ? ["diff", "--cached", "--no-ext-diff", "--no-color", "--", change.path]
            : ["diff", "--no-ext-diff", "--no-color", "--", change.path]
        return try Self.requireSuccess(
            try await runLimitedOutput(
                arguments: arguments,
                at: repositoryURL,
                maximumOutputBytes: Self.maximumDisplayedDiffBytes
            )
        )
    }

    /// 读取本地分支与其上游状态。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 本地分支列表。
    private static func readLocalBranches(repositoryURL: URL) async throws -> [GitBranch] {
        let format = [
            "%(refname:short)",
            "%(HEAD)",
            "%(upstream:short)",
            "%(upstream:track,nobracket)"
        ].joined(separator: "%09")
        let output = try requireSuccess(
            await execute(arguments: ["for-each-ref", "--sort=-committerdate", "--format=\(format)", "refs/heads"], in: repositoryURL)
        )
        return output
            .split(whereSeparator: \.isNewline)
            .map { line in
                let fields = String(line).components(separatedBy: "\t")
                let name = fields.indices.contains(0) ? fields[0] : ""
                let isCurrent = fields.indices.contains(1) && fields[1] == "*"
                let upstream = fields.indices.contains(2) && !fields[2].isEmpty ? fields[2] : nil
                let counts = parseTrackingCounts(
                    fields.indices.contains(3) ? fields[3] : ""
                )
                return GitBranch(
                    id: "local:\(name)",
                    name: name,
                    isCurrent: isCurrent,
                    isRemote: false,
                    upstream: upstream,
                    ahead: counts.ahead,
                    behind: counts.behind
                )
            }
    }

    /// 解析 `for-each-ref` 输出的上游领先和落后描述。
    ///
    /// - Parameter tracking: 例如 `ahead 2, behind 1` 的 Git 跟踪文本。
    /// - Returns: 无法解析的缺失方向按零处理。
    private static func parseTrackingCounts(
        _ tracking: String
    ) -> (ahead: Int, behind: Int) {
        var ahead = 0
        var behind = 0
        for component in tracking.components(separatedBy: ",") {
            let values = component
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: " ")
            guard values.count >= 2, let count = Int(values[1]) else {
                continue
            }
            if values[0] == "ahead" {
                ahead = count
            } else if values[0] == "behind" {
                behind = count
            }
        }
        return (ahead, behind)
    }

    /// 读取远程分支。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 已排除远程 HEAD 指针的分支列表。
    private static func readRemoteBranches(repositoryURL: URL) async throws -> [GitBranch] {
        let output = try requireSuccess(
            await execute(
                arguments: [
                    "for-each-ref",
                    "--sort=-committerdate",
                    "--format=%(refname:short)%09%(symref)",
                    "refs/remotes"
                ],
                in: repositoryURL
            )
        )
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> String? in
                let fields = String(line).components(separatedBy: "\t")
                guard let name = fields.first, !name.isEmpty else {
                    return nil
                }
                let symbolicTarget = fields.indices.contains(1) ? fields[1] : ""
                return symbolicTarget.isEmpty ? name : nil
            }
            .map {
                GitBranch(
                    id: "remote:\($0)",
                    name: $0,
                    isCurrent: false,
                    isRemote: true,
                    upstream: nil,
                    ahead: 0,
                    behind: 0
                )
            }
    }

    /// 读取仓库标签。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 按名称排序的标签列表。
    private static func readTags(repositoryURL: URL) async throws -> [GitTag] {
        let output = try requireSuccess(
            await execute(
                arguments: [
                    "for-each-ref",
                    "--sort=refname",
                    "--format=%(refname:short)%09%(objectname:short)",
                    "refs/tags"
                ],
                in: repositoryURL
            )
        )
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                let fields = String(line).components(separatedBy: "\t")
                guard fields.count >= 2, !fields[0].isEmpty else {
                    return nil
                }
                return GitTag(
                    id: "tag:\(fields[0])",
                    name: fields[0],
                    targetHash: fields[1]
                )
            }
    }

    /// 读取提交历史。
    ///
    /// - Parameters:
    ///   - repositoryURL: Git 仓库目录。
    ///   - reference: 可选引用或比较表达式。
    ///   - path: 可选仓库相对路径。
    ///   - maxCount: 最大提交数量。
    /// - Returns: 指定范围内的提交记录。
    /// 解析 ISO8601 提交时间的共享格式化器；该类型线程安全，可跨任务复用。
    private static let commitDateFormatter = ISO8601DateFormatter()

    private static func readCommits(
        repositoryURL: URL,
        reference: String?,
        path: String?,
        maxCount: Int
    ) async throws -> [GitCommit] {
        let format = "%H%x1f%h%x1f%P%x1f%an%x1f%aI%x1f%D%x1f%s"
        var arguments = [
            "log",
            "--date-order",
            "--max-count=\(max(1, maxCount))",
            "--date=iso-strict",
            "--pretty=format:\(format)"
        ]
        if let reference, !reference.isEmpty {
            arguments.append(reference)
        } else {
            arguments.append("--all")
        }
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            arguments.append("--")
            arguments.append(path)
        }
        let result = await execute(
            arguments: arguments,
            in: repositoryURL
        )
        if result.exitCode != 0 {
            // 用 rev-parse 判定空仓库，避免依赖会随 Git 版本变化的英文报错文案。
            let headResult = await execute(
                arguments: ["rev-parse", "--verify", "--quiet", "HEAD"],
                in: repositoryURL
            )
            if headResult.exitCode != 0 {
                return []
            }
        }
        let output = try requireSuccess(result)
        let formatter = commitDateFormatter
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                let fields = String(line).components(separatedBy: "\u{1F}")
                guard fields.count >= 7 else {
                    return nil
                }
                let decorations = fields[5]
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                return GitCommit(
                    id: fields[0],
                    shortHash: fields[1],
                    parentHashes: fields[2].split(separator: " ").map(String.init),
                    author: fields[3],
                    authoredAt: formatter.date(from: fields[4]),
                    decorations: decorations,
                    subject: fields[6]
                )
            }
    }

    /// 读取工作区变更。
    ///
    /// - Parameters:
    ///   - repositoryURL: Git 仓库目录。
    ///   - includeIgnored: 是否读取符合忽略规则的文件。
    /// - Returns: Git porcelain 状态转换后的文件列表。
    private static func readChanges(
        repositoryURL: URL,
        includeIgnored: Bool
    ) async throws -> [WorkingTreeChange] {
        var arguments = ["status", "--porcelain=v1", "-z", "--untracked-files=all"]
        if includeIgnored {
            arguments.append("--ignored=matching")
        }
        let output = try requireSuccess(
            await execute(arguments: arguments, in: repositoryURL)
        )
        let entries = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var changes: [WorkingTreeChange] = []
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            guard entry.count >= 3 else {
                index += 1
                continue
            }
            let status = Array(entry.prefix(2))
            let path = String(entry.dropFirst(3))
            let isRename = status.contains("R") || status.contains("C")
            let originalPath = isRename && entries.indices.contains(index + 1) ? entries[index + 1] : nil
            changes.append(
                WorkingTreeChange(
                    // 标识只用路径：porcelain 中每个路径仅出现一次，
                    // 暂存/取消暂存改变状态时选中项不会因此丢失。
                    id: path,
                    path: path,
                    indexStatus: status[0],
                    workTreeStatus: status[1],
                    originalPath: originalPath
                )
            )
            index += isRename ? 2 : 1
        }
        return changes.sorted {
            if $0.hasStagedChanges != $1.hasStagedChanges {
                return $0.hasStagedChanges && !$1.hasStagedChanges
            }
            if $0.isUntracked != $1.isUntracked {
                return !$0.isUntracked && $1.isUntracked
            }
            if $0.isIgnored != $1.isIgnored {
                return !$0.isIgnored && $1.isIgnored
            }
            return $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending
        }
    }

    /// 一次读取提交者姓名与邮箱配置。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 已去除空白的姓名与邮箱；未配置的项为空。
    private static func readUserIdentity(
        repositoryURL: URL
    ) async -> (name: String?, email: String?) {
        let result = await execute(
            arguments: ["config", "--get-regexp", "^user\\.(name|email)$"],
            in: repositoryURL
        )
        guard result.exitCode == 0 else {
            return (nil, nil)
        }
        var name: String?
        var email: String?
        for line in result.standardOutput.split(whereSeparator: \.isNewline) {
            guard let separatorIndex = line.firstIndex(of: " ") else {
                continue
            }
            let key = line[..<separatorIndex]
            let value = line[line.index(after: separatorIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                continue
            }
            if key == "user.name" {
                name = value
            } else if key == "user.email" {
                email = value
            }
        }
        return (name, email)
    }

    /// 计算某个本地引用相对上游的领先和落后数量。
    ///
    /// - Parameters:
    ///   - localReference: 本地分支或 HEAD。
    ///   - upstream: 上游分支。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: ahead 为领先数，behind 为落后数。
    private static func readAheadBehind(
        localReference: String,
        upstream: String?,
        repositoryURL: URL
    ) async throws -> (ahead: Int, behind: Int) {
        guard let upstream, !upstream.isEmpty else {
            return (0, 0)
        }
        let result = await execute(
            arguments: ["rev-list", "--left-right", "--count", "\(localReference)...\(upstream)"],
            in: repositoryURL
        )
        guard result.exitCode == 0 else {
            return (0, 0)
        }
        let values = result.standardOutput
            .split(whereSeparator: \.isWhitespace)
            .compactMap { Int($0) }
        guard values.count >= 2 else {
            return (0, 0)
        }
        return (values[0], values[1])
    }

    /// 单条非流式 Git 命令允许的最长执行时间。
    private static let executionTimeoutSeconds: TimeInterval = 120

    /// 跨 Sendable 闭包传递 C 临时文件指针的封装。
    private struct TemporaryFilePair: @unchecked Sendable {
        let output: UnsafeMutablePointer<FILE>
        let error: UnsafeMutablePointer<FILE>

        func closeBoth() {
            fclose(output)
            fclose(error)
        }
    }

    /// 记录一次进程执行过程中的超时与取消状态。
    private final class ExecutionState: @unchecked Sendable {
        private let lock = NSLock()
        private var timedOutValue = false
        private var cancelledValue = false

        var timedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return timedOutValue
        }

        var cancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelledValue
        }

        func markTimedOut() {
            lock.lock()
            timedOutValue = true
            lock.unlock()
        }

        func markCancelled() {
            lock.lock()
            cancelledValue = true
            lock.unlock()
        }
    }

    /// 生成剥离外部干扰变量后的 Git 进程环境。
    ///
    /// - Returns: 已移除 `GIT_DIR` 等仓库覆盖变量并附加固定行为变量的环境。
    static func gitProcessEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        // 1. 剥离可能把命令重定向到其他仓库或注入配置的继承变量，保证 `-C` 生效。
        for key in [
            "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
            "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
            "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_PREFIX"
        ] {
            environment.removeValue(forKey: key)
        }
        for key in environment.keys where key.hasPrefix("GIT_CONFIG_") {
            environment.removeValue(forKey: key)
        }
        // 2. GIT_OPTIONAL_LOCKS=0 让状态读取不回写索引，避免刷新自触发文件事件。
        return environment.merging(
            [
                "LC_ALL": "en_US.UTF-8",
                "GIT_TERMINAL_PROMPT": "0",
                "GIT_EDITOR": "/usr/bin/false",
                "GIT_SEQUENCE_EDITOR": "/usr/bin/false",
                "GIT_MERGE_AUTOEDIT": "no",
                "GIT_OPTIONAL_LOCKS": "0"
            ]
        ) { _, newValue in newValue }
    }

    /// 执行 Git 进程。
    ///
    /// 通过 `terminationHandler` 恢复 continuation，全程不阻塞任何线程，
    /// 因此可以安全地在 Swift 并发协作线程池中调用。
    ///
    /// - Parameters:
    ///   - arguments: 不含 git 可执行文件的参数。
    ///   - repositoryURL: Git 仓库目录。
    ///   - timeout: 超时秒数，超过后先 SIGTERM、稍后 SIGKILL。
    /// - Returns: 完整命令结果；调用方决定是否把非零退出码视为错误。
    private static func execute(
        arguments: [String],
        in repositoryURL: URL,
        timeout: TimeInterval = executionTimeoutSeconds
    ) async -> GitCommandResult {
        let process = Process()
        let command = formattedCommand(arguments: arguments)
        guard let outputFile = tmpfile() else {
            return GitCommandResult(
                command: command,
                standardOutput: "",
                standardError: String(cString: strerror(errno)),
                exitCode: -1
            )
        }
        guard let errorFile = tmpfile() else {
            let message = String(cString: strerror(errno))
            fclose(outputFile)
            return GitCommandResult(
                command: command,
                standardOutput: "",
                standardError: message,
                exitCode: -1
            )
        }
        let temporaryFiles = TemporaryFilePair(output: outputFile, error: errorFile)
        let outputHandle = FileHandle(
            fileDescriptor: fileno(outputFile),
            closeOnDealloc: false
        )
        let errorHandle = FileHandle(
            fileDescriptor: fileno(errorFile),
            closeOnDealloc: false
        )
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repositoryURL.path] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        process.environment = gitProcessEnvironment()

        // 任务已被取消时不再启动新进程，直接返回取消结果。
        guard !Task.isCancelled else {
            temporaryFiles.closeBoth()
            return GitCommandResult(
                command: command,
                standardOutput: "",
                standardError: "命令已取消。",
                exitCode: -1
            )
        }

        let state = ExecutionState()
        // 超时任务独立持有，进程退出时立即撤销，
        // 避免每条命令的 Process 与文件句柄被闭包多保留 120 秒。
        let timeoutWorkItem = DispatchWorkItem {
            guard process.isRunning else {
                return
            }
            state.markTimedOut()
            process.terminate()
            let processID = process.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                if process.isRunning {
                    Darwin.kill(processID, SIGKILL)
                }
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<GitCommandResult, Never>) in
                // 1. 进程退出后在 GCD 回调线程读取临时文件并恢复 continuation。
                process.terminationHandler = { finishedProcess in
                    timeoutWorkItem.cancel()
                    outputHandle.seek(toFileOffset: 0)
                    errorHandle.seek(toFileOffset: 0)
                    let output = outputHandle.readDataToEndOfFile()
                    let error = errorHandle.readDataToEndOfFile()
                    temporaryFiles.closeBoth()
                    var errorText = String(decoding: error, as: UTF8.self)
                    if state.timedOut {
                        errorText += errorText.isEmpty ? "" : "\n"
                        errorText += "命令执行超过 \(Int(timeout)) 秒，已被强制终止。"
                    } else if state.cancelled {
                        errorText += errorText.isEmpty ? "" : "\n"
                        errorText += "命令已取消。"
                    }
                    continuation.resume(
                        returning: GitCommandResult(
                            command: command,
                            standardOutput: String(decoding: output, as: UTF8.self),
                            standardError: errorText,
                            exitCode: finishedProcess.terminationStatus
                        )
                    )
                }

                do {
                    // 2. 使用匿名临时文件承接双路输出，避免管道缓冲导致的写端阻塞。
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    temporaryFiles.closeBoth()
                    continuation.resume(
                        returning: GitCommandResult(
                            command: command,
                            standardOutput: "",
                            standardError: error.localizedDescription,
                            exitCode: -1
                        )
                    )
                    return
                }

                // 3. 取消可能在注册与启动之间到达，启动后补一次检查。
                if state.cancelled, process.isRunning {
                    process.terminate()
                }

                // 4. 安排超时：先温和终止，短暂宽限后强制清理。
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + timeout,
                    execute: timeoutWorkItem
                )
            }
        } onCancel: {
            state.markCancelled()
            if process.isRunning {
                process.terminate()
            }
        }
    }

    /// 按 Shell 常见的引号规则拆分命令，但不会执行变量、管道或重定向。
    ///
    /// - Parameter input: 用户输入的完整命令文本。
    /// - Returns: 保留引号内空格的命令片段数组。
    private static func tokenizeCommandInput(_ input: String) throws -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: CommandQuote?
        var isEscaping = false
        var hasStartedToken = false

        // 1. 逐字符识别普通文本、引号内容和反斜杠转义。
        for character in input {
            if isEscaping {
                current.append(character)
                hasStartedToken = true
                isEscaping = false
                continue
            }
            switch quote {
            case .single:
                if character == "'" {
                    quote = nil
                } else {
                    current.append(character)
                }
            case .double:
                if character == "\"" {
                    quote = nil
                } else if character == "\\" {
                    isEscaping = true
                } else {
                    current.append(character)
                }
            case nil:
                if character.isWhitespace {
                    if hasStartedToken {
                        tokens.append(current)
                        current = ""
                        hasStartedToken = false
                    }
                } else if character == "'" {
                    quote = .single
                    hasStartedToken = true
                } else if character == "\"" {
                    quote = .double
                    hasStartedToken = true
                } else if character == "\\" {
                    isEscaping = true
                    hasStartedToken = true
                } else {
                    current.append(character)
                    hasStartedToken = true
                }
            }
        }

        // 2. 拒绝不完整输入，避免界面展示的命令与实际参数不一致。
        guard quote == nil else {
            throw GitLiteError.invalidCommand("引号没有闭合。")
        }
        guard !isEscaping else {
            throw GitLiteError.invalidCommand("命令末尾不能是未完成的转义字符。")
        }

        // 3. 保存最后一个片段，包括显式输入的空字符串参数。
        if hasStartedToken {
            tokens.append(current)
        }
        return tokens
    }

    /// 将参数格式化为便于复制阅读的 POSIX 命令片段。
    ///
    /// - Parameter arguments: 不包含 Git 可执行文件本身的参数数组。
    /// - Returns: 带 `git` 前缀的完整展示命令。
    private static func formattedCommand(arguments: [String]) -> String {
        let argumentsText = arguments
            .map(shellQuotedArgument)
            .joined(separator: " ")
        return argumentsText.isEmpty ? "git" : "git \(argumentsText)"
    }

    /// 为包含空格或特殊字符的单个参数添加安全引用。
    ///
    /// - Parameter argument: 原始 Git 参数。
    /// - Returns: 可复制阅读且不会丢失参数边界的文本。
    private static func shellQuotedArgument(_ argument: String) -> String {
        let safeCharacters = CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: "-_./:@%+=,")
        )
        if !argument.isEmpty,
           argument.unicodeScalars.allSatisfy({ safeCharacters.contains($0) }) {
            return argument
        }
        return "'\(argument.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// 校验 Git 命令结果。
    ///
    /// - Parameter result: Git 命令结果。
    /// - Returns: 成功命令的标准输出。
    private static func requireSuccess(_ result: GitCommandResult) throws -> String {
        guard result.exitCode == 0 else {
            let message = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitLiteError.commandFailed(
                command: result.command,
                message: message.isEmpty ? "退出码 \(result.exitCode)" : message
            )
        }
        return result.standardOutput
    }
}

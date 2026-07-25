import Foundation

/// 通过参数数组调用本机 Git，并将原始结果转换为界面模型。
struct GitService: Sendable {
    /// 读取仓库概要。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 当前分支、上游、领先/落后和变更数量。
    func readSummary(at repositoryURL: URL) async throws -> RepositorySummary {
        try await Task.detached(priority: .userInitiated) {
            // 1. 验证仓库并解析仓库根目录。
            let rootResult = Self.execute(arguments: ["rev-parse", "--show-toplevel"], in: repositoryURL)
            let rootPath = try Self.requireSuccess(rootResult)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rootPath.isEmpty else {
                throw GitLiteError.invalidRepository(repositoryURL.path)
            }

            // 2. 读取当前分支；分离头指针时退回短提交哈希。
            let branchResult = Self.execute(arguments: ["symbolic-ref", "--short", "-q", "HEAD"], in: repositoryURL)
            let isDetached = branchResult.exitCode != 0
            let currentBranch: String
            if isDetached {
                currentBranch = try Self.requireSuccess(
                    Self.execute(arguments: ["rev-parse", "--short", "HEAD"], in: repositoryURL)
                ).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                currentBranch = branchResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            // 3. 读取上游关系与领先/落后数量。
            let upstreamResult = Self.execute(
                arguments: ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
                in: repositoryURL
            )
            let upstream = upstreamResult.exitCode == 0
                ? upstreamResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            let counts = try Self.readAheadBehind(
                localReference: "HEAD",
                upstream: upstream,
                repositoryURL: repositoryURL
            )

            // 4. 统计真实工作区变更并返回概要。
            let status = try Self.requireSuccess(
                Self.execute(arguments: ["status", "--porcelain=v1"], in: repositoryURL)
            )
            let changedFiles = status.split(whereSeparator: \.isNewline).count
            let normalizedRoot = URL(fileURLWithPath: rootPath).standardizedFileURL
            return RepositorySummary(
                id: normalizedRoot.path,
                name: normalizedRoot.lastPathComponent,
                path: normalizedRoot.path,
                currentBranch: currentBranch,
                upstream: upstream,
                ahead: counts.ahead,
                behind: counts.behind,
                changedFiles: changedFiles,
                isDetached: isDetached
            )
        }.value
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
        try await Task.detached(priority: .userInitiated) {
            // 1. 读取本地分支和各自上游状态。
            let localBranches = try Self.readLocalBranches(repositoryURL: repositoryURL)

            // 2. 读取全部远程分支。
            let remoteBranches = try Self.readRemoteBranches(repositoryURL: repositoryURL)

            // 3. 读取标签和所有引用可达的最近提交。
            let tags = try Self.readTags(repositoryURL: repositoryURL)
            let commits = try Self.readCommits(
                repositoryURL: repositoryURL,
                reference: nil,
                path: nil,
                maxCount: 500
            )
            let headReachableCommitIDs = try Self.readHeadReachableCommitIDs(
                repositoryURL: repositoryURL
            )

            // 4. 读取工作区、暂存区、提交身份与可选忽略文件。
            let changes = try Self.readChanges(
                repositoryURL: repositoryURL,
                includeIgnored: includeIgnored
            )
            let authorName = Self.readOptionalConfig(
                key: "user.name",
                repositoryURL: repositoryURL
            )
            let authorEmail = Self.readOptionalConfig(
                key: "user.email",
                repositoryURL: repositoryURL
            )
            let myBranchIDs = Self.readMyBranchIDs(
                localBranches: localBranches,
                remoteBranches: remoteBranches,
                authorEmail: authorEmail,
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
                authorName: authorName,
                authorEmail: authorEmail
            )
        }.value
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
    ) -> Set<String> {
        guard let authorEmail = authorEmail?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !authorEmail.isEmpty else {
            return []
        }
        let normalizedEmail = authorEmail.lowercased()
        var branchIDs: Set<String> = []
        var localBranchNames: Set<String> = []

        // 1. Git 分支没有独立 creator 字段，因此读取每个本地引用最早的 Reflog 身份。
        for branch in localBranches {
            let result = execute(
                arguments: [
                    "reflog",
                    "show",
                    "--format=%gE",
                    "refs/heads/\(branch.name)"
                ],
                in: repositoryURL
            )
            guard result.exitCode == 0,
                  let creatorEmail = result.standardOutput
                    .split(whereSeparator: \.isNewline)
                    .last?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  creatorEmail.lowercased() == normalizedEmail else {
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
    ) throws -> Set<String> {
        let headResult = execute(
            arguments: ["rev-parse", "--verify", "--quiet", "HEAD"],
            in: repositoryURL
        )
        guard headResult.exitCode == 0 else {
            return []
        }
        let output = try requireSuccess(
            execute(arguments: ["rev-list", "HEAD"], in: repositoryURL)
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
        try await Task.detached(priority: .userInitiated) {
            try Self.readCommits(
                repositoryURL: repositoryURL,
                reference: reference,
                path: path,
                maxCount: maxCount
            )
        }.value
    }

    /// 执行任意 Git 子命令。
    ///
    /// - Parameters:
    ///   - arguments: 不含 `git` 本身的参数数组。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 命令退出码以及标准输出和错误输出。
    func run(arguments: [String], at repositoryURL: URL) async throws -> GitCommandResult {
        try await Task.detached(priority: .userInitiated) {
            guard !arguments.isEmpty else {
                throw GitLiteError.invalidCommand("请输入 Git 子命令。")
            }
            return Self.execute(arguments: arguments, in: repositoryURL)
        }.value
    }

    /// 读取某个文件的 Diff。
    ///
    /// - Parameters:
    ///   - change: 工作区文件变更。
    ///   - scope: 需要查看暂存区还是工作区部分。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 未着色的统一 Diff 文本。
    func readDiff(
        for change: WorkingTreeChange,
        scope: ChangeDiffScope,
        at repositoryURL: URL
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            if change.isIgnored {
                return "忽略文件不进入普通 Git Diff。"
            }
            if change.isUntracked {
                return "未跟踪文件尚未进入 Git 索引。暂存后即可查看完整 Diff。"
            }
            let arguments = scope == .staged
                ? ["diff", "--cached", "--no-ext-diff", "--no-color", "--", change.path]
                : ["diff", "--no-ext-diff", "--no-color", "--", change.path]
            return try Self.requireSuccess(Self.execute(arguments: arguments, in: repositoryURL))
        }.value
    }

    /// 读取本地分支与其上游状态。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 本地分支列表。
    private static func readLocalBranches(repositoryURL: URL) throws -> [GitBranch] {
        let format = "%(refname:short)%09%(HEAD)%09%(upstream:short)"
        let output = try requireSuccess(
            execute(arguments: ["for-each-ref", "--sort=-committerdate", "--format=\(format)", "refs/heads"], in: repositoryURL)
        )
        return try output
            .split(whereSeparator: \.isNewline)
            .map { line in
                let fields = String(line).components(separatedBy: "\t")
                let name = fields.indices.contains(0) ? fields[0] : ""
                let isCurrent = fields.indices.contains(1) && fields[1] == "*"
                let upstream = fields.indices.contains(2) && !fields[2].isEmpty ? fields[2] : nil
                let counts = try readAheadBehind(
                    localReference: name,
                    upstream: upstream,
                    repositoryURL: repositoryURL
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

    /// 读取远程分支。
    ///
    /// - Parameter repositoryURL: Git 仓库目录。
    /// - Returns: 已排除远程 HEAD 指针的分支列表。
    private static func readRemoteBranches(repositoryURL: URL) throws -> [GitBranch] {
        let output = try requireSuccess(
            execute(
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
    private static func readTags(repositoryURL: URL) throws -> [GitTag] {
        let output = try requireSuccess(
            execute(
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
    private static func readCommits(
        repositoryURL: URL,
        reference: String?,
        path: String?,
        maxCount: Int
    ) throws -> [GitCommit] {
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
        let result = execute(
            arguments: arguments,
            in: repositoryURL
        )
        if result.exitCode != 0 && result.standardError.contains("does not have any commits yet") {
            return []
        }
        let output = try requireSuccess(result)
        let formatter = ISO8601DateFormatter()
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
    ) throws -> [WorkingTreeChange] {
        var arguments = ["status", "--porcelain=v1", "-z", "--untracked-files=all"]
        if includeIgnored {
            arguments.append("--ignored=matching")
        }
        let output = try requireSuccess(
            execute(arguments: arguments, in: repositoryURL)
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
                    id: "\(path):\(status[0]):\(status[1])",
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

    /// 读取仓库作用域内可选 Git 配置。
    ///
    /// - Parameters:
    ///   - key: Git 配置键。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 非空配置值；键未配置时返回空。
    private static func readOptionalConfig(
        key: String,
        repositoryURL: URL
    ) -> String? {
        let result = execute(arguments: ["config", "--get", key], in: repositoryURL)
        guard result.exitCode == 0 else {
            return nil
        }
        let value = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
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
    ) throws -> (ahead: Int, behind: Int) {
        guard let upstream, !upstream.isEmpty else {
            return (0, 0)
        }
        let result = execute(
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

    /// 执行 Git 进程。
    ///
    /// - Parameters:
    ///   - arguments: 不含 git 可执行文件的参数。
    ///   - repositoryURL: Git 仓库目录。
    /// - Returns: 完整命令结果；调用方决定是否把非零退出码视为错误。
    private static func execute(arguments: [String], in repositoryURL: URL) -> GitCommandResult {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repositoryURL.path] + arguments
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["LC_ALL": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0"]
        ) { _, newValue in newValue }

        do {
            try process.run()
            let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return GitCommandResult(
                command: "git \(arguments.joined(separator: " "))",
                standardOutput: String(data: outputData, encoding: .utf8) ?? "",
                standardError: String(data: errorData, encoding: .utf8) ?? "",
                exitCode: process.terminationStatus
            )
        } catch {
            return GitCommandResult(
                command: "git \(arguments.joined(separator: " "))",
                standardOutput: "",
                standardError: error.localizedDescription,
                exitCode: -1
            )
        }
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

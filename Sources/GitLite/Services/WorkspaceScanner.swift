import Foundation

/// 表示一次工作区扫描得到的仓库与可见警告。
struct WorkspaceScanResult: Sendable {
    let repositories: [RepositorySummary]
    let warnings: [String]
}

/// 在选定目录内发现 Git 仓库。
struct WorkspaceScanner: Sendable {
    private let gitService = GitService()
    private let skippedDirectoryNames: Set<String> = [
        ".git", ".build", ".cache", ".idea", ".vscode",
        "build", "dist", "Library", "node_modules", "Pods", "target", "vendor"
    ]

    /// 扫描工作区并读取所有仓库概要。
    ///
    /// - Parameters:
    ///   - workspaceURL: 用户选择的工作区目录。
    ///   - maximumDepth: 递归发现仓库的最大目录深度。
    /// - Returns: 按仓库名称排序的真实仓库列表及未被静默吞掉的扫描警告。
    func scan(
        workspaceURL: URL,
        maximumDepth: Int = 6
    ) async throws -> WorkspaceScanResult {
        // 1. 验证工作区可读。
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspaceURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw GitLiteError.invalidWorkspace(workspaceURL.path)
        }

        // 2. 在限定深度内发现仓库根目录，避免扫描整个磁盘。
        let discovery = discoverRepositories(
            under: workspaceURL.standardizedFileURL,
            depth: 0,
            maximumDepth: max(1, maximumDepth)
        )

        // 3. 并发读取真实 Git 概要，并保留每个失败目录的真实错误。
        //    并发数设置上限：每个概要内部会串行执行多条 Git 命令，
        //    无上限的并发会在大工作区里同时压满进程与线程资源。
        var summaries: [RepositorySummary] = []
        var warnings = discovery.warnings
        let maximumConcurrentReads = 4
        await withTaskGroup(of: RepositorySummaryReadResult.self) { group in
            var pendingURLs = discovery.repositoryURLs.makeIterator()
            var inFlight = 0
            func addNextTask() {
                guard let repositoryURL = pendingURLs.next() else {
                    return
                }
                inFlight += 1
                group.addTask {
                    do {
                        return .success(
                            try await gitService.readSummary(at: repositoryURL)
                        )
                    } catch {
                        return .failure(
                            "\(repositoryURL.path)：\(error.localizedDescription)"
                        )
                    }
                }
            }
            for _ in 0..<maximumConcurrentReads {
                addNextTask()
            }
            while inFlight > 0 {
                guard let result = await group.next() else {
                    break
                }
                inFlight -= 1
                switch result {
                case .success(let summary):
                    summaries.append(summary)
                case .failure(let warning):
                    warnings.append(warning)
                }
                addNextTask()
            }
        }

        // 4. 返回稳定排序，方便用户快速定位仓库和排查警告。
        return WorkspaceScanResult(
            repositories: summaries.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            },
            warnings: warnings.sorted()
        )
    }

    /// 递归发现包含 `.git` 文件或目录的仓库。
    ///
    /// - Parameters:
    ///   - directoryURL: 当前扫描目录。
    ///   - depth: 当前递归深度。
    ///   - maximumDepth: 最大递归深度。
    /// - Returns: 去重后的仓库目录与无法读取的真实目录警告。
    private func discoverRepositories(
        under directoryURL: URL,
        depth: Int,
        maximumDepth: Int
    ) -> RepositoryDiscoveryResult {
        // 大目录树（尤其网络卷）的递归可能耗时较长，
        // 每层响应一次任务取消，让用户切换工作区时能尽快中止。
        guard !Task.isCancelled else {
            return RepositoryDiscoveryResult(repositoryURLs: [], warnings: [])
        }
        let gitMarker = directoryURL.appendingPathComponent(".git")
        if FileManager.default.fileExists(atPath: gitMarker.path) {
            return RepositoryDiscoveryResult(
                repositoryURLs: [directoryURL],
                warnings: []
            )
        }
        guard depth < maximumDepth else {
            return RepositoryDiscoveryResult(repositoryURLs: [], warnings: [])
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey]
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsPackageDescendants]
            )
        } catch {
            return RepositoryDiscoveryResult(
                repositoryURLs: [],
                warnings: ["\(directoryURL.path)：\(error.localizedDescription)"]
            )
        }
        var repositoryURLs: [URL] = []
        var warnings: [String] = []
        for childURL in children {
            let values: URLResourceValues
            do {
                values = try childURL.resourceValues(forKeys: keys)
            } catch {
                warnings.append("\(childURL.path)：\(error.localizedDescription)")
                continue
            }
            guard values.isDirectory == true,
                  values.isSymbolicLink != true else {
                continue
            }
            // 隐藏目录和命中跳过名单的目录不再向下递归，但先检查其
            // 本身是否就是仓库根，避免 .dotfiles、build、vendor 等
            // 名称的合法仓库被静默忽略。
            if values.isHidden == true
                || skippedDirectoryNames.contains(childURL.lastPathComponent) {
                let marker = childURL.appendingPathComponent(".git")
                if FileManager.default.fileExists(atPath: marker.path) {
                    repositoryURLs.append(childURL)
                }
                continue
            }
            let childResult = discoverRepositories(
                under: childURL,
                depth: depth + 1,
                maximumDepth: maximumDepth
            )
            repositoryURLs.append(contentsOf: childResult.repositoryURLs)
            warnings.append(contentsOf: childResult.warnings)
        }
        return RepositoryDiscoveryResult(
            repositoryURLs: repositoryURLs,
            warnings: warnings
        )
    }
}

/// 表示递归目录发现阶段的中间结果。
private struct RepositoryDiscoveryResult: Sendable {
    let repositoryURLs: [URL]
    let warnings: [String]
}

/// 表示单个仓库概要读取结果。
private enum RepositorySummaryReadResult: Sendable {
    case success(RepositorySummary)
    case failure(String)
}

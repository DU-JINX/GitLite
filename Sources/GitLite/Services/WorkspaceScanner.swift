import Foundation

/// 在选定目录内发现 Git 仓库。
struct WorkspaceScanner: Sendable {
    private let gitService = GitService()
    private let skippedDirectoryNames: Set<String> = [
        ".git", ".build", ".cache", ".idea", ".vscode",
        "build", "dist", "Library", "node_modules", "Pods", "target", "vendor"
    ]

    /// 扫描工作区并读取所有仓库概要。
    ///
    /// - Parameter workspaceURL: 用户选择的工作区目录。
    /// - Returns: 按仓库名称排序的真实仓库列表。
    func scan(workspaceURL: URL) async throws -> [RepositorySummary] {
        // 1. 验证工作区可读。
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspaceURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw GitLiteError.invalidWorkspace(workspaceURL.path)
        }

        // 2. 在限定深度内发现仓库根目录，避免扫描整个磁盘。
        let repositoryURLs = discoverRepositories(
            under: workspaceURL.standardizedFileURL,
            depth: 0,
            maximumDepth: 2
        )

        // 3. 并发读取真实 Git 概要，单个无效目录不会伪造数据。
        var summaries: [RepositorySummary] = []
        await withTaskGroup(of: RepositorySummary?.self) { group in
            for repositoryURL in repositoryURLs {
                group.addTask {
                    try? await gitService.readSummary(at: repositoryURL)
                }
            }
            for await summary in group {
                if let summary {
                    summaries.append(summary)
                }
            }
        }

        // 4. 返回稳定排序，方便用户快速定位仓库。
        return summaries.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// 递归发现包含 `.git` 文件或目录的仓库。
    ///
    /// - Parameters:
    ///   - directoryURL: 当前扫描目录。
    ///   - depth: 当前递归深度。
    ///   - maximumDepth: 最大递归深度。
    /// - Returns: 去重后的仓库目录。
    private func discoverRepositories(
        under directoryURL: URL,
        depth: Int,
        maximumDepth: Int
    ) -> [URL] {
        let gitMarker = directoryURL.appendingPathComponent(".git")
        if FileManager.default.fileExists(atPath: gitMarker.path) {
            return [directoryURL]
        }
        guard depth < maximumDepth else {
            return []
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey]
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }
        return children.flatMap { childURL -> [URL] in
            let values = try? childURL.resourceValues(forKeys: keys)
            guard values?.isDirectory == true,
                  values?.isHidden != true,
                  values?.isSymbolicLink != true,
                  !skippedDirectoryNames.contains(childURL.lastPathComponent) else {
                return []
            }
            return discoverRepositories(
                under: childURL,
                depth: depth + 1,
                maximumDepth: maximumDepth
            )
        }
    }
}

import Foundation

/// 表示错误通知默认展示的友好文案与可展开的原始详情。
struct GitErrorNoticeContent: Equatable {
    let title: String
    let summary: String
    let details: String?
}

/// 将 Git 原始错误转换为面向用户的中文提示，同时保留完整诊断信息。
enum GitErrorNoticeFormatter {
    /// 生成错误通知内容。
    ///
    /// - Parameter error: 视图模型记录的完整错误文本。
    /// - Returns: 默认展示的标题、摘要和可选原始详情。
    static func content(for error: String) -> GitErrorNoticeContent {
        let normalizedError = error.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        // 1. 优先识别切换分支时可能覆盖本地文件的常见错误。
        if let conflict = branchSwitchConflict(from: normalizedError) {
            return conflict
        }

        // 2. 推送非快进拒绝需要先合并远端，不要引导用户重复点击或强制推送。
        if let rejection = pushHistoryRejection(from: normalizedError) {
            return rejection
        }

        // 3. 应用自身生成的中文校验提示可以直接展示，无需二次包装。
        guard isCommandFailure(normalizedError) else {
            return GitErrorNoticeContent(
                title: "操作未完成",
                summary: normalizedError,
                details: normalizedError.count > 120
                    || normalizedError.contains("\n")
                    ? normalizedError
                    : nil
            )
        }

        // 4. 未识别的 Git 错误不猜测原因，只收起原始输出并提示查看详情。
        return GitErrorNoticeContent(
            title: "Git 命令执行失败",
            summary: "Git 未能完成这次操作。原始错误信息已保留，可展开查看或复制。",
            details: normalizedError
        )
    }

    /// 识别远端历史尚未合入导致的推送拒绝，避免误判权限、网络或服务端钩子错误。
    ///
    /// - Parameter error: 包含命令及 Git 原始输出的完整错误文本。
    /// - Returns: 确认是非快进推送拒绝时返回友好提示，其余情况返回空。
    private static func pushHistoryRejection(from error: String) -> GitErrorNoticeContent? {
        guard let separator = error.range(of: " 执行失败：") else { return nil }
        let command = error[..<separator.lowerBound]
        guard command == "git push" || command.hasPrefix("git push ") else { return nil }
        let isHistoryRejection = error[separator.upperBound...]
            .components(separatedBy: .newlines)
            .contains { line in
                line.contains("[rejected]")
                    && (line.contains("(fetch first)") || line.contains("(non-fast-forward)"))
            }
        guard isHistoryRejection else { return nil }
        return GitErrorNoticeContent(
            title: "推送被拒绝：需要先合并远端更新",
            summary: "远端有未合入的提交，Git 已拒绝这次推送以保护远端历史。请先拉取（合并），解决可能的冲突并完成提交，再推送；不要强推覆盖远端。",
            details: error
        )
    }

    /// 识别切换分支时本地文件可能被覆盖的错误。
    ///
    /// - Parameter error: 视图模型记录的完整错误文本。
    /// - Returns: 命中时返回友好提示，否则返回 `nil`。
    private static func branchSwitchConflict(
        from error: String
    ) -> GitErrorNoticeContent? {
        let lowercaseError = error.lowercased()
        let hasCheckoutConflict = lowercaseError.contains(
            "would be overwritten by checkout"
        )
        guard hasCheckoutConflict else {
            return nil
        }

        let isUntrackedConflict = lowercaseError.contains(
            "untracked working tree files would be overwritten by checkout"
        )
        let affectedFiles = checkoutConflictFiles(from: error)
        let fileSummary = affectedFileSummary(
            files: affectedFiles,
            isUntracked: isUntrackedConflict
        )
        let advice = isUntrackedConflict
            ? "请先移动这些文件，或将它们加入提交或搁置后再重新切换。"
            : "请先提交或搁置修改，再重新切换分支。"

        return GitErrorNoticeContent(
            title: "无法切换分支",
            summary: "\(fileSummary)Git 已取消切换，以免覆盖你的内容。\n\(advice)",
            details: error
        )
    }

    /// 从 Git checkout 冲突输出中提取受影响的仓库相对路径。
    ///
    /// - Parameter error: 包含 Git 原始输出的完整错误文本。
    /// - Returns: 按首次出现顺序去重后的文件路径。
    private static func checkoutConflictFiles(from error: String) -> [String] {
        var isReadingFiles = false
        var files: [String] = []
        var seenFiles: Set<String> = []

        // 1. 每个冲突说明块都以 overwritten by checkout 标记开始。
        for rawLine in error.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowercaseLine = line.lowercased()
            if lowercaseLine.contains("would be overwritten by checkout:") {
                isReadingFiles = true
                continue
            }
            guard isReadingFiles else {
                continue
            }

            // 2. Git 的说明、下一段错误或终止标记都意味着当前文件列表结束。
            if line.isEmpty
                || lowercaseLine.hasPrefix("please ")
                || lowercaseLine.hasPrefix("error:")
                || lowercaseLine.hasPrefix("fatal:")
                || lowercaseLine == "aborting" {
                isReadingFiles = false
                continue
            }

            // 3. 同一路径可能因 Git 分段说明而重复，只保留首次出现。
            if seenFiles.insert(line).inserted {
                files.append(line)
            }
        }
        return files
    }

    /// 生成受影响文件的紧凑中文摘要。
    ///
    /// - Parameters:
    ///   - files: Git 输出中提取的仓库相对路径。
    ///   - isUntracked: 是否为未跟踪文件冲突。
    /// - Returns: 可直接拼接到保护性说明前的摘要。
    private static func affectedFileSummary(
        files: [String],
        isUntracked: Bool
    ) -> String {
        let fileKind = isUntracked ? "未跟踪文件" : "文件包含未提交修改"
        guard !files.isEmpty else {
            return "当前工作区的内容与目标分支冲突，"
        }

        let visibleFiles = files
            .prefix(2)
            .map(displayFileName)
            .joined(separator: "、")
        let omittedCount = files.count - min(files.count, 2)
        let omittedSummary = omittedCount > 0 ? " 等 \(files.count) 个文件" : ""
        return "当前有 \(files.count) 个\(fileKind)：\(visibleFiles)\(omittedSummary)。"
    }

    /// 生成适合通知摘要展示的短文件名。
    ///
    /// - Parameter path: Git 输出中的仓库相对路径。
    /// - Returns: 路径末尾的文件名；无法提取时返回原始路径。
    private static func displayFileName(for path: String) -> String {
        let fileName = URL(fileURLWithPath: path).lastPathComponent
        return fileName.isEmpty ? path : fileName
    }

    /// 判断错误是否来自 Git 命令非零退出码。
    ///
    /// - Parameter error: 视图模型记录的完整错误文本。
    /// - Returns: 包含统一命令失败前缀时返回 `true`。
    private static func isCommandFailure(_ error: String) -> Bool {
        error.contains(" 执行失败：")
    }
}

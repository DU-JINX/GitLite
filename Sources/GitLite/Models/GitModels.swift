import Foundation
import SwiftUI

/// 表示应用支持的界面主题。
enum ThemeMode: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark:
            return "黑色"
        case .light:
            return "白色"
        }
    }

    var icon: String {
        switch self {
        case .dark:
            return "moon.fill"
        case .light:
            return "sun.max.fill"
        }
    }

    var colorScheme: ColorScheme {
        switch self {
        case .dark:
            return .dark
        case .light:
            return .light
        }
    }
}

/// 表示主工作区当前打开的功能页。
enum WorkspaceTab: String, CaseIterable, Identifiable {
    case log
    case changes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .log:
            return "日志"
        case .changes:
            return "变更"
        }
    }
}

/// 表示 IDEA 风格日志的日期筛选范围。
enum GitLogDateFilter: String, CaseIterable, Identifiable {
    case all
    case today
    case week
    case month
    case year

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "所有日期"
        case .today:
            return "今天"
        case .week:
            return "最近 7 天"
        case .month:
            return "最近 30 天"
        case .year:
            return "最近一年"
        }
    }

    /// 计算当前筛选对应的最早提交时间。
    ///
    /// - Parameter now: 作为计算基准的当前时间。
    /// - Returns: 全部日期返回空，其余范围返回起始时间。
    func cutoffDate(relativeTo now: Date = Date()) -> Date? {
        let calendar = Calendar.current
        switch self {
        case .all:
            return nil
        case .today:
            return calendar.startOfDay(for: now)
        case .week:
            return calendar.date(byAdding: .day, value: -7, to: now)
        case .month:
            return calendar.date(byAdding: .day, value: -30, to: now)
        case .year:
            return calendar.date(byAdding: .year, value: -1, to: now)
        }
    }
}

/// 表示日志表格的时间排序方向。
enum GitLogSortOrder: String, CaseIterable, Identifiable {
    case newestFirst
    case oldestFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newestFirst:
            return "最新在前"
        case .oldestFirst:
            return "最早在前"
        }
    }
}

/// 表示仓库中尚未结束的 Git 操作。
enum RepositoryOperationState: String, Hashable, Sendable {
    case merge
    case rebase
    case cherryPick
    case revert

    /// 生成适合放在仓库状态区的操作说明。
    ///
    /// - Parameter currentBranch: 当前仓库分支。
    /// - Returns: 包含当前分支的中文操作状态。
    func statusText(currentBranch: String) -> String {
        switch self {
        case .merge:
            return "正在合并 \(currentBranch)"
        case .rebase:
            return "正在变基 \(currentBranch)"
        case .cherryPick:
            return "正在遴选提交到 \(currentBranch)"
        case .revert:
            return "正在还原提交到 \(currentBranch)"
        }
    }
}

/// 表示 Git 仓库的轻量概要信息。
struct RepositorySummary: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let currentBranch: String
    let upstream: String?
    let remoteNames: [String]
    let ahead: Int
    let behind: Int
    let changedFiles: Int
    let conflictedFiles: Int
    let operationState: RepositoryOperationState?
    let isDetached: Bool
    let hasCommits: Bool

    /// 返回当前仓库适合用于首次推送的远程名。
    ///
    /// - Returns: 优先返回上游远程或 origin；仅有一个远程时返回该远程，否则返回空。
    var preferredPushRemote: String? {
        if let upstreamRemote = upstream?
            .split(separator: "/", maxSplits: 1)
            .first
            .map(String.init),
           !upstreamRemote.isEmpty,
           remoteNames.contains(upstreamRemote) {
            // 上游对应的远程可能已被删除，只有仍然存在时才可用于推送。
            return upstreamRemote
        }
        if remoteNames.contains("origin") {
            return "origin"
        }
        return remoteNames.count == 1 ? remoteNames[0] : nil
    }

    var syncLabel: String {
        if ahead == 0 && behind == 0 {
            return upstream == nil ? "无上游" : "已同步"
        }
        if ahead > 0 && behind > 0 {
            return "↑ \(ahead)  ↓ \(behind)"
        }
        if ahead > 0 {
            return "↑ \(ahead)"
        }
        return "↓ \(behind)"
    }
}

/// 表示本地或远程分支。
struct GitBranch: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isCurrent: Bool
    let isRemote: Bool
    let upstream: String?
    let ahead: Int
    let behind: Int

    var statusText: String {
        guard !isRemote else {
            return "远程"
        }
        guard upstream != nil else {
            return "无上游"
        }
        if ahead == 0 && behind == 0 {
            return "已同步"
        }
        if ahead > 0 && behind > 0 {
            return "↑ \(ahead)  ↓ \(behind)"
        }
        if ahead > 0 {
            return "↑ \(ahead)"
        }
        return "↓ \(behind)"
    }
}

/// 表示分支与当前工作树之间的只读 Diff 结果。
struct GitBranchComparison: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let content: String
    let isLoading: Bool
}

/// 表示仓库中的 Git 标签。
struct GitTag: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let targetHash: String
}

/// 表示一条 Git 提交记录。
struct GitCommit: Identifiable, Hashable, Sendable {
    let id: String
    let shortHash: String
    let parentHashes: [String]
    let author: String
    let authoredAt: Date?
    let decorations: [String]
    let subject: String
}

/// 表示工作区中的一个文件变更。
struct WorkingTreeChange: Identifiable, Hashable, Sendable {
    let id: String
    let path: String
    let indexStatus: Character
    let workTreeStatus: Character
    let originalPath: String?

    var hasStagedChanges: Bool {
        indexStatus != " " && indexStatus != "?" && indexStatus != "!"
    }

    var hasUnstagedChanges: Bool {
        workTreeStatus != " " && workTreeStatus != "?" && workTreeStatus != "!"
    }

    var isUntracked: Bool {
        indexStatus == "?" && workTreeStatus == "?"
    }

    var isIgnored: Bool {
        indexStatus == "!" && workTreeStatus == "!"
    }

    /// 是否处于合并冲突（unmerged）状态。
    ///
    /// 对应 porcelain 的 DD、AU、UD、UA、DU、AA、UU 组合。
    var isConflicted: Bool {
        indexStatus == "U"
            || workTreeStatus == "U"
            || (indexStatus == "A" && workTreeStatus == "A")
            || (indexStatus == "D" && workTreeStatus == "D")
    }

    var statusText: String {
        if isIgnored {
            return "已忽略"
        }
        if isUntracked {
            return "未跟踪"
        }
        if isConflicted {
            return "冲突"
        }
        if indexStatus == "A" {
            return "新增"
        }
        if indexStatus == "D" || workTreeStatus == "D" {
            return "删除"
        }
        if indexStatus == "R" || workTreeStatus == "R" {
            return "重命名"
        }
        if hasStagedChanges && workTreeStatus != " " {
            return "已暂存 · 有修改"
        }
        return hasStagedChanges ? "已暂存" : "已修改"
    }
}

/// 表示同一文件需要查看的 Git Diff 范围。
enum ChangeDiffScope: String, Sendable {
    case staged
    case unstaged
}

/// 表示所选仓库的完整详情。
struct RepositoryDetails: Sendable {
    let localBranches: [GitBranch]
    let remoteBranches: [GitBranch]
    let myBranchIDs: Set<String>
    let tags: [GitTag]
    let commits: [GitCommit]
    let headReachableCommitIDs: Set<String>
    let changes: [WorkingTreeChange]
    let authorName: String?
    let authorEmail: String?
}

/// 表示一次 Git 命令的执行结果。
struct GitCommandResult: Sendable {
    let command: String
    let standardOutput: String
    let standardError: String
    let exitCode: Int32

    var displayOutput: String {
        let combined = [standardOutput, standardError]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
        return combined.isEmpty ? "命令执行完成，没有输出。" : combined
    }
}

/// 表示底部 Git 终端中的一次命令执行记录。
struct GitTerminalEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let repositoryName: String
    let command: String
    let startedAt: Date
    var output: String
    var exitCode: Int32?
    /// 输出内容版本号；每次写入递增。回车进度行会原地等长覆盖文本，
    /// 视图必须观察版本号而非长度才能感知这类变化。
    var revision: Int = 0

    /// 当前命令是否仍在执行。
    var isRunning: Bool {
        exitCode == nil
    }
}

/// 定义 GitLite 可展示的错误。
enum GitLiteError: LocalizedError {
    case invalidWorkspace(String)
    case invalidRepository(String)
    case invalidCommand(String)
    case commandFailed(command: String, message: String)
    case commandCancelled(String)
    case commandTimedOut(String)

    var errorDescription: String? {
        switch self {
        case .invalidWorkspace(let path):
            return "无法读取工作区：\(path)"
        case .invalidRepository(let path):
            return "不是有效的 Git 仓库：\(path)"
        case .invalidCommand(let message):
            return "Git 命令格式错误：\(message)"
        case .commandFailed(let command, let message):
            return "\(command) 执行失败：\(message)"
        case .commandCancelled(let command):
            return "\(command) 已终止。"
        case .commandTimedOut(let command):
            return "\(command) 超过 120 秒，已自动终止。"
        }
    }
}

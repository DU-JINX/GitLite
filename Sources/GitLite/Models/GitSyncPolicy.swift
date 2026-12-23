import Foundation

/// 统一普通同步的历史保留策略与未完成操作保护；显式变基不受拉取策略影响。
enum GitSyncPolicy {
    /// 普通拉取允许快进或创建合并提交，不受用户全局 rebase/ff-only 配置影响。
    static let pullArguments = ["pull", "--no-rebase", "--ff", "--autostash", "--no-edit"]

    /// 判断命令执行前是否必须确认仓库没有冲突或未完成操作。
    ///
    /// - Parameter arguments: 不包含 Git 可执行文件本身的参数数组。
    /// - Returns: 同步、切换分支或直接更新本地分支引用时返回 `true`；普通获取不受限。
    static func requiresIdleRepository(for arguments: [String]) -> Bool {
        switch arguments.first {
        case "pull", "push", "switch":
            return true
        case "fetch":
            // “更新其他本地分支”直接写入本地引用，普通 fetch 只刷新远程跟踪引用。
            return arguments.dropFirst(2).contains { argument in
                let parts = argument.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { return false }
                let destination = parts[1]
                return !destination.hasPrefix("refs/") || destination.hasPrefix("refs/heads/")
            }
        default:
            return false
        }
    }

    /// 根据真实仓库概要生成同步阻止原因，不把普通未提交修改误认为冲突。
    ///
    /// - Parameter repository: 当前仓库的分支、操作状态和冲突数量。
    /// - Returns: 需要先完成或退出当前操作时返回中文提示，否则返回空。
    static func blockingReason(for repository: RepositorySummary) -> String? {
        if let operation = repository.operationState {
            let conflicts = repository.conflictedFiles > 0
                ? "，还有 \(repository.conflictedFiles) 个冲突文件"
                : "，即使冲突已解决，该操作仍未结束"
            return "\(operation.statusText(currentBranch: repository.currentBranch))\(conflicts)。请先完成或中止当前操作，再拉取、推送或切换分支。"
        }
        if repository.conflictedFiles > 0 {
            return "当前还有 \(repository.conflictedFiles) 个冲突文件。请先解决冲突并标记已解决，再拉取、推送或切换分支。"
        }
        return nil
    }

    /// 比较界面确认的分支与 Git 执行前状态，防止过期操作写错目标。
    /// - Parameters:
    ///   - expected: 发起操作时绑定的仓库与分支。
    ///   - current: 执行前的真实摘要。
    ///   - afterCommit: 是否允许本次提交移动 HEAD。
    /// - Returns: 无返回值，目标变化时抛出操作中止错误。
    static func validateTarget(
        expected: RepositorySummary, current: RepositorySummary, afterCommit: Bool = false
    ) throws {
        guard expected.id == current.id, expected.isDetached == current.isDetached,
              expected.currentBranch == current.currentBranch,
              expected.upstream == current.upstream, expected.remoteNames == current.remoteNames,
              expected.pushRemote == current.pushRemote, expected.pushTrackingRef == current.pushTrackingRef,
              afterCommit ? current.hasCommits : expected.headID == current.headID else {
            throw GitLiteError.operationBlocked("当前分支、提交或上游已变化，操作已中止。请刷新并重新确认目标。")
        }
    }

    /// 检查拉取后的真实状态，覆盖自动暂存恢复冲突但 Git 退出码仍为零的情况。
    ///
    /// - Parameters:
    ///   - arguments: 刚执行成功的 Git 参数数组。
    ///   - repository: 命令执行后重新读取的仓库概要。
    /// - Returns: 拉取仍有待处理状态时返回提示，其余情况返回空。
    static func completionWarning(
        for arguments: [String],
        repository: RepositorySummary
    ) -> String? {
        guard arguments.first == "pull", let reason = blockingReason(for: repository) else {
            return nil
        }
        return "拉取命令已执行，但仓库尚未恢复到可同步状态。\(reason)请查看终端中的合并及自动暂存恢复输出。"
    }
}

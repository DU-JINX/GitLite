namespace GitLite.Windows.Models;

/// <summary>
/// 工作区内单个 Git 仓库的摘要。
/// </summary>
public sealed record RepositorySummary(
    string Name,
    string Path,
    string Branch,
    int ChangeCount,
    int Ahead,
    int Behind);

/// <summary>
/// Git 工作区中的文件变更。
/// </summary>
public sealed record WorkingTreeChange(
    string Path,
    char IndexStatus,
    char WorkTreeStatus,
    string? OriginalPath)
{
    public bool HasStagedChanges => IndexStatus is not ' ' and not '?';
    public bool HasUnstagedChanges => WorkTreeStatus is not ' ';
    public bool IsUntracked => IndexStatus == '?' && WorkTreeStatus == '?';
    public string StatusLabel => IsUntracked
        ? "未跟踪"
        : HasStagedChanges && HasUnstagedChanges
            ? $"已暂存 {IndexStatus} · 未暂存 {WorkTreeStatus}"
            : HasStagedChanges
                ? $"已暂存 {IndexStatus}"
                : $"未暂存 {WorkTreeStatus}";
}

/// <summary>
/// Git 分支信息。
/// </summary>
public sealed record BranchInfo(string Name, bool IsCurrent, bool IsRemote)
{
    public string DisplayName => IsCurrent ? $"● {Name}" : Name;
    public string KindLabel => IsRemote ? "远程" : "本地";
}

/// <summary>
/// Git 提交日志条目。
/// </summary>
public sealed record CommitInfo(
    string Hash,
    string ShortHash,
    string Author,
    DateTimeOffset AuthoredAt,
    string Subject)
{
    public string DisplayTime => AuthoredAt.ToLocalTime().ToString("yyyy-MM-dd HH:mm");
}

/// <summary>
/// 一次 Git 进程调用的完整结果。
/// </summary>
public sealed record GitResult(
    string Command,
    string StandardOutput,
    string StandardError,
    int ExitCode)
{
    public bool IsSuccess => ExitCode == 0;
    public string CombinedOutput => string.Join(
        Environment.NewLine,
        new[] { StandardOutput.TrimEnd(), StandardError.TrimEnd() }.Where(value => value.Length > 0));
}

/// <summary>
/// 当前仓库一次刷新得到的完整界面数据。
/// </summary>
public sealed record RepositoryDetails(
    RepositorySummary Summary,
    IReadOnlyList<WorkingTreeChange> Changes,
    IReadOnlyList<BranchInfo> Branches,
    IReadOnlyList<CommitInfo> Commits);

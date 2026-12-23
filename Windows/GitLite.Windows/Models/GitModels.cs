using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;

namespace GitLite.Windows.Models;

/// <summary>
/// 工作区内单个 Git 仓库的完整摘要。
/// </summary>
public sealed record RepositorySummary(
    string Name,
    string Path,
    string Branch,
    string? Upstream,
    string? PushRemote,
    string? PushTrackingRef,
    IReadOnlyList<string> RemoteNames,
    int ChangeCount,
    int? Ahead,
    int? Behind,
    bool IsDetached,
    bool HasCommits,
    string? HeadId,
    string? SyncError,
    bool IsFavorite = true)
{
    public bool HasIncoming => Behind > 0;
    public bool HasOutgoing => Ahead > 0;
    public bool HasSyncError => SyncError is not null;
    public string SyncLabel => SyncError ?? (Ahead == 0 && Behind == 0
        ? Upstream is null ? "无上游" : "已同步"
        : Ahead > 0 && Behind > 0
            ? $"领先 {Ahead} · 落后 {Behind}"
            : Ahead > 0 ? $"领先 {Ahead}" : $"落后 {Behind}");

    public string GroupName => IsFavorite ? "收藏项目" : "未收藏项目";
}

/// <summary>
/// Git 工作区中的文件变更。
/// </summary>
public sealed record WorkingTreeChange(
    string Path,
    char IndexStatus,
    char WorkTreeStatus,
    string? OriginalPath)
{
    /// <summary>索引重命名同时处理两个路径，复制仅处理新文件。</summary>
    public string[] StagedPaths => IndexStatus == 'R' && OriginalPath is not null && OriginalPath != Path
        ? [Path, OriginalPath] : [Path];

    public bool HasStagedChanges => IndexStatus is not ' ' and not '?' and not '!';
    public bool HasUnstagedChanges => WorkTreeStatus is not ' ' and not '!';
    public bool IsUntracked => IndexStatus == '?' && WorkTreeStatus == '?';
    public bool IsIgnored => IndexStatus == '!' && WorkTreeStatus == '!';
    public bool IsConflicted => IndexStatus == 'U' || WorkTreeStatus == 'U' ||
                                (IndexStatus == 'A' && WorkTreeStatus == 'A') ||
                                (IndexStatus == 'D' && WorkTreeStatus == 'D');

    public string StatusLabel => IsIgnored
        ? "已忽略"
        : IsUntracked
            ? "未跟踪"
            : IsConflicted
                ? "冲突"
                : IndexStatus == 'A'
                    ? "新增"
                    : IndexStatus == 'D' || WorkTreeStatus == 'D'
                        ? "删除"
                        : IndexStatus == 'R' || WorkTreeStatus == 'R'
                            ? "重命名"
                            : HasStagedChanges && WorkTreeStatus != ' '
                                ? "已暂存 · 有修改"
                                : HasStagedChanges ? "已暂存" : "已修改";

    public string FileName => System.IO.Path.GetFileName(Path);
    public string DirectoryName => System.IO.Path.GetDirectoryName(Path)?.Replace('\\', '/') ?? string.Empty;
}

/// <summary>将用户选择的仓库、文件及区域绑定到同一个撤销确认。</summary>
public sealed record DiscardPlan(RepositorySummary Repository, WorkingTreeChange Change, ChangeDiffScope Scope)
{
    public bool RemovesFile => Change.IsUntracked || Change.IsIgnored ||
        Scope == ChangeDiffScope.Staged && (!Repository.HasCommits || Change.IndexStatus is 'A' or 'C' or 'R');

    /// <summary>列出将删除、覆盖或恢复的全部路径。无参数。</summary>
    /// <returns>与实际撤销命令一致的确认文本。</returns>
    public string Confirmation()
    {
        if (Change.IsUntracked || Change.IsIgnored)
            return $"{Change.Path} 将被永久删除。若为目录，其中的内容也会删除，Git 无法恢复。继续吗？";
        if (Scope == ChangeDiffScope.Unstaged)
            return $"将撤销 {Change.Path} 的工作区修改，暂存内容保留。继续吗？";
        if (!RemovesFile)
            return $"将把 {Change.Path} 的暂存区和工作区修改都恢复到 HEAD。继续吗？";
        var restore = Change.StagedPaths.Length == 2 ? $"同时将 {Change.OriginalPath} 恢复到 HEAD。" : "";
        return $"{Change.Path} 将从暂存区和工作区删除，未提交的编辑会丢失。{restore}如需保留文件，请改用取消暂存。继续吗？";
    }
}

/// <summary>
/// 变更预览读取暂存区还是工作区内容。
/// </summary>
public enum ChangeDiffScope
{
    Staged,
    Unstaged
}

/// <summary>
/// macOS 变更工具窗中的状态、模块、目录和文件节点种类。
/// </summary>
public enum ChangeTreeNodeKind
{
    Section,
    Module,
    Folder,
    File
}

/// <summary>
/// 可展开的工作区变更树节点。
/// </summary>
public sealed class ChangeTreeNode : INotifyPropertyChanged
{
    private bool _isExpanded = true;
    private bool _isSelected;

    public event PropertyChangedEventHandler? PropertyChanged;

    public string Id { get; init; } = string.Empty;
    public string Name { get; init; } = string.Empty;
    public string SecondaryText { get; init; } = string.Empty;
    public ChangeTreeNodeKind Kind { get; init; }
    public ChangeDiffScope Scope { get; init; }
    public WorkingTreeChange? Change { get; init; }
    public bool AllowsStaging { get; init; }
    public bool IsChecked { get; init; }
    public bool IsConflict { get; init; }
    public ObservableCollection<ChangeTreeNode> Children { get; } = [];
    public bool IsFile => Kind == ChangeTreeNodeKind.File;
    public bool IsSection => Kind == ChangeTreeNodeKind.Section;
    public bool IsFolder => Kind is ChangeTreeNodeKind.Module or ChangeTreeNodeKind.Folder;
    public bool CanToggleStaging => AllowsStaging && (IsSection || IsFile);

    public bool IsExpanded
    {
        get => _isExpanded;
        set
        {
            if (_isExpanded == value)
            {
                return;
            }
            _isExpanded = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsExpanded)));
        }
    }

    public bool IsSelected
    {
        get => _isSelected;
        set
        {
            if (_isSelected == value)
            {
                return;
            }
            _isSelected = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsSelected)));
        }
    }
}

/// <summary>
/// Git 本地或远程分支信息。
/// </summary>
public sealed record BranchInfo(
    string Name,
    bool IsCurrent,
    bool IsRemote,
    string? Upstream,
    int? Ahead,
    int? Behind,
    string AuthorEmail,
    bool IsFavorite = false)
{
    public string Id => $"{(IsRemote ? "remote" : "local")}:{Name}";
    public string DisplayName => Name;
    public string KindLabel => IsRemote ? "远程" : "本地";
    public string StatusText => IsRemote
        ? "远程"
        : Upstream is null
            ? "无上游"
            : Ahead is null || Behind is null
                ? $"无法读取上游 {Upstream} 的跟踪状态"
                : Ahead == 0 && Behind == 0
                ? "已同步"
                : Ahead > 0 && Behind > 0
                    ? $"领先 {Ahead} · 落后 {Behind}"
                    : Ahead > 0 ? $"领先 {Ahead}" : $"落后 {Behind}";
}

/// <summary>
/// Git 标签信息。
/// </summary>
public sealed record TagInfo(string Name, string TargetHash)
{
    public string Id => $"tag:{Name}";
}

/// <summary>
/// 一行提交图谱中的输入、节点和父提交输出轨道。
/// </summary>
public sealed record CommitGraphLayout(
    IReadOnlyList<string> TopLanes,
    IReadOnlyList<int> TopLaneColors,
    IReadOnlyList<string> BottomLanes,
    IReadOnlyList<int> BottomLaneColors,
    int NodeLane,
    int NodeColor,
    IReadOnlyList<int> ParentLanes,
    IReadOnlyList<int> ParentColors)
{
    public int LaneCount => Math.Max(TopLanes.Count, BottomLanes.Count);
}

/// <summary>
/// Git 提交日志条目。
/// </summary>
public sealed record CommitInfo(
    string Hash,
    string ShortHash,
    IReadOnlyList<string> ParentHashes,
    string Author,
    DateTimeOffset AuthoredAt,
    IReadOnlyList<string> Decorations,
    string Subject)
{
    public CommitGraphLayout? GraphLayout { get; init; }
    public bool HasDecorations => Decorations.Count > 0;

    public string DecorationSummary
    {
        get
        {
            var head = Decorations.FirstOrDefault(value => value.StartsWith("HEAD -> ", StringComparison.Ordinal));
            var local = head?.Replace("HEAD -> ", string.Empty, StringComparison.Ordinal)
                        ?? Decorations.FirstOrDefault(value => !value.StartsWith("tag: ", StringComparison.Ordinal));
            if (local is null)
            {
                return Decorations.FirstOrDefault()?.Replace("tag: ", string.Empty, StringComparison.Ordinal) ?? string.Empty;
            }
            var pairedRemote = Decorations.FirstOrDefault(value => value.EndsWith($"/{local}", StringComparison.Ordinal));
            return pairedRemote is null ? local : $"{pairedRemote.Split('/')[0]} & {local}";
        }
    }

    public string DisplayTime
    {
        get
        {
            var local = AuthoredAt.ToLocalTime();
            var today = DateTimeOffset.Now.Date;
            if (local.Date == today)
            {
                return $"今天 {local:HH:mm}";
            }
            if (local.Date == today.AddDays(-1))
            {
                return $"昨天 {local:HH:mm}";
            }
            return local.ToString("yyyy/M/d HH:mm");
        }
    }
}

/// <summary>
/// 分支树节点种类。
/// </summary>
public enum ReferenceNodeKind
{
    Section,
    Folder,
    Branch,
    Tag
}

/// <summary>
/// 可展开的本地、远程分支和标签树节点。
/// </summary>
public sealed class ReferenceTreeNode : INotifyPropertyChanged
{
    private bool _isExpanded = true;
    private bool _isSelected;

    public event PropertyChangedEventHandler? PropertyChanged;

    public string Id { get; init; } = string.Empty;
    public string Name { get; init; } = string.Empty;
    public ReferenceNodeKind Kind { get; init; }
    public BranchInfo? Branch { get; init; }
    public TagInfo? Tag { get; init; }
    public ObservableCollection<ReferenceTreeNode> Children { get; } = [];
    public bool IsCurrent => Branch?.IsCurrent == true;
    public bool IsRemote => Branch?.IsRemote == true;
    public bool IsFavorite => Branch?.IsFavorite == true;
    public int? Ahead => Branch?.Ahead;
    public int? Behind => Branch?.Behind;
    public bool HasTrackingError => Branch is { IsRemote: false, Upstream: not null, Ahead: null };
    public bool HasIncoming => Behind > 0;
    public bool HasOutgoing => Ahead > 0;
    public bool HasNoUpstream => Branch is { IsRemote: false, Upstream: null, Ahead: 0, Behind: 0 };
    public bool CanSelect => Kind is ReferenceNodeKind.Branch or ReferenceNodeKind.Tag;
    public bool IsExpanded
    {
        get => _isExpanded;
        set
        {
            if (_isExpanded == value)
            {
                return;
            }
            _isExpanded = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsExpanded)));
        }
    }

    public bool IsSelected
    {
        get => _isSelected;
        set
        {
            if (_isSelected == value)
            {
                return;
            }
            _isSelected = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IsSelected)));
        }
    }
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
    IReadOnlyList<TagInfo> Tags,
    IReadOnlyList<CommitInfo> Commits,
    string? AuthorName,
    string? AuthorEmail);

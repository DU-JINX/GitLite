using System.Text.Json;
using System.IO;

namespace GitLite.Windows.Services;

/// <summary>
/// 扫描工作区并保存本地界面设置。
/// </summary>
public sealed class WorkspaceService
{
    private const int MaximumDepth = 6;
    private static readonly HashSet<string> IgnoredDirectoryNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ".git", ".build", ".idea", ".vs", ".vscode", "bin", "obj", "node_modules", "DerivedData"
    };
    private readonly string _settingsPath = System.IO.Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "GitLite",
        "settings.json");

    /// <summary>
    /// 在工作区的有限目录深度内查找 Git 仓库。
    /// </summary>
    /// <param name="workspacePath">用户选择的工作区根目录。</param>
    /// <param name="cancellationToken">用于中止扫描的取消令牌。</param>
    /// <returns>按路径排序且不重复的仓库根目录。</returns>
    public Task<IReadOnlyList<string>> FindRepositoriesAsync(
        string workspacePath,
        CancellationToken cancellationToken = default)
    {
        return Task.Run<IReadOnlyList<string>>(
            () => FindRepositories(workspacePath, cancellationToken),
            cancellationToken);
    }

    /// <summary>
    /// 读取上次使用的工作区。
    /// </summary>
    /// <returns>仍然存在的工作区路径；没有有效记录时返回空值。</returns>
    public string? LoadWorkspacePath()
    {
        var path = LoadSettings().WorkspacePath;
        return path is { Length: > 0 } && Directory.Exists(path) ? path : null;
    }

    /// <summary>
    /// 读取工作区、主题、背景与面板布局设置。
    /// </summary>
    /// <returns>反序列化后的设置；文件无效时返回默认设置。</returns>
    public WorkspaceSettings LoadSettings()
    {
        try
        {
            if (!File.Exists(_settingsPath))
            {
                return new WorkspaceSettings();
            }
            return JsonSerializer.Deserialize<WorkspaceSettings>(File.ReadAllText(_settingsPath))
                   ?? new WorkspaceSettings();
        }
        catch
        {
            return new WorkspaceSettings();
        }
    }

    /// <summary>
    /// 保存最近使用的工作区。
    /// </summary>
    /// <param name="workspacePath">需要持久化的工作区目录。</param>
    /// <returns>无返回值。</returns>
    public void SaveWorkspacePath(string workspacePath)
    {
        var settings = LoadSettings();
        settings.WorkspacePath = workspacePath;
        SaveSettings(settings);
    }

    /// <summary>
    /// 原子保存工作区与完整界面偏好。
    /// </summary>
    /// <param name="settings">需要持久化的完整设置。</param>
    /// <returns>无返回值。</returns>
    public void SaveSettings(WorkspaceSettings settings)
    {
        var directory = System.IO.Path.GetDirectoryName(_settingsPath)!;
        Directory.CreateDirectory(directory);
        var json = JsonSerializer.Serialize(
            settings,
            new JsonSerializerOptions { WriteIndented = true });
        var temporaryPath = _settingsPath + ".tmp";
        File.WriteAllText(temporaryPath, json);
        File.Move(temporaryPath, _settingsPath, true);
    }

    /// <summary>
    /// 使用广度优先算法执行有限深度仓库扫描。
    /// </summary>
    /// <param name="workspacePath">工作区根目录。</param>
    /// <param name="cancellationToken">用于中止扫描的取消令牌。</param>
    /// <returns>找到的仓库根目录。</returns>
    private static IReadOnlyList<string> FindRepositories(
        string workspacePath,
        CancellationToken cancellationToken)
    {
        var repositories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var pending = new Queue<(string Path, int Depth)>();
        pending.Enqueue((System.IO.Path.GetFullPath(workspacePath), 0));

        while (pending.Count > 0)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var (currentPath, depth) = pending.Dequeue();
            if (File.Exists(System.IO.Path.Combine(currentPath, ".git")) ||
                Directory.Exists(System.IO.Path.Combine(currentPath, ".git")))
            {
                repositories.Add(currentPath);
            }
            if (depth >= MaximumDepth)
            {
                continue;
            }
            try
            {
                foreach (var directory in Directory.EnumerateDirectories(currentPath))
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    var name = System.IO.Path.GetFileName(directory);
                    if (!IgnoredDirectoryNames.Contains(name) &&
                        !new DirectoryInfo(directory).Attributes.HasFlag(FileAttributes.ReparsePoint))
                    {
                        pending.Enqueue((directory, depth + 1));
                    }
                }
            }
            catch (UnauthorizedAccessException)
            {
                // 单个目录没有权限时跳过，保留其他已发现的仓库。
            }
            catch (IOException)
            {
                // 目录在扫描期间变化时跳过，避免整个工作区扫描失败。
            }
        }

        return repositories.OrderBy(path => path, StringComparer.OrdinalIgnoreCase).ToArray();
    }

    /// <summary>
    /// 持久化设置的数据结构。
    /// </summary>
    public sealed class WorkspaceSettings
    {
        public int LayoutVersion { get; set; }
        public string? WorkspacePath { get; set; }
        public string Theme { get; set; } = "light";
        public string? BackgroundPath { get; set; }
        public double BackgroundOpacity { get; set; } = 0.58;
        public double BackgroundBlur { get; set; } = 0;
        public double RepositoryPaneWidth { get; set; } = 333;
        public double BranchPaneWidth { get; set; } = 231;
        public double ChangesPaneWidth { get; set; } = 380;
        public bool RepositoryPaneCollapsed { get; set; }
        public bool BranchPaneCollapsed { get; set; }
        public bool TerminalExpanded { get; set; }
        public double TerminalHeight { get; set; } = 188;
        public string[] UnfavoriteRepositoryPaths { get; set; } = [];
        public string[] FavoriteBranchIds { get; set; } = [];
        public bool GroupBranchesByDirectory { get; set; } = true;
        public bool ShowTags { get; set; } = true;
        public bool GroupChangesByDirectory { get; set; } = true;
        public bool GroupChangesByModule { get; set; } = true;
        public bool ShowIgnoredChanges { get; set; }
    }
}

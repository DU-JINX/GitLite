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
        try
        {
            if (!File.Exists(_settingsPath))
            {
                return null;
            }
            var settings = JsonSerializer.Deserialize<WorkspaceSettings>(File.ReadAllText(_settingsPath));
            return settings?.WorkspacePath is { Length: > 0 } path && Directory.Exists(path) ? path : null;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// 保存最近使用的工作区。
    /// </summary>
    /// <param name="workspacePath">需要持久化的工作区目录。</param>
    /// <returns>无返回值。</returns>
    public void SaveWorkspacePath(string workspacePath)
    {
        var directory = System.IO.Path.GetDirectoryName(_settingsPath)!;
        Directory.CreateDirectory(directory);
        var json = JsonSerializer.Serialize(
            new WorkspaceSettings(workspacePath),
            new JsonSerializerOptions { WriteIndented = true });
        File.WriteAllText(_settingsPath, json);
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
    /// <param name="WorkspacePath">最近选择的工作区路径。</param>
    private sealed record WorkspaceSettings(string WorkspacePath);
}

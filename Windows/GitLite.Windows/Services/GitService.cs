using System.Diagnostics;
using System.IO;
using System.Text;
using GitLite.Windows.Models;

namespace GitLite.Windows.Services;

/// <summary>
/// 通过参数数组调用系统 Git，并把结果转换为界面模型。
/// </summary>
public sealed class GitService
{
    private const int MaximumDiffCharacters = 2_000_000;
    private static readonly TimeSpan CommandTimeout = TimeSpan.FromMinutes(2);

    /// <summary>
    /// 读取仓库摘要。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>包含分支、变更数和上下游差异的仓库摘要。</returns>
    public async Task<RepositorySummary> GetSummaryAsync(
        string repositoryPath,
        CancellationToken cancellationToken = default)
    {
        var branchResult = await RunAsync(
            repositoryPath,
            ["symbolic-ref", "--short", "-q", "HEAD"],
            cancellationToken);
        var branch = branchResult.StandardOutput.Trim();
        if (branch.Length == 0)
        {
            var headResult = await RunAsync(
                repositoryPath,
                ["rev-parse", "--short", "HEAD"],
                cancellationToken);
            branch = headResult.IsSuccess ? $"detached@{headResult.StandardOutput.Trim()}" : "未知";
        }

        var statusResult = await RunAsync(
            repositoryPath,
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
            cancellationToken);
        EnsureSuccess(statusResult);
        var changes = ParseChanges(statusResult.StandardOutput);

        var ahead = 0;
        var behind = 0;
        var upstreamResult = await RunAsync(
            repositoryPath,
            ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"],
            cancellationToken);
        if (upstreamResult.IsSuccess)
        {
            var values = upstreamResult.StandardOutput
                .Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
                .Select(value => int.TryParse(value, out var count) ? count : 0)
                .ToArray();
            if (values.Length >= 2)
            {
                ahead = values[0];
                behind = values[1];
            }
        }

        return new RepositorySummary(
            System.IO.Path.GetFileName(repositoryPath.TrimEnd(System.IO.Path.DirectorySeparatorChar)),
            repositoryPath,
            branch,
            changes.Count,
            ahead,
            behind);
    }

    /// <summary>
    /// 读取仓库详情。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>工作区变更、分支和最近提交组成的详情对象。</returns>
    public async Task<RepositoryDetails> GetDetailsAsync(
        string repositoryPath,
        CancellationToken cancellationToken = default)
    {
        var summaryTask = GetSummaryAsync(repositoryPath, cancellationToken);
        var changesTask = GetChangesAsync(repositoryPath, cancellationToken);
        var branchesTask = GetBranchesAsync(repositoryPath, cancellationToken);
        var commitsTask = GetCommitsAsync(repositoryPath, 250, cancellationToken);
        await Task.WhenAll(summaryTask, changesTask, branchesTask, commitsTask);
        return new RepositoryDetails(
            await summaryTask,
            await changesTask,
            await branchesTask,
            await commitsTask);
    }

    /// <summary>
    /// 读取工作区变更。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>按路径排序的变更列表。</returns>
    public async Task<IReadOnlyList<WorkingTreeChange>> GetChangesAsync(
        string repositoryPath,
        CancellationToken cancellationToken = default)
    {
        var result = await RunAsync(
            repositoryPath,
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
            cancellationToken);
        EnsureSuccess(result);
        return ParseChanges(result.StandardOutput);
    }

    /// <summary>
    /// 读取本地和远程分支。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>当前分支优先排列的分支列表。</returns>
    public async Task<IReadOnlyList<BranchInfo>> GetBranchesAsync(
        string repositoryPath,
        CancellationToken cancellationToken = default)
    {
        var result = await RunAsync(
            repositoryPath,
            ["for-each-ref", "--format=%(refname)%09%(HEAD)", "refs/heads", "refs/remotes"],
            cancellationToken);
        EnsureSuccess(result);
        return result.StandardOutput
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(line => line.Split('\t'))
            .Where(fields => fields.Length >= 2)
            .Select(fields =>
            {
                var reference = fields[0];
                var isRemote = reference.StartsWith("refs/remotes/", StringComparison.Ordinal);
                var name = reference
                    .Replace("refs/heads/", string.Empty, StringComparison.Ordinal)
                    .Replace("refs/remotes/", string.Empty, StringComparison.Ordinal);
                return new BranchInfo(name, fields[1] == "*", isRemote);
            })
            .Where(branch => !branch.Name.EndsWith("/HEAD", StringComparison.Ordinal))
            .OrderByDescending(branch => branch.IsCurrent)
            .ThenBy(branch => branch.IsRemote)
            .ThenBy(branch => branch.Name, StringComparer.OrdinalIgnoreCase)
            .ToArray();
    }

    /// <summary>
    /// 读取最近提交。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="limit">最多读取的提交数量。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>按 Git 输出顺序排列的提交列表。</returns>
    public async Task<IReadOnlyList<CommitInfo>> GetCommitsAsync(
        string repositoryPath,
        int limit,
        CancellationToken cancellationToken = default)
    {
        var result = await RunAsync(
            repositoryPath,
            ["log", $"--max-count={limit}", "--date=iso-strict", "--format=%H%x1f%h%x1f%an%x1f%aI%x1f%s"],
            cancellationToken);
        if (!result.IsSuccess && result.StandardError.Contains("does not have any commits", StringComparison.OrdinalIgnoreCase))
        {
            return [];
        }
        EnsureSuccess(result);
        return result.StandardOutput
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(line => line.Split('\u001f'))
            .Where(fields => fields.Length >= 5)
            .Select(fields => new CommitInfo(
                fields[0],
                fields[1],
                fields[2],
                DateTimeOffset.TryParse(fields[3], out var date) ? date : DateTimeOffset.MinValue,
                string.Join('\u001f', fields.Skip(4))))
            .ToArray();
    }

    /// <summary>
    /// 读取指定变更的 Diff。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="change">需要查看的文件变更。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>最多约两百万字符的 Diff 文本。</returns>
    public async Task<string> GetDiffAsync(
        string repositoryPath,
        WorkingTreeChange change,
        CancellationToken cancellationToken = default)
    {
        if (change.IsUntracked)
        {
            var repositoryRoot = System.IO.Path.GetFullPath(repositoryPath)
                .TrimEnd(System.IO.Path.DirectorySeparatorChar) + System.IO.Path.DirectorySeparatorChar;
            var filePath = System.IO.Path.GetFullPath(System.IO.Path.Combine(repositoryRoot, change.Path));
            if (!filePath.StartsWith(repositoryRoot, StringComparison.OrdinalIgnoreCase) || !File.Exists(filePath))
            {
                return "无法读取未跟踪文件。";
            }
            var fileInfo = new FileInfo(filePath);
            if (fileInfo.Length > MaximumDiffCharacters)
            {
                return $"未跟踪文件大小为 {fileInfo.Length:N0} 字节，已超过预览上限。";
            }
            var content = await File.ReadAllTextAsync(filePath, cancellationToken);
            return $"--- /dev/null{Environment.NewLine}+++ b/{change.Path}{Environment.NewLine}{content}";
        }

        var arguments = new List<string> { "diff", "--no-ext-diff", "--no-color" };
        if (change.HasStagedChanges)
        {
            arguments.Add("--cached");
        }
        arguments.Add("--");
        arguments.Add(change.Path);
        var result = await RunAsync(repositoryPath, arguments, cancellationToken);
        EnsureSuccess(result);
        return Truncate(result.StandardOutput, MaximumDiffCharacters);
    }

    /// <summary>
    /// 运行一个仅作用于当前仓库的 Git 子命令。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="arguments">不包含 git 可执行文件名的参数列表。</param>
    /// <param name="cancellationToken">用于中止命令的取消令牌。</param>
    /// <returns>命令、标准输出、错误输出和退出码。</returns>
    public async Task<GitResult> RunAsync(
        string repositoryPath,
        IReadOnlyList<string> arguments,
        CancellationToken cancellationToken = default)
    {
        using var timeoutSource = new CancellationTokenSource(CommandTimeout);
        using var linkedSource = CancellationTokenSource.CreateLinkedTokenSource(
            cancellationToken,
            timeoutSource.Token);
        using var process = new Process();
        var startInfo = new ProcessStartInfo
        {
            FileName = "git.exe",
            WorkingDirectory = repositoryPath,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };
        startInfo.ArgumentList.Add("-C");
        startInfo.ArgumentList.Add(repositoryPath);
        foreach (var argument in arguments)
        {
            startInfo.ArgumentList.Add(argument);
        }
        foreach (var key in startInfo.Environment.Keys.Where(key => key.StartsWith("GIT_CONFIG_", StringComparison.Ordinal)).ToArray())
        {
            startInfo.Environment.Remove(key);
        }
        foreach (var key in new[]
                 {
                     "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                     "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_PREFIX"
                 })
        {
            startInfo.Environment.Remove(key);
        }
        startInfo.Environment["LC_ALL"] = "C.UTF-8";
        startInfo.Environment["GIT_TERMINAL_PROMPT"] = "0";
        startInfo.Environment["GCM_INTERACTIVE"] = "Never";
        startInfo.Environment["GIT_EDITOR"] = "true";
        startInfo.Environment["GIT_SEQUENCE_EDITOR"] = "true";
        startInfo.Environment["GIT_MERGE_AUTOEDIT"] = "no";
        startInfo.Environment["GIT_OPTIONAL_LOCKS"] = "0";

        var command = FormatCommand(arguments);
        try
        {
            process.StartInfo = startInfo;
            process.Start();
            process.StandardInput.Close();
            var standardOutputTask = process.StandardOutput.ReadToEndAsync(linkedSource.Token);
            var standardErrorTask = process.StandardError.ReadToEndAsync(linkedSource.Token);
            await process.WaitForExitAsync(linkedSource.Token);
            return new GitResult(
                command,
                await standardOutputTask,
                await standardErrorTask,
                process.ExitCode);
        }
        catch (OperationCanceledException)
        {
            TryKill(process);
            var reason = timeoutSource.IsCancellationRequested ? "命令执行超时。" : "命令已取消。";
            return new GitResult(command, string.Empty, reason, -1);
        }
        catch (Exception exception)
        {
            TryKill(process);
            return new GitResult(command, string.Empty, exception.Message, -1);
        }
    }

    /// <summary>
    /// 将 porcelain 状态文本转换为文件变更。
    /// </summary>
    /// <param name="output">git status --porcelain=v1 -z 的输出。</param>
    /// <returns>解析后的文件变更列表。</returns>
    private static IReadOnlyList<WorkingTreeChange> ParseChanges(string output)
    {
        var entries = output.Split('\0', StringSplitOptions.RemoveEmptyEntries);
        var changes = new List<WorkingTreeChange>();
        for (var index = 0; index < entries.Length; index++)
        {
            var entry = entries[index];
            if (entry.Length < 4)
            {
                continue;
            }
            var indexStatus = entry[0];
            var workTreeStatus = entry[1];
            var path = entry[3..];
            var isRename = indexStatus is 'R' or 'C' || workTreeStatus is 'R' or 'C';
            string? originalPath = null;
            if (isRename && index + 1 < entries.Length)
            {
                originalPath = entries[++index];
            }
            changes.Add(new WorkingTreeChange(path, indexStatus, workTreeStatus, originalPath));
        }
        return changes
            .OrderByDescending(change => change.HasStagedChanges)
            .ThenBy(change => change.Path, StringComparer.OrdinalIgnoreCase)
            .ToArray();
    }

    /// <summary>
    /// 确保 Git 命令成功，否则保留原始错误信息抛出异常。
    /// </summary>
    /// <param name="result">需要校验的 Git 命令结果。</param>
    /// <returns>无返回值；失败时抛出异常。</returns>
    private static void EnsureSuccess(GitResult result)
    {
        if (!result.IsSuccess)
        {
            var message = result.StandardError.Trim();
            throw new InvalidOperationException(message.Length == 0 ? $"{result.Command} 失败，退出码 {result.ExitCode}。" : message);
        }
    }

    /// <summary>
    /// 为终端日志生成可读命令文本。
    /// </summary>
    /// <param name="arguments">Git 参数列表。</param>
    /// <returns>包含 git 前缀的可读命令。</returns>
    private static string FormatCommand(IReadOnlyList<string> arguments)
    {
        return "git " + string.Join(" ", arguments.Select(QuoteArgument));
    }

    /// <summary>
    /// 在需要时给命令参数添加双引号。
    /// </summary>
    /// <param name="argument">原始命令参数。</param>
    /// <returns>适合展示的参数文本。</returns>
    private static string QuoteArgument(string argument)
    {
        return argument.Length > 0 && argument.All(character => char.IsLetterOrDigit(character) || "-_./:@%+=,".Contains(character))
            ? argument
            : $"\"{argument.Replace("\"", "\\\"")}\"";
    }

    /// <summary>
    /// 截断过长文本并附加明确说明。
    /// </summary>
    /// <param name="value">原始文本。</param>
    /// <param name="maximumCharacters">最多保留的字符数。</param>
    /// <returns>原始文本或截断后的文本。</returns>
    private static string Truncate(string value, int maximumCharacters)
    {
        return value.Length <= maximumCharacters
            ? value
            : value[..maximumCharacters] + $"{Environment.NewLine}{Environment.NewLine}……Diff 已在 {maximumCharacters:N0} 字符处截断。";
    }

    /// <summary>
    /// 尽力终止仍在运行的 Git 进程树。
    /// </summary>
    /// <param name="process">需要终止的进程。</param>
    /// <returns>无返回值；清理失败会被忽略。</returns>
    private static void TryKill(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                process.Kill(true);
            }
        }
        catch
        {
            // 进程可能已在状态检查与终止之间退出，无需覆盖原始命令结果。
        }
    }
}

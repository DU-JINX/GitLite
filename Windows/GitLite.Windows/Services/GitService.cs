using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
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
        var hasCommitsResult = await RunAsync(
            repositoryPath,
            ["rev-parse", "--verify", "HEAD"],
            cancellationToken);
        var hasCommits = hasCommitsResult.IsSuccess;
        var isDetached = branch.Length == 0 && hasCommits;
        if (branch.Length == 0)
        {
            var headResult = await RunAsync(
                repositoryPath,
                ["rev-parse", "--short", "HEAD"],
                cancellationToken);
            branch = headResult.IsSuccess ? $"detached@{headResult.StandardOutput.Trim()}" : "(无提交)";
        }

        var statusResult = await RunAsync(
            repositoryPath,
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
            cancellationToken);
        EnsureSuccess(statusResult);
        var changes = ParseChanges(statusResult.StandardOutput);

        var ahead = 0;
        var behind = 0;
        var upstreamNameResult = await RunAsync(
            repositoryPath,
            ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
            cancellationToken);
        var upstream = upstreamNameResult.IsSuccess
            ? upstreamNameResult.StandardOutput.Trim()
            : null;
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

        var remoteResult = await RunAsync(repositoryPath, ["remote"], cancellationToken);
        var remoteNames = remoteResult.IsSuccess
            ? remoteResult.StandardOutput
                .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            : [];

        return new RepositorySummary(
            System.IO.Path.GetFileName(repositoryPath.TrimEnd(System.IO.Path.DirectorySeparatorChar)),
            repositoryPath,
            branch,
            upstream,
            remoteNames,
            changes.Count,
            ahead,
            behind,
            isDetached,
            hasCommits);
    }

    /// <summary>
    /// 读取仓库详情。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <param name="includeIgnored">是否读取被忽略的文件。</param>
    /// <returns>工作区变更、分支和最近提交组成的详情对象。</returns>
    public async Task<RepositoryDetails> GetDetailsAsync(
        string repositoryPath,
        CancellationToken cancellationToken = default,
        bool includeIgnored = false)
    {
        var summaryTask = GetSummaryAsync(repositoryPath, cancellationToken);
        var changesTask = GetChangesAsync(repositoryPath, cancellationToken, includeIgnored);
        var branchesTask = GetBranchesAsync(repositoryPath, cancellationToken);
        var tagsTask = GetTagsAsync(repositoryPath, cancellationToken);
        var commitsTask = GetCommitsAsync(repositoryPath, 250, cancellationToken);
        var authorNameTask = RunAsync(repositoryPath, ["config", "user.name"], cancellationToken);
        var authorEmailTask = RunAsync(repositoryPath, ["config", "user.email"], cancellationToken);
        await Task.WhenAll(
            summaryTask,
            changesTask,
            branchesTask,
            tagsTask,
            commitsTask,
            authorNameTask,
            authorEmailTask);
        return new RepositoryDetails(
            await summaryTask,
            await changesTask,
            await branchesTask,
            await tagsTask,
            await commitsTask,
            (await authorNameTask).IsSuccess ? (await authorNameTask).StandardOutput.Trim() : null,
            (await authorEmailTask).IsSuccess ? (await authorEmailTask).StandardOutput.Trim() : null);
    }

    /// <summary>
    /// 读取工作区变更。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <param name="includeIgnored">是否让 Git 返回被忽略的文件。</param>
    /// <returns>按路径排序的变更列表。</returns>
    public async Task<IReadOnlyList<WorkingTreeChange>> GetChangesAsync(
        string repositoryPath,
        CancellationToken cancellationToken = default,
        bool includeIgnored = false)
    {
        var arguments = new List<string>
        {
            "status",
            "--porcelain=v1",
            "-z",
            "--untracked-files=all"
        };
        if (includeIgnored)
        {
            arguments.Add("--ignored=matching");
        }
        var result = await RunAsync(
            repositoryPath,
            arguments,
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
            [
                "for-each-ref",
                "--format=%(refname)%1f%(HEAD)%1f%(upstream:short)%1f%(upstream:track)%1f%(authoremail)",
                "refs/heads",
                "refs/remotes"
            ],
            cancellationToken);
        EnsureSuccess(result);
        return result.StandardOutput
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(line => line.Split('\u001f'))
            .Where(fields => fields.Length >= 5)
            .Select(fields =>
            {
                var reference = fields[0];
                var isRemote = reference.StartsWith("refs/remotes/", StringComparison.Ordinal);
                var name = reference
                    .Replace("refs/heads/", string.Empty, StringComparison.Ordinal)
                    .Replace("refs/remotes/", string.Empty, StringComparison.Ordinal);
                var (ahead, behind) = ParseTrackCounts(fields[3]);
                return new BranchInfo(
                    name,
                    fields[1] == "*",
                    isRemote,
                    fields[2].Length == 0 ? null : fields[2],
                    ahead,
                    behind,
                    fields[4].Trim(' ', '<', '>'));
            })
            .Where(branch => !branch.Name.EndsWith("/HEAD", StringComparison.Ordinal))
            .OrderByDescending(branch => branch.IsCurrent)
            .ThenBy(branch => branch.IsRemote)
            .ThenBy(branch => branch.Name, StringComparer.OrdinalIgnoreCase)
            .ToArray();
    }

    /// <summary>
    /// 读取仓库中的全部标签及其目标提交。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>按标签名排序的标签列表。</returns>
    public async Task<IReadOnlyList<TagInfo>> GetTagsAsync(
        string repositoryPath,
        CancellationToken cancellationToken = default)
    {
        var result = await RunAsync(
            repositoryPath,
            ["for-each-ref", "--format=%(refname:short)%1f%(objectname)", "refs/tags"],
            cancellationToken);
        EnsureSuccess(result);
        return result.StandardOutput
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(line => line.Split('\u001f'))
            .Where(fields => fields.Length >= 2)
            .Select(fields => new TagInfo(fields[0], fields[1]))
            .OrderBy(tag => tag.Name, StringComparer.OrdinalIgnoreCase)
            .ToArray();
    }

    /// <summary>
    /// 读取最近提交。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="limit">最多读取的提交数量。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <param name="pathFilter">可选的仓库相对路径；提供后只读取影响该路径的提交。</param>
    /// <returns>按 Git 输出顺序排列的提交列表。</returns>
    public async Task<IReadOnlyList<CommitInfo>> GetCommitsAsync(
        string repositoryPath,
        int limit,
        CancellationToken cancellationToken = default,
        string? pathFilter = null)
    {
        var arguments = new List<string>
        {
            "log",
            $"--max-count={limit}",
            "--topo-order",
            "--decorate=full",
            "--date=iso-strict",
            "--format=%H%x1f%h%x1f%P%x1f%an%x1f%aI%x1f%D%x1f%s"
        };
        if (!string.IsNullOrWhiteSpace(pathFilter))
        {
            arguments.Add("--");
            arguments.Add(pathFilter.Trim());
        }
        var result = await RunAsync(
            repositoryPath,
            arguments,
            cancellationToken);
        if (!result.IsSuccess && result.StandardError.Contains("does not have any commits", StringComparison.OrdinalIgnoreCase))
        {
            return [];
        }
        EnsureSuccess(result);
        var commits = result.StandardOutput
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(line => line.Split('\u001f'))
            .Where(fields => fields.Length >= 7)
            .Select(fields => new CommitInfo(
                fields[0],
                fields[1],
                fields[2].Split(' ', StringSplitOptions.RemoveEmptyEntries),
                fields[3],
                DateTimeOffset.TryParse(fields[4], out var date) ? date : DateTimeOffset.MinValue,
                fields[5]
                    .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                    .Select(NormalizeDecoration)
                    .Where(value => value.Length > 0)
                    .ToArray(),
                string.Join('\u001f', fields.Skip(6))))
            .ToArray();
        var layouts = BuildGraphLayouts(commits);
        return commits
            .Select(commit => commit with { GraphLayout = layouts.GetValueOrDefault(commit.Hash) })
            .ToArray();
    }

    /// <summary>
    /// 解析 Git 上游跟踪文本中的领先和落后数量。
    /// </summary>
    /// <param name="trackText">例如 [ahead 2, behind 1] 的 Git 文本。</param>
    /// <returns>领先和落后提交数。</returns>
    private static (int Ahead, int Behind) ParseTrackCounts(string trackText)
    {
        var aheadMatch = Regex.Match(trackText, @"ahead\s+(\d+)", RegexOptions.IgnoreCase);
        var behindMatch = Regex.Match(trackText, @"behind\s+(\d+)", RegexOptions.IgnoreCase);
        return (
            aheadMatch.Success ? int.Parse(aheadMatch.Groups[1].Value) : 0,
            behindMatch.Success ? int.Parse(behindMatch.Groups[1].Value) : 0);
    }

    /// <summary>
    /// 把完整 Git 引用名称缩短为界面使用的本地、远程或标签名称。
    /// </summary>
    /// <param name="decoration">git log 返回的原始引用装饰。</param>
    /// <returns>去除 refs 前缀后的引用装饰。</returns>
    private static string NormalizeDecoration(string decoration)
    {
        if (decoration.StartsWith("HEAD -> refs/heads/", StringComparison.Ordinal))
        {
            return "HEAD -> " + decoration["HEAD -> refs/heads/".Length..];
        }
        if (decoration.StartsWith("tag: refs/tags/", StringComparison.Ordinal))
        {
            return "tag: " + decoration["tag: refs/tags/".Length..];
        }
        return decoration
            .Replace("refs/heads/", string.Empty, StringComparison.Ordinal)
            .Replace("refs/remotes/", string.Empty, StringComparison.Ordinal)
            .Replace("refs/tags/", string.Empty, StringComparison.Ordinal);
    }

    /// <summary>
    /// 根据提交父子关系生成与 macOS 版一致的稳定多轨道拓扑布局。
    /// </summary>
    /// <param name="commits">按拓扑顺序排列的提交。</param>
    /// <returns>以提交完整哈希为键的逐行图谱布局。</returns>
    private static IReadOnlyDictionary<string, CommitGraphLayout> BuildGraphLayouts(
        IReadOnlyList<CommitInfo> commits)
    {
        var activeLanes = new List<string>();
        var activeColors = new List<int>();
        var nextColor = 0;
        var layouts = new Dictionary<string, CommitGraphLayout>(StringComparer.Ordinal);
        foreach (var commit in commits)
        {
            var nodeLane = activeLanes.IndexOf(commit.Hash);
            if (nodeLane < 0)
            {
                activeLanes.Add(commit.Hash);
                activeColors.Add(nextColor++);
                nodeLane = activeLanes.Count - 1;
            }

            var topLanes = activeLanes.ToArray();
            var topColors = activeColors.ToArray();
            var nodeColor = activeColors[nodeLane];
            var bottomLanes = activeLanes.ToList();
            var bottomColors = activeColors.ToList();
            bottomLanes.RemoveAt(nodeLane);
            bottomColors.RemoveAt(nodeLane);
            for (var parentIndex = 0; parentIndex < commit.ParentHashes.Count; parentIndex++)
            {
                var parentHash = commit.ParentHashes[parentIndex];
                if (bottomLanes.Contains(parentHash, StringComparer.Ordinal))
                {
                    continue;
                }
                var insertionIndex = Math.Min(nodeLane + parentIndex, bottomLanes.Count);
                bottomLanes.Insert(insertionIndex, parentHash);
                bottomColors.Insert(insertionIndex, parentIndex == 0 ? nodeColor : nextColor++);
            }

            var parentLanes = commit.ParentHashes
                .Select(hash => bottomLanes.FindIndex(value => value.Equals(hash, StringComparison.Ordinal)))
                .Where(index => index >= 0)
                .ToArray();
            var parentColors = parentLanes.Select(index => bottomColors[index]).ToArray();
            layouts[commit.Hash] = new CommitGraphLayout(
                topLanes,
                topColors,
                bottomLanes.ToArray(),
                bottomColors.ToArray(),
                nodeLane,
                nodeColor,
                parentLanes,
                parentColors);
            activeLanes = bottomLanes;
            activeColors = bottomColors;
        }
        return layouts;
    }

    /// <summary>
    /// 读取指定变更的 Diff。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="change">需要查看的文件变更。</param>
    /// <param name="scope">读取暂存区还是工作区差异。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>最多约两百万字符的 Diff 文本。</returns>
    public async Task<string> GetDiffAsync(
        string repositoryPath,
        WorkingTreeChange change,
        ChangeDiffScope scope = ChangeDiffScope.Unstaged,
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
        if (scope == ChangeDiffScope.Staged)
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

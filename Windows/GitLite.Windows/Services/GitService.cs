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
    private const int MaximumOutputBytes = 2_000_000;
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
        // 1. 区分未创建首个提交、分离 HEAD 和真实读取错误。
        var branchResult = await RunAsync(
            repositoryPath,
            ["symbolic-ref", "--short", "-q", "HEAD"],
            cancellationToken);
        if (branchResult.ExitCode != 1) EnsureSuccess(branchResult);
        var branch = branchResult.StandardOutput.Trim();
        var hasCommitsResult = await RunAsync(
            repositoryPath,
            ["rev-parse", "--verify", "--quiet", "HEAD"],
            cancellationToken);
        if (hasCommitsResult.ExitCode != 1) EnsureSuccess(hasCommitsResult);
        var hasCommits = hasCommitsResult.IsSuccess;
        var isDetached = branch.Length == 0 && hasCommits;
        if (branch.Length == 0)
        {
            var headResult = await RunAsync(
                repositoryPath,
                ["rev-parse", "--short", "HEAD"],
                cancellationToken);
            EnsureSuccess(headResult);
            branch = $"detached@{headResult.StandardOutput.Trim()}";
        }

        // 2. 读取工作区变更。
        var statusResult = await RunAsync(
            repositoryPath,
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
            cancellationToken);
        EnsureSuccess(statusResult);
        var changes = ParseChanges(statusResult.StandardOutput);

        // 3. 已配置但不可读的上游要保留诊断，不能显示为已同步。
        const string format = "%(upstream:short)%09%(push:remotename)%09%(push)";
        var upstreamResult = await RunAsync(repositoryPath,
            ["for-each-ref", $"--format={format}", $"refs/heads/{branch}"], cancellationToken);
        EnsureSuccess(upstreamResult);
        var tracking = upstreamResult.StandardOutput.TrimEnd('\r', '\n').Split('\t');
        var upstream = isDetached || tracking[0].Length == 0 ? null : tracking[0];
        var pushRemote = !isDetached && tracking.Length == 3 && tracking[1].Length > 0 ? tracking[1] : null;
        var pushTrackingRef = upstream is not null && tracking.Length == 3 && tracking[2].Length > 0 ? tracking[2] : null;
        int? ahead = 0, behind = 0;
        string? syncError = null;
        if (upstream is not null)
        {
            var counts = await RunAsync(repositoryPath,
                ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"], cancellationToken);
            var fields = counts.StandardOutput.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            if (counts.IsSuccess && fields.Length == 2 &&
                int.TryParse(fields[0], out var outgoing) && outgoing >= 0 &&
                int.TryParse(fields[1], out var incoming) && incoming >= 0)
            {
                ahead = outgoing;
                behind = incoming;
            }
            else
            {
                ahead = behind = null;
                syncError = $"读取 {upstream} 同步计数失败（退出码 {counts.ExitCode}）{counts.CombinedOutput}";
            }
        }

        // 4. 固定远程与 HEAD，供写操作执行前复查。
        var remoteResult = await RunAsync(repositoryPath, ["remote"], cancellationToken);
        EnsureSuccess(remoteResult);
        var remoteNames = remoteResult.StandardOutput
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

        return new RepositorySummary(
            System.IO.Path.GetFileName(repositoryPath.TrimEnd(System.IO.Path.DirectorySeparatorChar)),
            repositoryPath,
            branch,
            upstream,
            pushRemote,
            pushTrackingRef,
            remoteNames,
            changes.Count,
            ahead,
            behind,
            isDetached,
            hasCommits,
            hasCommits ? hasCommitsResult.StandardOutput.Trim() : null,
            syncError);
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
            arguments.Insert(0, "--literal-pathspecs");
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
    /// <returns>空字符串代表没有差异，上游缺失或格式异常则返回空计数。</returns>
    private static (int? Ahead, int? Behind) ParseTrackCounts(string trackText)
    {
        if (trackText.Length == 0) return (0, 0);
        var match = Regex.Match(trackText, @"^\[(?:ahead (\d+)(?:, behind (\d+))?|behind (\d+))\]$");
        if (!match.Success) return (null, null);
        var ahead = match.Groups[1];
        var behind = match.Groups[2].Success ? match.Groups[2] : match.Groups[3];
        int outgoing = 0, incoming = 0;
        if (ahead.Success && !int.TryParse(ahead.Value, out outgoing) ||
            behind.Success && !int.TryParse(behind.Value, out incoming)) return (null, null);
        return (outgoing, incoming);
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

    /// <summary>为界面选中的文件生成精确的暂存或取消暂存命令。</summary>
    /// <param name="changes">同一状态分组的已确认文件。</param>
    /// <param name="scope">已暂存组表示取消暂存，其余表示加入暂存区。</param>
    /// <param name="hasCommits">当前仓库是否已创建 HEAD。</param>
    /// <returns>包含原样路径的 Git 参数。</returns>
    public static string[] StageArguments(WorkingTreeChange[] changes, ChangeDiffScope scope, bool hasCommits)
    {
        if (changes.Length == 0) throw new ArgumentException("请选择要处理的文件。", nameof(changes));
        if (scope == ChangeDiffScope.Staged)
        {
            var paths = changes.SelectMany(change => change.StagedPaths).Distinct(StringComparer.Ordinal);
            return hasCommits
                ? ["--literal-pathspecs", "restore", "--staged", "--", .. paths]
                : ["--literal-pathspecs", "reset", "--", .. paths];
        }
        var files = changes.Select(change => change.Path).Distinct(StringComparer.Ordinal);
        return changes.All(change => change.IsIgnored)
            ? ["--literal-pathspecs", "add", "-f", "--", .. files]
            : ["--literal-pathspecs", "add", "--", .. files];
    }

    /// <summary>核对操作绑定的仓库、分支、远程和提交。</summary>
    /// <param name="expected">界面确认的仓库快照。</param>
    /// <param name="afterCommit">本次提交成功后允许 HEAD 更新。</param>
    /// <returns>复查后的真实摘要，目标变化时终止操作。</returns>
    public async Task<RepositorySummary> VerifyTargetAsync(RepositorySummary expected, bool afterCommit = false)
    {
        var current = await GetSummaryAsync(expected.Path);
        if (current.Branch != expected.Branch || current.IsDetached != expected.IsDetached ||
            current.Upstream != expected.Upstream || !current.RemoteNames.SequenceEqual(expected.RemoteNames) ||
            current.PushRemote != expected.PushRemote || current.PushTrackingRef != expected.PushTrackingRef ||
            (afterCommit ? current.HeadId is null : current.HeadId != expected.HeadId))
        {
            throw new InvalidOperationException("当前分支、提交或上游已变化，请刷新并重新确认目标。");
        }
        return current;
    }

    /// <summary>执行前重新读取撤销目标，不允许覆盖删除或重命名后重新创建的文件。</summary>
    /// <param name="plan">用户已确认的原始撤销计划。</param>
    /// <returns>仅作用于确认范围的 Git 参数，目标有变化时抛出异常。</returns>
    public async Task<string[]> DiscardArgumentsAsync(DiscardPlan plan)
    {
        // 1. 校验当前真实状态，禁止自动解决冲突。
        var current = await VerifyTargetAsync(plan.Repository);
        var change = plan.Change;
        var changes = await GetChangesAsync(current.Path, includeIgnored: change.IsIgnored);
        if (change.IsConflicted || !changes.Contains(change))
            throw new InvalidOperationException("文件状态已变化或存在冲突，请重新确认撤销。");

        // 2. 区分未跟踪、忽略和已跟踪工作区变更。
        if (plan.Scope == ChangeDiffScope.Unstaged)
        {
            if (change.IsIgnored || change.IsUntracked)
                return ["--literal-pathspecs", "clean", change.IsIgnored ? "-fdX" : "-fd", "--", change.Path];
            if (!change.HasUnstagedChanges) throw new InvalidOperationException("该文件没有工作区修改。");
            return ["--literal-pathspecs", "restore", "--worktree", "--", change.Path];
        }
        if (!change.HasStagedChanges) throw new InvalidOperationException("该文件没有暂存修改。");

        // 3. 只将明确的文件不存在视为可恢复，其他文件系统错误直接报告。
        var restoredPath = change.IndexStatus == 'D' ? change.Path : change.StagedPaths.ElementAtOrDefault(1);
        if (restoredPath is not null)
        {
            try
            {
                _ = File.GetAttributes(Path.Combine(current.Path, restoredPath));
                throw new InvalidOperationException($"{restoredPath} 已有内容。请先移走文件或取消暂存。");
            }
            catch (FileNotFoundException) { /* 原文件不存在，可以恢复。 */ }
            catch (DirectoryNotFoundException) { /* 原目录不存在，可以恢复。 */ }
        }

        // 4. 索引重命名须同时恢复原路径，复制则不修改源路径。
        return current.HasCommits
            ? ["--literal-pathspecs", "restore", "--source=HEAD", "--staged", "--worktree", "--", .. change.StagedPaths]
            : ["--literal-pathspecs", "rm", "-f", "--", change.Path];
    }

    /// <summary>
    /// 读取指定变更的 Diff。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="change">需要查看的文件变更。</param>
    /// <param name="scope">读取暂存区还是工作区差异。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
    /// <returns>最多两百万字节的 Diff 内容及必要的截断提示。</returns>
    public async Task<string> GetDiffAsync(
        string repositoryPath,
        WorkingTreeChange change,
        ChangeDiffScope scope = ChangeDiffScope.Unstaged,
        CancellationToken cancellationToken = default)
    {
        if (change.IsIgnored)
        {
            return "忽略文件不进入普通 Git Diff。";
        }
        var arguments = new List<string> { "--literal-pathspecs", "diff", "--no-ext-diff", "--no-color" };
        if (change.IsUntracked)
        {
            arguments.AddRange(["--no-index", "--", "/dev/null", change.Path]);
        }
        else if (scope == ChangeDiffScope.Staged)
        {
            arguments.AddRange(["--cached", "--", .. change.StagedPaths]);
        }
        else
        {
            arguments.AddRange(["--", change.Path]);
        }
        var result = await RunAsync(repositoryPath, arguments, cancellationToken, limitOutput: true);
        // --no-index 用退出码 1 表示有差异。
        if (!change.IsUntracked || result.ExitCode != 1)
        {
            EnsureSuccess(result);
        }
        return result.StandardOutput;
    }

    /// <summary>
    /// 运行一个仅作用于当前仓库的 Git 子命令。
    /// </summary>
    /// <param name="repositoryPath">Git 仓库根目录。</param>
    /// <param name="arguments">不包含 git 可执行文件名的参数列表。</param>
    /// <param name="cancellationToken">用于中止命令的取消令牌。</param>
    /// <param name="limitOutput">显示型输出分块排空并截断，结构化数据必须完整读取。</param>
    /// <returns>命令、标准输出、错误输出和退出码。</returns>
    public async Task<GitResult> RunAsync(
        string repositoryPath,
        IReadOnlyList<string> arguments,
        CancellationToken cancellationToken = default,
        bool limitOutput = false)
    {
        // 1. 配置独立超时和调用方取消。
        cancellationToken.ThrowIfCancellationRequested();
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
        // 2. 保留仓库边界及非交互环境。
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
            // 3. 同时消费两个管道，超限后仍持续读取，避免子进程阻塞。
            var standardOutputTask = limitOutput
                ? ReadLimitedAsync(process.StandardOutput.BaseStream, linkedSource.Token)
                : process.StandardOutput.ReadToEndAsync(linkedSource.Token);
            var standardErrorTask = ReadLimitedAsync(process.StandardError.BaseStream, linkedSource.Token);
            await process.WaitForExitAsync(linkedSource.Token);
            return new GitResult(
                command,
                await standardOutputTask,
                await standardErrorTask,
                process.ExitCode);
        }
        catch (OperationCanceledException)
        {
            // 4. 回收子进程，并区分上层取消和命令超时。
            TryKill(process);
            cancellationToken.ThrowIfCancellationRequested();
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
    /// 分块排空管道，仅保留输出开头的有限字节，截断时丢弃末尾不完整字符。
    /// </summary>
    /// <param name="stream">子进程输出管道。</param>
    /// <param name="token">超时或主动取消令牌。</param>
    /// <returns>UTF-8 文本，超过上限时显式标注。</returns>
    private static async Task<string> ReadLimitedAsync(Stream stream, CancellationToken token)
    {
        using var retained = new MemoryStream();
        var buffer = new byte[16_384];
        var truncated = false;
        int read;
        while ((read = await stream.ReadAsync(buffer, token).ConfigureAwait(false)) > 0)
        {
            var keep = Math.Min(read, MaximumOutputBytes - (int)retained.Length);
            retained.Write(buffer, 0, keep);
            truncated |= keep < read;
        }
        var length = (int)retained.Length;
        if (!truncated) return Encoding.UTF8.GetString(retained.GetBuffer(), 0, length);
        var decoder = Encoding.UTF8.GetDecoder();
        var text = new char[Encoding.UTF8.GetMaxCharCount(length)];
        var count = decoder.GetChars(retained.GetBuffer(), 0, length, text, 0, flush: false);
        return new string(text, 0, count) + $"{Environment.NewLine}……输出已在 {MaximumOutputBytes:N0} 字节处截断。";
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

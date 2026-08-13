using GitLite.Windows.Services;

var repositoryPath = Path.GetFullPath(args.FirstOrDefault() ?? Environment.CurrentDirectory);
if (!Directory.Exists(Path.Combine(repositoryPath, ".git")) && !File.Exists(Path.Combine(repositoryPath, ".git")))
{
    throw new InvalidOperationException($"测试目录不是 Git 仓库：{repositoryPath}");
}

var gitService = new GitService();
var workspaceService = new WorkspaceService();
var summary = await gitService.GetSummaryAsync(repositoryPath);
var details = await gitService.GetDetailsAsync(repositoryPath);
var repositories = await workspaceService.FindRepositoriesAsync(repositoryPath);
var revParse = await gitService.RunAsync(repositoryPath, ["rev-parse", "--is-inside-work-tree"]);
var readmeCommits = await gitService.GetCommitsAsync(repositoryPath, 20, default, "README.md");

if (!revParse.IsSuccess || revParse.StandardOutput.Trim() != "true")
{
    throw new InvalidOperationException("Git 命令边界冒烟测试失败。");
}
if (!repositories.Contains(repositoryPath, StringComparer.OrdinalIgnoreCase))
{
    throw new InvalidOperationException("工作区扫描冒烟测试未找到当前仓库。");
}
if (summary.Path != details.Summary.Path)
{
    throw new InvalidOperationException("仓库摘要与详情指向不同目录。");
}
if (details.Commits.Any(commit => commit.GraphLayout is null))
{
    throw new InvalidOperationException("提交图谱布局冒烟测试失败。");
}
if (readmeCommits.Count == 0)
{
    throw new InvalidOperationException("按仓库相对路径读取提交的冒烟测试失败。");
}

Console.WriteLine($"仓库：{summary.Name}");
Console.WriteLine($"分支：{summary.Branch}");
Console.WriteLine($"变更：{details.Changes.Count}");
Console.WriteLine($"分支数：{details.Branches.Count}");
Console.WriteLine($"提交数：{details.Commits.Count}");
Console.WriteLine($"标签数：{details.Tags.Count}");
Console.WriteLine("GitLite Windows 冒烟测试通过。");

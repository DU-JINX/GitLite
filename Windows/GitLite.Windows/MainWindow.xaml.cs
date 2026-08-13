using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GitLite.Windows.Models;
using GitLite.Windows.Services;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using Button = System.Windows.Controls.Button;
using FontFamily = System.Windows.Media.FontFamily;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;

namespace GitLite.Windows;

/// <summary>
/// GitLite Windows 主窗口及与 macOS 版一致的工作台交互。
/// </summary>
public partial class MainWindow : Window, INotifyPropertyChanged
{
    private readonly GitService _gitService = new();
    private readonly WorkspaceService _workspaceService = new();
    private readonly List<BranchInfo> _branches = [];
    private readonly List<TagInfo> _tags = [];
    private CancellationTokenSource? _scanSource;
    private CancellationTokenSource? _detailsSource;
    private CancellationTokenSource? _diffSource;
    private ICollectionView? _repositoryView;
    private ICollectionView? _commitView;
    private WorkspaceService.WorkspaceSettings _settings = new();
    private RepositorySummary? _selectedRepository;
    private ReferenceTreeNode? _selectedReference;
    private string _workspacePath = "选择工作区";
    private string _statusMessage = "就绪";
    private string _selectedAuthor = "用户";
    private string? _currentAuthorEmail;
    private string _dateFilter = "all";
    private string _logPathFilter = string.Empty;
    private int _busyOperationCount;
    private bool _suppressRepositorySelection;
    private bool _suppressLogFilterEvents;
    private bool _isDarkTheme;
    private bool _isRepositoryPaneCollapsed;
    private bool _isBranchPaneCollapsed;
    private bool _isTerminalExpanded;
    private bool _showsOnlyMyBranches;
    private bool _logRegexEnabled;
    private bool _logCaseSensitive;
    private bool _newestCommitFirst = true;
    private bool _showCommitGraph = true;
    private bool _isInitializingAppearance = true;
    private double _lastRepositoryPaneWidth = 291;
    private double _lastBranchPaneWidth = 209;

    public event PropertyChangedEventHandler? PropertyChanged;

    public ObservableCollection<RepositorySummary> Repositories { get; } = [];
    public ObservableCollection<WorkingTreeChange> Changes { get; } = [];
    public ObservableCollection<CommitInfo> Commits { get; } = [];
    public ObservableCollection<ReferenceTreeNode> ReferenceTree { get; } = [];

    public string WorkspacePath
    {
        get => _workspacePath;
        private set => SetField(ref _workspacePath, value);
    }

    public string StatusMessage
    {
        get => _statusMessage;
        private set => SetField(ref _statusMessage, value);
    }

    public RepositorySummary? SelectedRepository
    {
        get => _selectedRepository;
        private set
        {
            if (SetField(ref _selectedRepository, value))
            {
                OnPropertyChanged(nameof(HasSelectedRepository));
            }
        }
    }

    public ReferenceTreeNode? SelectedReference
    {
        get => _selectedReference;
        private set
        {
            if (!SetField(ref _selectedReference, value))
            {
                return;
            }
            OnPropertyChanged(nameof(HasSelectedBranch));
            OnPropertyChanged(nameof(HasSelectedLocalBranch));
            OnPropertyChanged(nameof(CanDeleteSelectedBranch));
            OnPropertyChanged(nameof(CanCompareSelectedBranch));
        }
    }

    public bool HasSelectedRepository => SelectedRepository is not null;
    public bool HasSelectedBranch => SelectedReference?.Branch is not null;
    public bool HasSelectedLocalBranch => SelectedReference?.Branch is { IsRemote: false };
    public bool CanDeleteSelectedBranch => SelectedReference?.Branch is { IsCurrent: false };
    public bool CanCompareSelectedBranch => SelectedReference?.Branch is { IsCurrent: false };
    public bool IsBusy => _busyOperationCount > 0;
    public bool ShowCommitGraph => _showCommitGraph;

    /// <summary>
    /// 创建主窗口、初始化集合视图和日志筛选项。
    /// </summary>
    public MainWindow()
    {
        InitializeComponent();
        DataContext = this;
        _repositoryView = CollectionViewSource.GetDefaultView(Repositories);
        _repositoryView.Filter = FilterRepository;
        _repositoryView.GroupDescriptions.Add(new PropertyGroupDescription(nameof(RepositorySummary.GroupName)));
        _repositoryView.SortDescriptions.Add(new SortDescription(nameof(RepositorySummary.IsFavorite), ListSortDirection.Descending));
        _repositoryView.SortDescriptions.Add(new SortDescription(nameof(RepositorySummary.Name), ListSortDirection.Ascending));
        _commitView = CollectionViewSource.GetDefaultView(Commits);
        _commitView.Filter = FilterCommit;
        DateFilterComboBox.SelectedIndex = 0;
        AuthorFilterComboBox.Items.Add("用户");
        AuthorFilterComboBox.SelectedIndex = 0;
    }

    /// <summary>
    /// 窗口首次加载时恢复外观、布局和最近工作区。
    /// </summary>
    /// <param name="sender">触发加载事件的窗口。</param>
    /// <param name="e">窗口加载事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Window_Loaded(object sender, RoutedEventArgs e)
    {
        _settings = _workspaceService.LoadSettings();
        ApplySavedAppearance();
        ApplySavedLayout();
        _isInitializingAppearance = false;
        var savedWorkspace = _workspaceService.LoadWorkspacePath();
        if (savedWorkspace is null)
        {
            StatusMessage = "选择一个包含 Git 仓库的工作区开始使用。";
            return;
        }
        WorkspacePath = savedWorkspace;
        await ScanWorkspaceAsync();
    }

    /// <summary>
    /// 关闭窗口时取消后台读取并保存完整界面偏好。
    /// </summary>
    /// <param name="sender">触发关闭事件的窗口。</param>
    /// <param name="e">窗口关闭事件参数。</param>
    /// <returns>无返回值。</returns>
    private void Window_Closing(object? sender, CancelEventArgs e)
    {
        _scanSource?.Cancel();
        _detailsSource?.Cancel();
        _diffSource?.Cancel();
        SaveUiSettings();
    }

    /// <summary>
    /// 在标题栏空白区域拖动窗口，双击时切换最大化状态。
    /// </summary>
    /// <param name="sender">接收鼠标事件的标题栏。</param>
    /// <param name="e">鼠标事件参数。</param>
    /// <returns>无返回值。</returns>
    private void TopBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (FindVisualParent<System.Windows.Controls.Button>(e.OriginalSource as DependencyObject) is not null)
        {
            return;
        }
        if (e.ClickCount == 2)
        {
            ToggleMaximizedState();
            return;
        }
        if (e.LeftButton == MouseButtonState.Pressed)
        {
            DragMove();
        }
    }

    /// <summary>
    /// 最小化当前窗口。
    /// </summary>
    /// <param name="sender">黄色窗口按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void MinimizeWindow_Click(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;

    /// <summary>
    /// 最大化或还原当前窗口。
    /// </summary>
    /// <param name="sender">绿色窗口按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void MaximizeWindow_Click(object sender, RoutedEventArgs e) => ToggleMaximizedState();

    /// <summary>
    /// 关闭当前窗口。
    /// </summary>
    /// <param name="sender">红色窗口按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CloseWindow_Click(object sender, RoutedEventArgs e) => Close();

    /// <summary>
    /// 窗口状态变化后保持最大化状态下的内容边界正确。
    /// </summary>
    /// <param name="sender">状态变化的窗口。</param>
    /// <param name="e">状态变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void Window_StateChanged(object sender, EventArgs e)
    {
        Padding = WindowState == WindowState.Maximized ? new Thickness(6) : new Thickness(0);
    }

    /// <summary>
    /// 在最大化和普通状态之间切换。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ToggleMaximizedState()
    {
        WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
    }

    /// <summary>
    /// 沿视觉树查找指定类型的父元素。
    /// </summary>
    /// <typeparam name="T">需要查找的视觉元素类型。</typeparam>
    /// <param name="source">开始查找的元素。</param>
    /// <returns>找到的父元素；不存在时返回空值。</returns>
    private static T? FindVisualParent<T>(DependencyObject? source) where T : DependencyObject
    {
        while (source is not null)
        {
            if (source is T match)
            {
                return match;
            }
            source = VisualTreeHelper.GetParent(source);
        }
        return null;
    }

    /// <summary>
    /// 显示目录选择器并扫描新工作区。
    /// </summary>
    /// <param name="sender">工作区选择按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void ChooseWorkspace_Click(object sender, RoutedEventArgs e)
    {
        using var dialog = new System.Windows.Forms.FolderBrowserDialog
        {
            Description = "选择包含一个或多个 Git 仓库的工作区",
            UseDescriptionForTitle = true,
            ShowNewFolderButton = false,
            SelectedPath = Directory.Exists(WorkspacePath) ? WorkspacePath : string.Empty
        };
        if (dialog.ShowDialog() != System.Windows.Forms.DialogResult.OK)
        {
            return;
        }
        WorkspacePath = dialog.SelectedPath;
        _settings.WorkspacePath = WorkspacePath;
        SaveUiSettings();
        await ScanWorkspaceAsync();
    }

    /// <summary>
    /// 重新扫描当前工作区。
    /// </summary>
    /// <param name="sender">刷新按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void ScanWorkspace_Click(object sender, RoutedEventArgs e) => await ScanWorkspaceAsync();

    /// <summary>
    /// 扫描工作区并加载每个真实 Git 仓库的摘要。
    /// </summary>
    /// <returns>表示扫描完成的任务。</returns>
    private async Task ScanWorkspaceAsync()
    {
        if (!Directory.Exists(WorkspacePath))
        {
            StatusMessage = "请先选择有效工作区。";
            return;
        }

        _scanSource?.Cancel();
        _scanSource?.Dispose();
        _scanSource = new CancellationTokenSource();
        var token = _scanSource.Token;
        var previousPath = SelectedRepository?.Path;
        BeginBusy("正在扫描工作区……");
        try
        {
            var unfavoritePaths = _settings.UnfavoriteRepositoryPaths.ToHashSet(StringComparer.OrdinalIgnoreCase);
            var repositoryPaths = await _workspaceService.FindRepositoriesAsync(WorkspacePath, token);
            var summaryTasks = repositoryPaths.Select(path => LoadSummarySafelyAsync(path, token));
            var summaries = (await Task.WhenAll(summaryTasks))
                .Where(summary => summary is not null)
                .Cast<RepositorySummary>()
                .Select(summary => summary with { IsFavorite = !unfavoritePaths.Contains(summary.Path) })
                .OrderByDescending(summary => summary.IsFavorite)
                .ThenBy(summary => summary.Name, StringComparer.OrdinalIgnoreCase)
                .ThenBy(summary => summary.Path, StringComparer.OrdinalIgnoreCase)
                .ToArray();

            _suppressRepositorySelection = true;
            ReplaceCollection(Repositories, summaries);
            RepositoryList.SelectedItem = summaries.FirstOrDefault(summary => summary.Path == previousPath)
                                          ?? summaries.FirstOrDefault();
            SelectedRepository = RepositoryList.SelectedItem as RepositorySummary;
            _suppressRepositorySelection = false;
            StatusMessage = summaries.Length == 0
                ? "当前工作区未发现 Git 仓库。"
                : $"已发现 {summaries.Length} 个仓库。";
            if (SelectedRepository is not null)
            {
                await LoadSelectedRepositoryAsync();
            }
            else
            {
                ClearRepositoryDetails();
            }
        }
        catch (OperationCanceledException)
        {
            StatusMessage = "工作区扫描已取消。";
        }
        catch (Exception exception)
        {
            ShowError("扫描工作区失败", exception.Message);
        }
        finally
        {
            _suppressRepositorySelection = false;
            EndBusy();
        }
    }

    /// <summary>
    /// 尝试读取仓库摘要并忽略扫描期间失效的目录。
    /// </summary>
    /// <param name="repositoryPath">候选仓库目录。</param>
    /// <param name="cancellationToken">取消令牌。</param>
    /// <returns>有效仓库摘要；读取失败时返回空值。</returns>
    private async Task<RepositorySummary?> LoadSummarySafelyAsync(
        string repositoryPath,
        CancellationToken cancellationToken)
    {
        try
        {
            return await _gitService.GetSummaryAsync(repositoryPath, cancellationToken);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// 用户选择仓库时加载对应分支、日志和变更。
    /// </summary>
    /// <param name="sender">仓库列表。</param>
    /// <param name="e">选择变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void RepositoryList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressRepositorySelection)
        {
            return;
        }
        SelectedRepository = RepositoryList.SelectedItem as RepositorySummary;
        if (SelectedRepository is null)
        {
            ClearRepositoryDetails();
            return;
        }
        await LoadSelectedRepositoryAsync();
    }

    /// <summary>
    /// 从 Git 并行读取当前仓库的完整界面数据。
    /// </summary>
    /// <returns>表示读取完成的任务。</returns>
    private async Task LoadSelectedRepositoryAsync()
    {
        var repository = SelectedRepository;
        if (repository is null)
        {
            return;
        }

        _detailsSource?.Cancel();
        _detailsSource?.Dispose();
        _detailsSource = new CancellationTokenSource();
        var token = _detailsSource.Token;
        BeginBusy($"正在读取 {repository.Name}……");
        try
        {
            var details = await _gitService.GetDetailsAsync(repository.Path, token);
            if (SelectedRepository?.Path != repository.Path)
            {
                return;
            }
            var favoriteBranchIds = _settings.FavoriteBranchIds.ToHashSet(StringComparer.Ordinal);
            _branches.Clear();
            _branches.AddRange(details.Branches.Select(branch => branch with
            {
                IsFavorite = favoriteBranchIds.Contains($"{repository.Path}|{branch.Id}")
            }));
            _tags.Clear();
            _tags.AddRange(details.Tags);
            _currentAuthorEmail = details.AuthorEmail;
            ReplaceCollection(Changes, details.Changes);
            ReplaceCollection(Commits, details.Commits);
            BuildReferenceTree(details.AuthorEmail);
            PopulateAuthorFilter(details.Commits);
            DiffText.Text = details.Changes.Count == 0 ? "工作区干净。" : "选择一个变更以查看 Diff。";
            UpdateRepositorySummary(details.Summary with { IsFavorite = repository.IsFavorite });
            SelectedReference = FindCurrentBranchNode(ReferenceTree);
            if (SelectedReference is not null)
            {
                SelectedReference.IsSelected = true;
            }
            StatusMessage = $"{details.Summary.Name} · {details.Summary.Branch} · {details.Changes.Count} 个变更";
        }
        catch (OperationCanceledException)
        {
            // 快速切换仓库时旧读取被取消，无需覆盖新仓库状态。
        }
        catch (Exception exception)
        {
            ShowError("读取仓库失败", exception.Message);
        }
        finally
        {
            EndBusy();
        }
    }

    /// <summary>
    /// 在仓库列表中用最新摘要替换当前仓库并保持选中状态。
    /// </summary>
    /// <param name="summary">Git 最新状态生成的仓库摘要。</param>
    /// <returns>无返回值。</returns>
    private void UpdateRepositorySummary(RepositorySummary summary)
    {
        var index = Repositories.ToList().FindIndex(item => item.Path == summary.Path);
        if (index < 0)
        {
            return;
        }
        _suppressRepositorySelection = true;
        Repositories[index] = summary;
        _repositoryView?.Refresh();
        RepositoryList.SelectedItem = summary;
        RepositoryList.ScrollIntoView(summary);
        SelectedRepository = summary;
        _suppressRepositorySelection = false;
    }

    /// <summary>
    /// 按当前设置构建本地、远程和标签的层级树。
    /// </summary>
    /// <param name="currentAuthorEmail">当前仓库 Git 用户邮箱。</param>
    /// <returns>无返回值。</returns>
    private void BuildReferenceTree(string? currentAuthorEmail)
    {
        var keyword = BranchFilterTextBox?.Text.Trim() ?? string.Empty;
        IEnumerable<BranchInfo> branches = _branches;
        if (_showsOnlyMyBranches && !string.IsNullOrWhiteSpace(currentAuthorEmail))
        {
            branches = branches.Where(branch => branch.AuthorEmail.Equals(currentAuthorEmail, StringComparison.OrdinalIgnoreCase));
        }
        if (keyword.Length > 0)
        {
            branches = branches.Where(branch => branch.Name.Contains(keyword, StringComparison.OrdinalIgnoreCase));
        }

        var localRoot = CreateSectionNode("local-section", "本地");
        var remoteRoot = CreateSectionNode("remote-section", "远程");
        foreach (var branch in branches.OrderByDescending(branch => branch.IsCurrent)
                     .ThenBy(branch => branch.Name, StringComparer.OrdinalIgnoreCase))
        {
            AddBranchNode(branch.IsRemote ? remoteRoot : localRoot, branch);
        }

        var roots = new List<ReferenceTreeNode> { localRoot, remoteRoot };
        if (_settings.ShowTags)
        {
            var tagRoot = CreateSectionNode("tag-section", "标签");
            foreach (var tag in _tags.Where(tag => keyword.Length == 0 || tag.Name.Contains(keyword, StringComparison.OrdinalIgnoreCase)))
            {
                tagRoot.Children.Add(new ReferenceTreeNode
                {
                    Id = tag.Id,
                    Name = tag.Name,
                    Kind = ReferenceNodeKind.Tag,
                    Tag = tag
                });
            }
            if (tagRoot.Children.Count > 0)
            {
                roots.Add(tagRoot);
            }
        }
        ReplaceCollection(ReferenceTree, roots);
    }

    /// <summary>
    /// 创建默认展开的分支树分组节点。
    /// </summary>
    /// <param name="id">稳定节点标识。</param>
    /// <param name="name">分组显示名称。</param>
    /// <returns>新的分组节点。</returns>
    private static ReferenceTreeNode CreateSectionNode(string id, string name)
    {
        return new ReferenceTreeNode
        {
            Id = id,
            Name = name,
            Kind = ReferenceNodeKind.Section,
            IsExpanded = true
        };
    }

    /// <summary>
    /// 按斜杠目录层级把分支插入指定分组。
    /// </summary>
    /// <param name="root">本地或远程根分组。</param>
    /// <param name="branch">需要插入的真实分支。</param>
    /// <returns>无返回值。</returns>
    private void AddBranchNode(ReferenceTreeNode root, BranchInfo branch)
    {
        var components = branch.Name.Split('/', StringSplitOptions.RemoveEmptyEntries);
        if (!_settings.GroupBranchesByDirectory || components.Length == 1)
        {
            root.Children.Add(CreateBranchNode(branch, branch.Name));
            return;
        }

        var parent = root;
        for (var index = 0; index < components.Length - 1; index++)
        {
            var folderId = $"{root.Id}:{string.Join('/', components.Take(index + 1))}";
            var folder = parent.Children.FirstOrDefault(node => node.Id == folderId);
            if (folder is null)
            {
                folder = new ReferenceTreeNode
                {
                    Id = folderId,
                    Name = components[index],
                    Kind = ReferenceNodeKind.Folder,
                    IsExpanded = true
                };
                parent.Children.Add(folder);
            }
            parent = folder;
        }
        parent.Children.Add(CreateBranchNode(branch, components[^1]));
    }

    /// <summary>
    /// 创建可选择的分支叶节点。
    /// </summary>
    /// <param name="branch">真实分支数据。</param>
    /// <param name="displayName">树中的相对显示名称。</param>
    /// <returns>分支叶节点。</returns>
    private static ReferenceTreeNode CreateBranchNode(BranchInfo branch, string displayName)
    {
        return new ReferenceTreeNode
        {
            Id = branch.Id,
            Name = displayName,
            Kind = ReferenceNodeKind.Branch,
            Branch = branch
        };
    }

    /// <summary>
    /// 在引用树中递归查找当前本地分支节点。
    /// </summary>
    /// <param name="nodes">待搜索的根节点集合。</param>
    /// <returns>当前分支节点；没有时返回空值。</returns>
    private static ReferenceTreeNode? FindCurrentBranchNode(IEnumerable<ReferenceTreeNode> nodes)
    {
        foreach (var node in nodes)
        {
            if (node.Branch?.IsCurrent == true)
            {
                return node;
            }
            var child = FindCurrentBranchNode(node.Children);
            if (child is not null)
            {
                return child;
            }
        }
        return null;
    }

    /// <summary>
    /// 使用提交作者列表刷新作者筛选菜单并保留当前选择。
    /// </summary>
    /// <param name="commits">当前日志提交集合。</param>
    /// <returns>无返回值。</returns>
    private void PopulateAuthorFilter(IEnumerable<CommitInfo> commits)
    {
        _suppressLogFilterEvents = true;
        var previous = _selectedAuthor;
        AuthorFilterComboBox.Items.Clear();
        AuthorFilterComboBox.Items.Add("用户");
        foreach (var author in commits.Select(commit => commit.Author).Distinct(StringComparer.OrdinalIgnoreCase)
                     .OrderBy(value => value, StringComparer.OrdinalIgnoreCase))
        {
            AuthorFilterComboBox.Items.Add(author);
        }
        AuthorFilterComboBox.SelectedItem = AuthorFilterComboBox.Items.Contains(previous) ? previous : "用户";
        _selectedAuthor = AuthorFilterComboBox.SelectedItem?.ToString() ?? "用户";
        _suppressLogFilterEvents = false;
    }

    /// <summary>
    /// 仓库搜索文本变化后刷新仓库集合视图。
    /// </summary>
    /// <param name="sender">仓库搜索框。</param>
    /// <param name="e">文本变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void RepositoryFilterTextBox_TextChanged(object sender, TextChangedEventArgs e) => _repositoryView?.Refresh();

    /// <summary>
    /// 判断仓库是否匹配名称、路径或当前分支关键字。
    /// </summary>
    /// <param name="item">待判断的仓库对象。</param>
    /// <returns>匹配当前关键字时返回 true。</returns>
    private bool FilterRepository(object item)
    {
        if (item is not RepositorySummary repository)
        {
            return false;
        }
        var keyword = RepositoryFilterTextBox?.Text.Trim();
        return string.IsNullOrEmpty(keyword) ||
               repository.Name.Contains(keyword, StringComparison.OrdinalIgnoreCase) ||
               repository.Path.Contains(keyword, StringComparison.OrdinalIgnoreCase) ||
               repository.Branch.Contains(keyword, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// 收藏或取消收藏仓库并刷新分组顺序。
    /// </summary>
    /// <param name="sender">携带仓库参数的星标按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleFavoriteRepository_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not System.Windows.Controls.Button { CommandParameter: RepositorySummary repository })
        {
            return;
        }
        var index = Repositories.ToList().FindIndex(item => item.Path == repository.Path);
        if (index < 0)
        {
            return;
        }
        var updated = repository with { IsFavorite = !repository.IsFavorite };
        Repositories[index] = updated;
        if (SelectedRepository?.Path == updated.Path)
        {
            SelectedRepository = updated;
            RepositoryList.SelectedItem = updated;
        }
        _repositoryView?.Refresh();
        SaveUiSettings();
        e.Handled = true;
    }

    /// <summary>
    /// 展开或收起仓库侧栏并保留上次展开宽度。
    /// </summary>
    /// <param name="sender">仓库侧栏折叠按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleRepositoryPane_Click(object sender, RoutedEventArgs e)
    {
        _isRepositoryPaneCollapsed = !_isRepositoryPaneCollapsed;
        ApplyRepositoryPaneState();
        SaveUiSettings();
    }

    /// <summary>
    /// 展开或收起分支内容区并保留 35 点操作轨。
    /// </summary>
    /// <param name="sender">分支侧栏折叠按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleBranchPane_Click(object sender, RoutedEventArgs e)
    {
        _isBranchPaneCollapsed = !_isBranchPaneCollapsed;
        ApplyBranchPaneState();
        SaveUiSettings();
    }

    /// <summary>
    /// 用户结束拖动分隔条后保存最新面板宽度。
    /// </summary>
    /// <param name="sender">被拖动的分隔条。</param>
    /// <param name="e">拖动完成事件参数。</param>
    /// <returns>无返回值。</returns>
    private void PaneSplitter_DragCompleted(object sender, DragCompletedEventArgs e)
    {
        if (!_isRepositoryPaneCollapsed)
        {
            _lastRepositoryPaneWidth = RepositoryColumn.ActualWidth;
        }
        if (!_isBranchPaneCollapsed)
        {
            _lastBranchPaneWidth = BranchColumn.ActualWidth;
        }
        SaveUiSettings();
    }

    /// <summary>
    /// 按当前折叠状态更新仓库列宽和对应内容。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ApplyRepositoryPaneState()
    {
        RepositoryColumn.Width = new GridLength(_isRepositoryPaneCollapsed ? 44 : Math.Clamp(_lastRepositoryPaneWidth, 160, 480));
        RepositoryExpandedPanel.Visibility = _isRepositoryPaneCollapsed ? Visibility.Collapsed : Visibility.Visible;
        RepositoryCollapsedPanel.Visibility = _isRepositoryPaneCollapsed ? Visibility.Visible : Visibility.Collapsed;
        RepositorySplitterColumn.Width = new GridLength(_isRepositoryPaneCollapsed ? 1 : 9);
    }

    /// <summary>
    /// 按当前折叠状态更新分支列宽和树内容。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ApplyBranchPaneState()
    {
        BranchColumn.Width = new GridLength(_isBranchPaneCollapsed ? 35 : Math.Clamp(_lastBranchPaneWidth, 180, 520));
        BranchExpandedPanel.Visibility = _isBranchPaneCollapsed ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>
    /// 分支或标签搜索变化后重建保留层级的引用树。
    /// </summary>
    /// <param name="sender">分支搜索框。</param>
    /// <param name="e">文本变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void BranchFilterTextBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (ReferenceTree is not null)
        {
            BuildReferenceTree(_currentAuthorEmail);
        }
    }

    /// <summary>
    /// 记录引用树中当前选择的分支或标签。
    /// </summary>
    /// <param name="sender">分支树。</param>
    /// <param name="e">选择变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void BranchTree_SelectedItemChanged(object sender, RoutedPropertyChangedEventArgs<object> e)
    {
        SelectedReference = e.NewValue as ReferenceTreeNode;
    }

    /// <summary>
    /// 双击本地分支时安全切换当前工作分支。
    /// </summary>
    /// <param name="sender">分支树。</param>
    /// <param name="e">鼠标双击事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void BranchTree_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (SelectedReference?.Branch is not { IsRemote: false, IsCurrent: false } branch)
        {
            return;
        }
        await RunMutationAsync(["switch", branch.Name], $"已切换到 {branch.Name}。");
    }

    /// <summary>
    /// 从所选分支创建一个新的本地分支。
    /// </summary>
    /// <param name="sender">新建分支按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void CreateBranch_Click(object sender, RoutedEventArgs e)
    {
        var branch = SelectedReference?.Branch;
        if (branch is null)
        {
            return;
        }
        var name = PromptForText("新建分支", $"从 {branch.Name} 新建分支", string.Empty);
        if (string.IsNullOrWhiteSpace(name))
        {
            return;
        }
        var arguments = branch.IsRemote
            ? new[] { "switch", "-c", name.Trim(), "--track", branch.Name }
            : new[] { "switch", "-c", name.Trim(), branch.Name };
        await RunMutationAsync(arguments, $"已创建并切换到 {name.Trim()}。");
    }

    /// <summary>
    /// 拉取所选本地分支；非当前分支会被 Git 明确拒绝。
    /// </summary>
    /// <param name="sender">拉取按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void PullBranch_Click(object sender, RoutedEventArgs e)
    {
        if (SelectedReference?.Branch is not { IsRemote: false } branch)
        {
            return;
        }
        if (!branch.IsCurrent)
        {
            ShowError("无法拉取分支", "请先双击切换到该分支，再执行 Pull。");
            return;
        }
        await RunMutationAsync(["pull", "--ff-only"], "Pull 完成。");
    }

    /// <summary>
    /// 安全删除所选非当前分支或远程分支。
    /// </summary>
    /// <param name="sender">删除按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void DeleteBranch_Click(object sender, RoutedEventArgs e)
    {
        var branch = SelectedReference?.Branch;
        if (branch is null || branch.IsCurrent)
        {
            return;
        }
        var result = System.Windows.MessageBox.Show(
            this,
            branch.IsRemote ? $"删除远程分支 {branch.Name}？" : $"安全删除本地分支 {branch.Name}？",
            "删除分支",
            MessageBoxButton.OKCancel,
            MessageBoxImage.Warning);
        if (result != MessageBoxResult.OK)
        {
            return;
        }
        if (branch.IsRemote)
        {
            var parts = branch.Name.Split('/', 2);
            if (parts.Length != 2)
            {
                ShowError("无法删除远程分支", "远程分支名称无效。");
                return;
            }
            await RunMutationAsync(["push", parts[0], "--delete", parts[1]], $"已删除远程分支 {branch.Name}。");
        }
        else
        {
            await RunMutationAsync(["branch", "-d", branch.Name], $"已删除分支 {branch.Name}。");
        }
    }

    /// <summary>
    /// 读取所选分支与当前 HEAD 的差异并显示只读比较窗口。
    /// </summary>
    /// <param name="sender">比较按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void CompareBranch_Click(object sender, RoutedEventArgs e)
    {
        var repository = SelectedRepository;
        var branch = SelectedReference?.Branch;
        if (repository is null || branch is null || branch.IsCurrent)
        {
            return;
        }
        BeginBusy($"正在比较 {branch.Name}……");
        try
        {
            var result = await _gitService.RunAsync(repository.Path, ["diff", "--no-color", $"HEAD...{branch.Name}"]);
            AppendTerminal(result);
            if (!result.IsSuccess)
            {
                ShowError("分支比较失败", result.StandardError.Trim());
                return;
            }
            ShowTextWindow($"与 {branch.Name} 比较", result.StandardOutput.Length == 0 ? "没有差异。" : result.StandardOutput);
        }
        finally
        {
            EndBusy();
        }
    }

    /// <summary>
    /// 切换仅显示当前 Git 用户创建的分支。
    /// </summary>
    /// <param name="sender">我的分支筛选按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleMyBranches_Click(object sender, RoutedEventArgs e)
    {
        _showsOnlyMyBranches = !_showsOnlyMyBranches;
        BuildReferenceTree(_currentAuthorEmail);
        StatusMessage = _showsOnlyMyBranches ? "仅显示我的分支。" : "显示全部分支。";
    }

    /// <summary>
    /// 推送所选本地分支到其首选远程。
    /// </summary>
    /// <param name="sender">推送按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void PushBranch_Click(object sender, RoutedEventArgs e)
    {
        var branch = SelectedReference?.Branch;
        var repository = SelectedRepository;
        if (branch is null || repository is null || branch.IsRemote)
        {
            return;
        }
        if (branch.IsCurrent)
        {
            await RunMutationAsync(["push"], "Push 完成。");
            return;
        }
        var remote = branch.Upstream?.Split('/', 2)[0]
                     ?? repository.RemoteNames.FirstOrDefault(name => name == "origin")
                     ?? repository.RemoteNames.FirstOrDefault();
        if (remote is null)
        {
            ShowError("无法推送分支", "仓库没有可用远程。");
            return;
        }
        await RunMutationAsync(["push", remote, branch.Name], $"已推送 {branch.Name}。");
    }

    /// <summary>
    /// 收藏或取消收藏当前所选分支。
    /// </summary>
    /// <param name="sender">分支收藏按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleFavoriteBranch_Click(object sender, RoutedEventArgs e)
    {
        var selected = SelectedReference?.Branch;
        if (selected is null || SelectedRepository is null)
        {
            return;
        }
        var index = _branches.FindIndex(branch => branch.Id == selected.Id);
        if (index < 0)
        {
            return;
        }
        _branches[index] = selected with { IsFavorite = !selected.IsFavorite };
        BuildReferenceTree(_currentAuthorEmail);
        SaveUiSettings();
    }

    /// <summary>
    /// 在日志中定位所选分支或标签指向的提交。
    /// </summary>
    /// <param name="sender">日志定位按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void NavigateBranchToLog_Click(object sender, RoutedEventArgs e)
    {
        var reference = SelectedReference?.Branch?.Name ?? SelectedReference?.Tag?.Name;
        if (string.IsNullOrWhiteSpace(reference))
        {
            return;
        }
        MainTabs.SelectedIndex = 0;
        var commit = Commits.FirstOrDefault(item => item.Decorations.Any(decoration =>
            decoration.Equals(reference, StringComparison.Ordinal) ||
            decoration.EndsWith($"/{reference}", StringComparison.Ordinal) ||
            decoration.Equals($"tag: {reference}", StringComparison.Ordinal)));
        if (commit is null)
        {
            StatusMessage = $"当前日志范围内没有找到 {reference}。";
            return;
        }
        CommitList.SelectedItem = commit;
        CommitList.ScrollIntoView(commit);
    }

    /// <summary>
    /// 打开分支窗格设置菜单。
    /// </summary>
    /// <param name="sender">设置按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void BranchSettings_Click(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu();
        var showTags = new MenuItem { Header = "显示标签", IsCheckable = true, IsChecked = _settings.ShowTags };
        showTags.Click += (_, _) =>
        {
            _settings.ShowTags = showTags.IsChecked;
            BuildReferenceTree(_currentAuthorEmail);
            SaveUiSettings();
        };
        menu.Items.Add(showTags);
        menu.PlacementTarget = sender as UIElement;
        menu.IsOpen = true;
    }

    /// <summary>
    /// 切换按斜杠目录分组分支的显示方式。
    /// </summary>
    /// <param name="sender">目录分组按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleGroupBranches_Click(object sender, RoutedEventArgs e)
    {
        _settings.GroupBranchesByDirectory = !_settings.GroupBranchesByDirectory;
        BuildReferenceTree(_currentAuthorEmail);
        SaveUiSettings();
    }

    /// <summary>
    /// 递归展开分支树中的全部分组与目录。
    /// </summary>
    /// <param name="sender">全部展开按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ExpandAllBranches_Click(object sender, RoutedEventArgs e) => SetTreeExpansion(ReferenceTree, true);

    /// <summary>
    /// 递归收起分支树中的全部分组与目录。
    /// </summary>
    /// <param name="sender">全部收起按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CollapseAllBranches_Click(object sender, RoutedEventArgs e) => SetTreeExpansion(ReferenceTree, false);

    /// <summary>
    /// 递归设置引用树的展开状态。
    /// </summary>
    /// <param name="nodes">需要更新的节点集合。</param>
    /// <param name="isExpanded">目标展开状态。</param>
    /// <returns>无返回值。</returns>
    private static void SetTreeExpansion(IEnumerable<ReferenceTreeNode> nodes, bool isExpanded)
    {
        foreach (var node in nodes)
        {
            node.IsExpanded = isExpanded;
            SetTreeExpansion(node.Children, isExpanded);
        }
    }

    /// <summary>
    /// 提交搜索文本变化后刷新日志集合视图。
    /// </summary>
    /// <param name="sender">提交搜索框。</param>
    /// <param name="e">文本变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CommitFilterTextBox_TextChanged(object sender, TextChangedEventArgs e) => RefreshCommitFilter();

    /// <summary>
    /// 切换正则表达式提交搜索。
    /// </summary>
    /// <param name="sender">正则表达式按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleRegex_Click(object sender, RoutedEventArgs e)
    {
        _logRegexEnabled = !_logRegexEnabled;
        RegexButton.Background = _logRegexEnabled
            ? (Brush)FindResource("SelectionBrush")
            : Brushes.Transparent;
        RefreshCommitFilter();
    }

    /// <summary>
    /// 切换区分大小写的提交搜索。
    /// </summary>
    /// <param name="sender">大小写按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleCaseSensitive_Click(object sender, RoutedEventArgs e)
    {
        _logCaseSensitive = !_logCaseSensitive;
        CaseButton.Background = _logCaseSensitive
            ? (Brush)FindResource("SelectionBrush")
            : Brushes.Transparent;
        RefreshCommitFilter();
    }

    /// <summary>
    /// 作者筛选变化后刷新日志。
    /// </summary>
    /// <param name="sender">作者下拉框。</param>
    /// <param name="e">选择变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void AuthorFilter_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressLogFilterEvents)
        {
            return;
        }
        _selectedAuthor = AuthorFilterComboBox.SelectedItem?.ToString() ?? "用户";
        RefreshCommitFilter();
    }

    /// <summary>
    /// 日期范围变化后刷新日志。
    /// </summary>
    /// <param name="sender">日期下拉框。</param>
    /// <param name="e">选择变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void DateFilter_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressLogFilterEvents || DateFilterComboBox?.SelectedItem is not ComboBoxItem item)
        {
            return;
        }
        _dateFilter = item.Tag?.ToString() ?? "all";
        RefreshCommitFilter();
    }

    /// <summary>
    /// 输入仓库相对路径并从 Git 重新读取该路径的提交历史。
    /// </summary>
    /// <param name="sender">路径筛选按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void PathFilter_Click(object sender, RoutedEventArgs e)
    {
        var value = PromptForText("路径筛选", "输入仓库相对路径，留空显示全部", _logPathFilter);
        if (value is null)
        {
            return;
        }
        _logPathFilter = value.Trim();
        await ReloadCommitsAsync();
    }

    /// <summary>
    /// 切换提交图谱显示状态。
    /// </summary>
    /// <param name="sender">图谱显示按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleCommitGraph_Click(object sender, RoutedEventArgs e)
    {
        _showCommitGraph = !_showCommitGraph;
        OnPropertyChanged(nameof(ShowCommitGraph));
    }

    /// <summary>
    /// 在最新优先和最早优先之间切换日志排序。
    /// </summary>
    /// <param name="sender">日期列标题按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleCommitSort_Click(object sender, RoutedEventArgs e)
    {
        _newestCommitFirst = !_newestCommitFirst;
        _commitView?.SortDescriptions.Clear();
        _commitView?.SortDescriptions.Add(new SortDescription(
            nameof(CommitInfo.AuthoredAt),
            _newestCommitFirst ? ListSortDirection.Descending : ListSortDirection.Ascending));
        if (!_newestCommitFirst && _showCommitGraph)
        {
            _showCommitGraph = false;
            OnPropertyChanged(nameof(ShowCommitGraph));
        }
    }

    /// <summary>
    /// 输入哈希、分支或标签并在当前日志中定位对应提交。
    /// </summary>
    /// <param name="sender">修订定位按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void GoToRevision_Click(object sender, RoutedEventArgs e)
    {
        var revision = PromptForText("转到修订", "哈希、分支或标签", string.Empty);
        if (string.IsNullOrWhiteSpace(revision))
        {
            return;
        }
        var target = revision.Trim();
        var commit = Commits.FirstOrDefault(item =>
            item.Hash.StartsWith(target, StringComparison.OrdinalIgnoreCase) ||
            item.Decorations.Any(decoration => decoration.Contains(target, StringComparison.OrdinalIgnoreCase)));
        if (commit is null)
        {
            StatusMessage = $"当前日志范围内没有找到 {target}。";
            return;
        }
        CommitList.SelectedItem = commit;
        CommitList.ScrollIntoView(commit);
    }

    /// <summary>
    /// 选择提交后更新状态信息。
    /// </summary>
    /// <param name="sender">提交列表。</param>
    /// <param name="e">选择变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CommitList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (CommitList.SelectedItem is CommitInfo commit)
        {
            StatusMessage = $"{commit.ShortHash} · {commit.Subject}";
        }
    }

    /// <summary>
    /// 刷新提交过滤器并处理无效正则表达式。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void RefreshCommitFilter()
    {
        try
        {
            _commitView?.Refresh();
            CommitFilterTextBox.BorderBrush = (Brush)FindResource("BorderBrush");
        }
        catch (ArgumentException)
        {
            CommitFilterTextBox.BorderBrush = (Brush)FindResource("DangerBrush");
        }
    }

    /// <summary>
    /// 判断提交是否匹配文本、作者和日期筛选。
    /// </summary>
    /// <param name="item">待判断的提交。</param>
    /// <returns>满足全部启用筛选时返回 true。</returns>
    private bool FilterCommit(object item)
    {
        if (item is not CommitInfo commit)
        {
            return false;
        }
        if (_selectedAuthor != "用户" && !commit.Author.Equals(_selectedAuthor, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }
        var cutoff = GetDateCutoff(_dateFilter);
        if (cutoff is not null && commit.AuthoredAt < cutoff.Value)
        {
            return false;
        }
        var keyword = CommitFilterTextBox?.Text ?? string.Empty;
        if (keyword.Length == 0)
        {
            return true;
        }
        var comparison = _logCaseSensitive ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
        var searchable = $"{commit.Subject}\n{commit.Hash}\n{commit.Author}\n{string.Join(' ', commit.Decorations)}";
        if (!_logRegexEnabled)
        {
            return searchable.Contains(keyword, comparison);
        }
        var options = _logCaseSensitive ? RegexOptions.None : RegexOptions.IgnoreCase;
        return Regex.IsMatch(searchable, keyword, options, TimeSpan.FromMilliseconds(100));
    }

    /// <summary>
    /// 根据日志日期筛选标识计算最早允许时间。
    /// </summary>
    /// <param name="filter">日期筛选标识。</param>
    /// <returns>全部日期返回空值，其余返回本地起始时间。</returns>
    private static DateTimeOffset? GetDateCutoff(string filter)
    {
        var now = DateTimeOffset.Now;
        return filter switch
        {
            "today" => new DateTimeOffset(now.Date, now.Offset),
            "week" => now.AddDays(-7),
            "month" => now.AddDays(-30),
            "year" => now.AddYears(-1),
            _ => null
        };
    }

    /// <summary>
    /// 按当前路径筛选重新读取提交并更新作者列表。
    /// </summary>
    /// <returns>表示日志重载完成的任务。</returns>
    private async Task ReloadCommitsAsync()
    {
        var repository = SelectedRepository;
        if (repository is null)
        {
            return;
        }
        BeginBusy("正在刷新提交日志……");
        try
        {
            var commits = await _gitService.GetCommitsAsync(repository.Path, 250, default, _logPathFilter);
            ReplaceCollection(Commits, commits);
            PopulateAuthorFilter(commits);
            RefreshCommitFilter();
        }
        catch (Exception exception)
        {
            ShowError("刷新提交日志失败", exception.Message);
        }
        finally
        {
            EndBusy();
        }
    }

    /// <summary>
    /// 打开或关闭外观设置弹窗。
    /// </summary>
    /// <param name="sender">外观按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void AppearanceButton_Click(object sender, RoutedEventArgs e) => AppearancePopup.IsOpen = !AppearancePopup.IsOpen;

    /// <summary>
    /// 在黑白主题之间快速切换。
    /// </summary>
    /// <param name="sender">主题切换按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleTheme_Click(object sender, RoutedEventArgs e) => ApplyTheme(!_isDarkTheme, true);

    /// <summary>
    /// 应用深色主题。
    /// </summary>
    /// <param name="sender">黑色主题按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void SetDarkTheme_Click(object sender, RoutedEventArgs e) => ApplyTheme(true, true);

    /// <summary>
    /// 应用浅色主题。
    /// </summary>
    /// <param name="sender">白色主题按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void SetLightTheme_Click(object sender, RoutedEventArgs e) => ApplyTheme(false, true);

    /// <summary>
    /// 应用与 macOS 语义色完全对应的主题资源。
    /// </summary>
    /// <param name="isDark">是否使用深色主题。</param>
    /// <param name="persist">是否立即保存选择。</param>
    /// <returns>无返回值。</returns>
    private void ApplyTheme(bool isDark, bool persist)
    {
        _isDarkTheme = isDark;
        var colors = isDark
            ? new Dictionary<string, string>
            {
                ["WindowBackgroundBrush"] = "#09101A",
                ["WindowWashBrush"] = "#B309101A",
                ["TitleBarBrush"] = "#F20A0F17",
                ["TopBarBrush"] = "#E80C111B",
                ["PanelBackgroundBrush"] = "#E70B0F16",
                ["PanelStrongBrush"] = "#F0101722",
                ["PanelRaisedBrush"] = "#F5182130",
                ["BorderBrush"] = "#263447",
                ["DividerBrush"] = "#202B3B",
                ["TextBrush"] = "#E7EDF7",
                ["MutedTextBrush"] = "#919FAF",
                ["TertiaryTextBrush"] = "#667588",
                ["AccentBrush"] = "#599CFF",
                ["AccentSoftBrush"] = "#253F62",
                ["SelectionBrush"] = "#314C73",
                ["HoverBrush"] = "#293A50",
                ["SuccessBrush"] = "#50D997",
                ["WarningBrush"] = "#F5BA3D",
                ["RemoteBrush"] = "#B37DFA",
                ["GraphOrangeBrush"] = "#F29A45",
                ["GraphMintBrush"] = "#55D6B9",
                ["DangerBrush"] = "#FF646B",
                ["TerminalBackgroundBrush"] = "#0A0F16",
                ["TerminalTextBrush"] = "#DCE6F3"
            }
            : new Dictionary<string, string>
            {
                ["WindowBackgroundBrush"] = "#F0F2F7",
                ["WindowWashBrush"] = "#ADF0F2F7",
                ["TitleBarBrush"] = "#F4F5FA",
                ["TopBarBrush"] = "#DCFFFFFF",
                ["PanelBackgroundBrush"] = "#B8FFFFFF",
                ["PanelStrongBrush"] = "#D8FFFFFF",
                ["PanelRaisedBrush"] = "#E8FFFFFF",
                ["BorderBrush"] = "#CCD2DC",
                ["DividerBrush"] = "#D9DEE7",
                ["TextBrush"] = "#151A24",
                ["MutedTextBrush"] = "#667181",
                ["TertiaryTextBrush"] = "#929BA8",
                ["AccentBrush"] = "#1A6FEB",
                ["AccentSoftBrush"] = "#D6E7FF",
                ["SelectionBrush"] = "#CFE2FF",
                ["HoverBrush"] = "#EAF1FA",
                ["SuccessBrush"] = "#15935B",
                ["WarningBrush"] = "#B86B06",
                ["RemoteBrush"] = "#7847BF",
                ["GraphOrangeBrush"] = "#E68424",
                ["GraphMintBrush"] = "#28BFA0",
                ["DangerBrush"] = "#C9303B",
                ["TerminalBackgroundBrush"] = "#F7F9FC",
                ["TerminalTextBrush"] = "#252B36"
            };
        foreach (var (key, value) in colors)
        {
            System.Windows.Application.Current.Resources[key] = new SolidColorBrush(
                (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(value));
        }
        DarkThemeButton.Background = isDark ? (Brush)FindResource("AccentBrush") : (Brush)FindResource("PanelRaisedBrush");
        DarkThemeButton.Foreground = isDark ? Brushes.White : (Brush)FindResource("TextBrush");
        LightThemeButton.Background = !isDark ? (Brush)FindResource("AccentBrush") : (Brush)FindResource("PanelRaisedBrush");
        LightThemeButton.Foreground = !isDark ? Brushes.White : (Brush)FindResource("TextBrush");
        ThemeModeIcon.Icon = isDark
            ? FluentIcons.Common.Icon.WeatherMoon
            : FluentIcons.Common.Icon.WeatherSunny;
        BackgroundWash.Opacity = BackgroundImage.Source is null ? 1 : (isDark ? 0.68 : 0.72);
        if (persist)
        {
            _settings.Theme = isDark ? "dark" : "light";
            SaveUiSettings();
        }
    }

    /// <summary>
    /// 选择并加载一张本地背景图片。
    /// </summary>
    /// <param name="sender">选择图片按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ChooseBackground_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Title = "选择 GitLite 背景图片",
            Filter = "图片文件|*.png;*.jpg;*.jpeg;*.bmp;*.webp|所有文件|*.*",
            CheckFileExists = true,
            Multiselect = false
        };
        if (dialog.ShowDialog(this) != true)
        {
            return;
        }
        if (LoadBackgroundImage(dialog.FileName))
        {
            _settings.BackgroundPath = dialog.FileName;
            SaveUiSettings();
        }
    }

    /// <summary>
    /// 移除当前背景图片并恢复主题纯色背景。
    /// </summary>
    /// <param name="sender">移除背景按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ClearBackground_Click(object sender, RoutedEventArgs e)
    {
        BackgroundImage.Source = null;
        BackgroundImage.Opacity = 0;
        BackgroundWash.Opacity = 1;
        BackgroundFileNameText.Text = string.Empty;
        _settings.BackgroundPath = null;
        SaveUiSettings();
    }

    /// <summary>
    /// 背景可见度或模糊度变化时实时更新预览并保存。
    /// </summary>
    /// <param name="sender">发生变化的滑块。</param>
    /// <param name="e">滑块数值变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void AppearanceSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (BackgroundOpacityLabel is null || BackgroundBlurLabel is null || BackgroundBlurEffect is null)
        {
            return;
        }
        BackgroundOpacityLabel.Text = $"背景可见度 {Math.Round(BackgroundOpacitySlider.Value * 100):0}%";
        BackgroundBlurLabel.Text = $"背景模糊 {Math.Round(BackgroundBlurSlider.Value):0}";
        BackgroundBlurEffect.Radius = BackgroundBlurSlider.Value;
        if (BackgroundImage.Source is not null)
        {
            BackgroundImage.Opacity = BackgroundOpacitySlider.Value;
        }
        if (_isInitializingAppearance)
        {
            return;
        }
        _settings.BackgroundOpacity = BackgroundOpacitySlider.Value;
        _settings.BackgroundBlur = BackgroundBlurSlider.Value;
        SaveUiSettings();
    }

    /// <summary>
    /// 从磁盘读取背景图片并解除源文件占用。
    /// </summary>
    /// <param name="path">背景图片绝对路径。</param>
    /// <returns>加载成功时返回 true。</returns>
    private bool LoadBackgroundImage(string path)
    {
        try
        {
            if (!File.Exists(path))
            {
                return false;
            }
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.UriSource = new Uri(path, UriKind.Absolute);
            image.EndInit();
            image.Freeze();
            BackgroundImage.Source = image;
            BackgroundImage.Opacity = BackgroundOpacitySlider.Value;
            BackgroundWash.Opacity = _isDarkTheme ? 0.68 : 0.72;
            BackgroundFileNameText.Text = Path.GetFileName(path);
            return true;
        }
        catch (Exception exception)
        {
            ShowError("无法读取背景图片", exception.Message);
            return false;
        }
    }

    /// <summary>
    /// 应用设置文件中的主题和背景参数。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ApplySavedAppearance()
    {
        BackgroundOpacitySlider.Value = Math.Clamp(_settings.BackgroundOpacity, 0.2, 1);
        BackgroundBlurSlider.Value = Math.Clamp(_settings.BackgroundBlur, 0, 16);
        ApplyTheme(_settings.Theme.Equals("dark", StringComparison.OrdinalIgnoreCase), false);
        if (!string.IsNullOrWhiteSpace(_settings.BackgroundPath))
        {
            LoadBackgroundImage(_settings.BackgroundPath);
        }
    }

    /// <summary>
    /// 应用设置文件中的侧栏宽度、折叠状态和终端高度。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ApplySavedLayout()
    {
        if (_settings.LayoutVersion < 3)
        {
            _settings.RepositoryPaneWidth = 291;
            _settings.BranchPaneWidth = 209;
            _settings.LayoutVersion = 3;
        }
        _lastRepositoryPaneWidth = Math.Clamp(_settings.RepositoryPaneWidth, 160, 480);
        _lastBranchPaneWidth = Math.Clamp(_settings.BranchPaneWidth, 180, 520);
        _isRepositoryPaneCollapsed = _settings.RepositoryPaneCollapsed;
        _isBranchPaneCollapsed = _settings.BranchPaneCollapsed;
        _isTerminalExpanded = _settings.TerminalExpanded;
        ApplyRepositoryPaneState();
        ApplyBranchPaneState();
        ApplyTerminalState();
    }

    /// <summary>
    /// 保存当前工作区、主题、背景、收藏和面板布局。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void SaveUiSettings()
    {
        if (!_isRepositoryPaneCollapsed && RepositoryColumn.ActualWidth > 100)
        {
            _lastRepositoryPaneWidth = RepositoryColumn.ActualWidth;
        }
        if (!_isBranchPaneCollapsed && BranchColumn.ActualWidth > 100)
        {
            _lastBranchPaneWidth = BranchColumn.ActualWidth;
        }
        _settings.WorkspacePath = Directory.Exists(WorkspacePath) ? WorkspacePath : _settings.WorkspacePath;
        _settings.Theme = _isDarkTheme ? "dark" : "light";
        _settings.BackgroundOpacity = BackgroundOpacitySlider?.Value ?? _settings.BackgroundOpacity;
        _settings.BackgroundBlur = BackgroundBlurSlider?.Value ?? _settings.BackgroundBlur;
        _settings.RepositoryPaneWidth = _lastRepositoryPaneWidth;
        _settings.BranchPaneWidth = _lastBranchPaneWidth;
        _settings.RepositoryPaneCollapsed = _isRepositoryPaneCollapsed;
        _settings.BranchPaneCollapsed = _isBranchPaneCollapsed;
        _settings.TerminalExpanded = _isTerminalExpanded;
        _settings.LayoutVersion = 3;
        _settings.UnfavoriteRepositoryPaths = Repositories
            .Where(repository => !repository.IsFavorite)
            .Select(repository => repository.Path)
            .ToArray();
        _settings.FavoriteBranchIds = SelectedRepository is null
            ? _settings.FavoriteBranchIds
            : _settings.FavoriteBranchIds
                .Where(value => !value.StartsWith(SelectedRepository.Path + "|", StringComparison.OrdinalIgnoreCase))
                .Concat(_branches.Where(branch => branch.IsFavorite)
                    .Select(branch => $"{SelectedRepository.Path}|{branch.Id}"))
                .Distinct(StringComparer.Ordinal)
                .ToArray();
        _workspaceService.SaveSettings(_settings);
    }

    /// <summary>
    /// 重新读取当前工作区和所选仓库的最新状态。
    /// </summary>
    /// <param name="sender">刷新按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Refresh_Click(object sender, RoutedEventArgs e)
    {
        if (SelectedRepository is null)
        {
            await ScanWorkspaceAsync();
            return;
        }
        await LoadSelectedRepositoryAsync();
    }

    /// <summary>
    /// 选择文件变更后异步读取对应的差异文本。
    /// </summary>
    /// <param name="sender">文件变更列表。</param>
    /// <param name="e">选择变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void ChangeList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        var repository = SelectedRepository;
        if (repository is null || ChangeList.SelectedItem is not WorkingTreeChange change)
        {
            DiffText.Text = "选择一个变更以查看 Diff。";
            return;
        }
        _diffSource?.Cancel();
        _diffSource?.Dispose();
        _diffSource = new CancellationTokenSource();
        DiffText.Text = "正在读取 Diff……";
        try
        {
            DiffText.Text = await _gitService.GetDiffAsync(repository.Path, change, _diffSource.Token);
            if (string.IsNullOrEmpty(DiffText.Text))
            {
                DiffText.Text = "该文件在当前区域没有可显示的差异。";
            }
        }
        catch (OperationCanceledException)
        {
            // 切换文件时忽略上一项的取消结果。
        }
        catch (Exception exception)
        {
            DiffText.Text = $"读取 Diff 失败：{exception.Message}";
        }
    }

    /// <summary>
    /// 暂存当前选择的文件变更。
    /// </summary>
    /// <param name="sender">暂存按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Stage_Click(object sender, RoutedEventArgs e)
    {
        if (ChangeList.SelectedItem is WorkingTreeChange change)
        {
            await RunMutationAsync(["add", "--", change.Path], $"已暂存 {change.Path}。", false);
        }
    }

    /// <summary>
    /// 取消暂存当前选择的文件变更。
    /// </summary>
    /// <param name="sender">取消暂存按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Unstage_Click(object sender, RoutedEventArgs e)
    {
        if (ChangeList.SelectedItem is WorkingTreeChange change)
        {
            await RunMutationAsync(["restore", "--staged", "--", change.Path], $"已取消暂存 {change.Path}。", false);
        }
    }

    /// <summary>
    /// 暂存当前仓库中的全部文件变更。
    /// </summary>
    /// <param name="sender">全部暂存按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void StageAll_Click(object sender, RoutedEventArgs e) =>
        await RunMutationAsync(["add", "--all"], "已暂存全部变更。", false);

    /// <summary>
    /// 使用输入的中文或英文提交信息创建一次 Git 提交。
    /// </summary>
    /// <param name="sender">提交按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Commit_Click(object sender, RoutedEventArgs e)
    {
        var message = CommitMessageTextBox.Text.Trim();
        if (message.Length == 0)
        {
            ShowError("无法提交", "请输入提交信息。此项目约定提交信息使用中文。");
            return;
        }
        var succeeded = await RunMutationAsync(["commit", "-m", message], "提交完成。", false);
        if (succeeded)
        {
            CommitMessageTextBox.Clear();
        }
    }

    /// <summary>
    /// 展开或收起底部 Git 终端面板。
    /// </summary>
    /// <param name="sender">终端标题或箭头按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleTerminal_Click(object sender, RoutedEventArgs e)
    {
        _isTerminalExpanded = !_isTerminalExpanded;
        ApplyTerminalState();
        SaveUiSettings();
    }

    /// <summary>
    /// 按当前状态设置终端高度和工具按钮可见性。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ApplyTerminalState()
    {
        var expandedHeight = Math.Clamp(_settings.TerminalHeight, 130, 420);
        TerminalRow.Height = new GridLength(_isTerminalExpanded ? expandedHeight : 36);
        TerminalChevronIcon.Icon = _isTerminalExpanded
            ? FluentIcons.Common.Icon.ChevronDown
            : FluentIcons.Common.Icon.ChevronUp;
        ClearTerminalButton.Visibility = _isTerminalExpanded ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>
    /// 清空当前终端输出内容。
    /// </summary>
    /// <param name="sender">清空按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ClearTerminal_Click(object sender, RoutedEventArgs e) => TerminalOutput.Clear();

    /// <summary>
    /// 执行终端输入框中的 Git 子命令。
    /// </summary>
    /// <param name="sender">运行按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void RunTerminal_Click(object sender, RoutedEventArgs e) => await RunTerminalInputAsync();

    /// <summary>
    /// 在终端输入框按回车时执行命令。
    /// </summary>
    /// <param name="sender">终端输入框。</param>
    /// <param name="e">键盘事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void TerminalInput_KeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key != Key.Enter)
        {
            return;
        }
        e.Handled = true;
        await RunTerminalInputAsync();
    }

    /// <summary>
    /// 解析并执行终端输入框中的仓库级 Git 子命令。
    /// </summary>
    /// <returns>表示命令执行结束的任务。</returns>
    private async Task RunTerminalInputAsync()
    {
        var repository = SelectedRepository;
        var input = TerminalInput.Text.Trim();
        if (repository is null || input.Length == 0)
        {
            return;
        }
        var arguments = TokenizeCommand(input).ToList();
        if (arguments.Count > 0 && arguments[0].Equals("git", StringComparison.OrdinalIgnoreCase))
        {
            arguments.RemoveAt(0);
        }
        var validationError = ValidateTerminalArguments(arguments);
        if (validationError is not null)
        {
            ShowError("无法执行命令", validationError);
            return;
        }
        TerminalInput.Clear();
        _isTerminalExpanded = true;
        ApplyTerminalState();
        BeginBusy("正在执行 Git 命令……");
        try
        {
            var result = await _gitService.RunAsync(repository.Path, arguments);
            AppendTerminal(result);
            StatusMessage = result.IsSuccess ? "命令执行完成。" : $"命令失败，退出码 {result.ExitCode}。";
            if (result.IsSuccess && arguments[0] is not "show" and not "diff" and not "log")
            {
                await LoadSelectedRepositoryAsync();
            }
        }
        finally
        {
            EndBusy();
        }
    }

    /// <summary>
    /// 在当前仓库执行会改变状态的 Git 命令并统一刷新界面。
    /// </summary>
    /// <param name="arguments">不包含 git 的参数列表。</param>
    /// <param name="successMessage">命令成功后显示的状态文本。</param>
    /// <param name="confirmDestructive">是否在执行前显示确认对话框。</param>
    /// <returns>命令成功时返回 true。</returns>
    private async Task<bool> RunMutationAsync(
        IReadOnlyList<string> arguments,
        string successMessage,
        bool confirmDestructive = false)
    {
        var repository = SelectedRepository;
        if (repository is null)
        {
            return false;
        }
        if (confirmDestructive && System.Windows.MessageBox.Show(
                this,
                $"确定执行 git {string.Join(' ', arguments)}？",
                "确认 Git 操作",
                MessageBoxButton.OKCancel,
                MessageBoxImage.Warning) != MessageBoxResult.OK)
        {
            return false;
        }
        BeginBusy("正在执行 Git 操作……");
        try
        {
            var result = await _gitService.RunAsync(repository.Path, arguments);
            AppendTerminal(result);
            if (!result.IsSuccess)
            {
                ShowError("Git 操作失败", result.CombinedOutput.Length == 0 ? $"退出码 {result.ExitCode}" : result.CombinedOutput);
                return false;
            }
            StatusMessage = successMessage;
            await LoadSelectedRepositoryAsync();
            return true;
        }
        finally
        {
            EndBusy();
        }
    }

    /// <summary>
    /// 把一次 Git 调用的命令与输出附加到底部终端。
    /// </summary>
    /// <param name="result">Git 命令执行结果。</param>
    /// <returns>无返回值。</returns>
    private void AppendTerminal(GitResult result)
    {
        var builder = new StringBuilder();
        if (TerminalOutput.Text.Length > 0)
        {
            builder.AppendLine();
        }
        builder.Append("❯ ").AppendLine(result.Command);
        if (result.StandardOutput.Length > 0)
        {
            builder.AppendLine(result.StandardOutput.TrimEnd());
        }
        if (result.StandardError.Length > 0)
        {
            builder.AppendLine(result.StandardError.TrimEnd());
        }
        if (!result.IsSuccess)
        {
            builder.Append("[退出码 ").Append(result.ExitCode).AppendLine("]");
        }
        TerminalOutput.AppendText(builder.ToString());
        TerminalOutput.ScrollToEnd();
    }

    /// <summary>
    /// 按双引号和单引号规则拆分 Git 命令参数。
    /// </summary>
    /// <param name="command">用户输入的 Git 子命令文本。</param>
    /// <returns>去除外围引号后的参数序列。</returns>
    private static IReadOnlyList<string> TokenizeCommand(string command)
    {
        var matches = Regex.Matches(command, "[^\\s\\\"']+|\\\"([^\\\"]*)\\\"|'([^']*)'");
        return matches
            .Select(match => match.Groups[1].Success
                ? match.Groups[1].Value
                : match.Groups[2].Success ? match.Groups[2].Value : match.Value)
            .ToArray();
    }

    /// <summary>
    /// 验证终端输入确实是非交互的 Git 子命令参数。
    /// </summary>
    /// <param name="arguments">已拆分且不包含 git 的参数列表。</param>
    /// <returns>有效时返回空值，否则返回中文错误原因。</returns>
    private static string? ValidateTerminalArguments(IReadOnlyList<string> arguments)
    {
        if (arguments.Count == 0)
        {
            return "请输入 Git 子命令，例如 status。";
        }
        if (arguments.Any(argument => argument.IndexOfAny(['\r', '\n', '\0']) >= 0))
        {
            return "命令参数不能包含换行或空字符。";
        }
        var boundaryOptions = new[] { "--git-dir", "--work-tree", "--exec-path", "--namespace" };
        if (arguments.Any(argument =>
                argument.Equals("-C", StringComparison.Ordinal) ||
                argument.StartsWith("-C", StringComparison.Ordinal) && argument.Length > 2 ||
                boundaryOptions.Any(option =>
                    argument.Equals(option, StringComparison.Ordinal) ||
                    argument.StartsWith(option + "=", StringComparison.Ordinal))))
        {
            return "内置终端不允许改写当前仓库目录、工作树或 Git 执行路径。";
        }
        if (arguments[0] is "credential" or "credential-cache" or "credential-store")
        {
            return "内置终端不执行凭据读取命令。";
        }
        return null;
    }

    /// <summary>
    /// 清空当前仓库对应的分支、提交、变更和预览状态。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ClearRepositoryDetails()
    {
        SelectedRepository = null;
        SelectedReference = null;
        _branches.Clear();
        _tags.Clear();
        Changes.Clear();
        Commits.Clear();
        ReferenceTree.Clear();
        DiffText.Text = "选择一个变更以查看 Diff。";
    }

    /// <summary>
    /// 用新项目替换可观察集合并保持现有绑定实例不变。
    /// </summary>
    /// <typeparam name="T">集合元素类型。</typeparam>
    /// <param name="target">需要更新的可观察集合。</param>
    /// <param name="items">替换后的项目序列。</param>
    /// <returns>无返回值。</returns>
    private static void ReplaceCollection<T>(ObservableCollection<T> target, IEnumerable<T> items)
    {
        target.Clear();
        foreach (var item in items)
        {
            target.Add(item);
        }
    }

    /// <summary>
    /// 显示带标题、说明和默认值的单行文本输入对话框。
    /// </summary>
    /// <param name="title">对话框标题。</param>
    /// <param name="prompt">输入框上方的说明。</param>
    /// <param name="defaultValue">输入框初始内容。</param>
    /// <returns>确认时返回输入文本，取消时返回空值。</returns>
    private string? PromptForText(string title, string prompt, string defaultValue)
    {
        var input = new TextBox { Text = defaultValue, Margin = new Thickness(0, 10, 0, 14), MinWidth = 360 };
        var okButton = new Button { Content = "确定", IsDefault = true, MinWidth = 78 };
        var cancelButton = new Button { Content = "取消", IsCancel = true, MinWidth = 78 };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(cancelButton);
        buttons.Children.Add(okButton);
        var panel = new StackPanel { Margin = new Thickness(18) };
        panel.Children.Add(new TextBlock { Text = prompt, TextWrapping = TextWrapping.Wrap });
        panel.Children.Add(input);
        panel.Children.Add(buttons);
        var dialog = new Window
        {
            Title = title,
            Owner = this,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            SizeToContent = SizeToContent.WidthAndHeight,
            ResizeMode = ResizeMode.NoResize,
            Content = panel,
            ShowInTaskbar = false
        };
        okButton.Click += (_, _) => dialog.DialogResult = true;
        input.SelectAll();
        input.Focus();
        return dialog.ShowDialog() == true ? input.Text : null;
    }

    /// <summary>
    /// 在独立只读窗口中显示较长的文本结果。
    /// </summary>
    /// <param name="title">窗口标题。</param>
    /// <param name="text">需要显示的文本。</param>
    /// <returns>无返回值。</returns>
    private void ShowTextWindow(string title, string text)
    {
        var viewer = new TextBox
        {
            Text = text,
            IsReadOnly = true,
            AcceptsReturn = true,
            AcceptsTab = true,
            TextWrapping = TextWrapping.NoWrap,
            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
            FontSize = 12,
            Margin = new Thickness(8),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        var window = new Window
        {
            Title = title,
            Owner = this,
            Width = 920,
            Height = 640,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Content = viewer
        };
        window.Show();
    }

    /// <summary>
    /// 进入忙碌状态并更新状态栏提示。
    /// </summary>
    /// <param name="message">展示给用户的操作说明。</param>
    /// <returns>无返回值。</returns>
    private void BeginBusy(string message)
    {
        _busyOperationCount++;
        StatusMessage = message;
        OnPropertyChanged(nameof(IsBusy));
    }

    /// <summary>
    /// 结束一次忙碌操作并在全部结束后恢复就绪状态。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void EndBusy()
    {
        _busyOperationCount = Math.Max(0, _busyOperationCount - 1);
        if (_busyOperationCount == 0 && StatusMessage.Contains('…'))
        {
            StatusMessage = "就绪";
        }
        OnPropertyChanged(nameof(IsBusy));
    }

    /// <summary>
    /// 显示中文错误对话框并同步更新底部状态文本。
    /// </summary>
    /// <param name="title">错误标题。</param>
    /// <param name="message">错误详情。</param>
    /// <returns>无返回值。</returns>
    private void ShowError(string title, string message)
    {
        StatusMessage = title;
        System.Windows.MessageBox.Show(this, message, title, MessageBoxButton.OK, MessageBoxImage.Error);
    }

    /// <summary>
    /// 比较并设置字段，在变化时发送属性通知。
    /// </summary>
    /// <typeparam name="T">字段值类型。</typeparam>
    /// <param name="field">需要更新的字段引用。</param>
    /// <param name="value">目标值。</param>
    /// <param name="propertyName">调用方属性名。</param>
    /// <returns>字段发生变化时返回 true。</returns>
    private bool SetField<T>(ref T field, T value, [CallerMemberName] string? propertyName = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value))
        {
            return false;
        }
        field = value;
        OnPropertyChanged(propertyName);
        return true;
    }

    /// <summary>
    /// 向 WPF 绑定系统发送属性变化通知。
    /// </summary>
    /// <param name="propertyName">发生变化的属性名。</param>
    /// <returns>无返回值。</returns>
    private void OnPropertyChanged([CallerMemberName] string? propertyName = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
}

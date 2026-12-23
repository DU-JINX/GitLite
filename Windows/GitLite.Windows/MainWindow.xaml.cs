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
using CheckBox = System.Windows.Controls.CheckBox;
using FontFamily = System.Windows.Media.FontFamily;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using TextBox = System.Windows.Controls.TextBox;
using TreeView = System.Windows.Controls.TreeView;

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
    private ChangeTreeNode? _selectedChangeNode;
    private string _workspacePath = "选择工作区";
    private string _statusMessage = "就绪";
    private string _authorDisplay = "未配置 Git 作者";
    private string _selectedChangePath = "Diff 预览";
    private string _selectedChangeStatus = string.Empty;
    private string _selectedAuthor = "用户";
    private string? _currentAuthorEmail;
    private string _dateFilter = "all";
    private string _logPathFilter = string.Empty;
    private int _busyOperationCount;
    private const int TerminalCharacterLimit = 300_000;
    private bool _suppressRepositorySelection;
    private bool _suppressLogFilterEvents;
    private bool _isDarkTheme;
    private bool _isRepositoryPaneCollapsed;
    private bool _isBranchPaneCollapsed;
    private bool _isTerminalExpanded;
    private bool _showsUnfavoriteRepositories;
    private bool _showsOnlyMyBranches;
    private bool _logRegexEnabled;
    private bool _logCaseSensitive;
    private bool _newestCommitFirst = true;
    private bool _showCommitGraph = true;
    private bool _isInitializingAppearance = true;
    private double _lastRepositoryPaneWidth = 333;
    private double _lastBranchPaneWidth = 231;
    private double _lastChangesPaneWidth = 380;

    public event PropertyChangedEventHandler? PropertyChanged;

    public ObservableCollection<RepositorySummary> Repositories { get; } = [];
    public ObservableCollection<WorkingTreeChange> Changes { get; } = [];
    public ObservableCollection<CommitInfo> Commits { get; } = [];
    public ObservableCollection<ReferenceTreeNode> ReferenceTree { get; } = [];
    public ObservableCollection<ChangeTreeNode> ChangeTree { get; } = [];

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

    public string AuthorDisplay
    {
        get => _authorDisplay;
        private set => SetField(ref _authorDisplay, value);
    }

    public string SelectedChangePath
    {
        get => _selectedChangePath;
        private set => SetField(ref _selectedChangePath, value);
    }

    public string SelectedChangeStatus
    {
        get => _selectedChangeStatus;
        private set => SetField(ref _selectedChangeStatus, value);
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
    public string UnfavoriteRepositoryLabel =>
        $"未收藏项目 · {Repositories.Count(repository => !repository.IsFavorite)}";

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
    /// 右键点击树行或提交行时先同步选择，确保上下文菜单作用于指针下的项目。
    /// </summary>
    /// <param name="sender">分支树、变更树或提交列表。</param>
    /// <param name="e">鼠标右键事件参数。</param>
    /// <returns>无返回值。</returns>
    private void SelectContextItem_PreviewMouseRightButtonDown(object sender, MouseButtonEventArgs e)
    {
        var source = e.OriginalSource as DependencyObject;
        if (sender is TreeView)
        {
            var treeItem = FindVisualParent<TreeViewItem>(source);
            if (treeItem is not null)
            {
                treeItem.IsSelected = true;
                treeItem.Focus();
            }
            return;
        }
        var listItem = FindVisualParent<ListBoxItem>(source);
        if (listItem is not null)
        {
            listItem.IsSelected = true;
            listItem.Focus();
        }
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
            OnPropertyChanged(nameof(UnfavoriteRepositoryLabel));
            _repositoryView?.Refresh();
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
        var next = RepositoryList.SelectedItem as RepositorySummary;
        if (next?.Path != SelectedRepository?.Path)
        {
            _detailsSource?.Cancel();
            _diffSource?.Cancel();
            ClearRepositoryDetails();
            AmendCommitCheckBox.IsChecked = false;
        }
        SelectedRepository = next;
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
    /// <param name="propagateError">写入后的刷新失败时，是否交由调用方统一报告。</param>
    /// <returns>表示读取完成的任务。</returns>
    private async Task LoadSelectedRepositoryAsync(bool propagateError = false)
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
            var details = await _gitService.GetDetailsAsync(
                repository.Path,
                token,
                _settings.ShowIgnoredChanges);
            if (token.IsCancellationRequested || SelectedRepository?.Path != repository.Path)
            {
                return;
            }
            _diffSource?.Cancel();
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
            BuildChangeTree(repository.Name);
            PopulateAuthorFilter(details.Commits);
            AuthorDisplay = details.AuthorName is null
                ? "未配置 Git 作者"
                : details.AuthorEmail is null
                    ? details.AuthorName
                    : $"{details.AuthorName} <{details.AuthorEmail}>";
            SelectedChangePath = "Diff 预览";
            SelectedChangeStatus = string.Empty;
            DiffText.Text = details.Changes.Count == 0 ? "工作区干净。" : "选择一个变更以查看 Diff。";
            UpdateRepositorySummary(details.Summary with { IsFavorite = repository.IsFavorite });
            SelectedReference = FindCurrentBranchNode(ReferenceTree);
            if (SelectedReference is not null)
            {
                SelectedReference.IsSelected = true;
            }
            StatusMessage = $"{details.Summary.Name} · {details.Summary.Branch} · {details.Changes.Count} 个变更";
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            // 快速切换仓库时旧读取被取消，无需覆盖新仓库状态。
        }
        catch (Exception exception)
        {
            if (token.IsCancellationRequested || SelectedRepository?.Path != repository.Path) return;
            if (propagateError) throw;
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
    /// 按 macOS 版的状态、仓库模块和目录层级构建变更树。
    /// </summary>
    /// <param name="repositoryName">当前仓库显示名称。</param>
    /// <returns>无返回值。</returns>
    private void BuildChangeTree(string repositoryName)
    {
        // 1. 将同一文件按暂存区和工作区状态拆到对应分组。
        var conflicts = Changes.Where(change => change.IsConflicted).ToArray();
        var staged = Changes.Where(change => change.HasStagedChanges && !change.IsConflicted).ToArray();
        var changed = Changes.Where(change =>
            change.HasUnstagedChanges &&
            !change.IsConflicted &&
            !change.IsUntracked &&
            !change.IsIgnored).ToArray();
        var untracked = Changes.Where(change => change.IsUntracked).ToArray();
        var ignored = Changes.Where(change => change.IsIgnored).ToArray();

        // 2. 使用与 macOS 相同的分组顺序和默认展开状态创建节点。
        var roots = new List<ChangeTreeNode>();
        AddChangeSection(roots, "conflicts", "合并冲突", conflicts, ChangeDiffScope.Unstaged, false, true, repositoryName);
        AddChangeSection(roots, "staged", "已暂存", staged, ChangeDiffScope.Staged, true, false, repositoryName);
        AddChangeSection(roots, "changed", "更改", changed, ChangeDiffScope.Unstaged, true, false, repositoryName);
        AddChangeSection(roots, "untracked", "未进行版本管理的文件", untracked, ChangeDiffScope.Unstaged, true, false, repositoryName);
        AddChangeSection(roots, "ignored", "忽略的文件", ignored, ChangeDiffScope.Unstaged, true, false, repositoryName);

        // 3. 原位替换绑定集合，并同步空工作区状态。
        ReplaceCollection(ChangeTree, roots);
        CleanWorkspacePanel.Visibility = roots.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        ChangeTreeView.Visibility = roots.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        _selectedChangeNode = null;
    }

    /// <summary>
    /// 向变更树加入一个非空状态分组及其仓库模块节点。
    /// </summary>
    /// <param name="roots">变更树根节点集合。</param>
    /// <param name="id">状态分组稳定标识。</param>
    /// <param name="title">状态分组标题。</param>
    /// <param name="changes">属于该状态的文件变更。</param>
    /// <param name="scope">预览差异使用的 Git 区域。</param>
    /// <param name="allowsStaging">该状态是否允许暂存或取消暂存。</param>
    /// <param name="isConflict">是否为冲突状态。</param>
    /// <param name="repositoryName">仓库模块显示名称。</param>
    /// <returns>无返回值。</returns>
    private void AddChangeSection(
        ICollection<ChangeTreeNode> roots,
        string id,
        string title,
        IReadOnlyList<WorkingTreeChange> changes,
        ChangeDiffScope scope,
        bool allowsStaging,
        bool isConflict,
        string repositoryName)
    {
        if (changes.Count == 0)
        {
            return;
        }
        var section = new ChangeTreeNode
        {
            Id = id,
            Name = title,
            SecondaryText = $"{changes.Count} 个文件",
            Kind = ChangeTreeNodeKind.Section,
            Scope = scope,
            AllowsStaging = allowsStaging,
            IsChecked = scope == ChangeDiffScope.Staged,
            IsConflict = isConflict
        };
        var parent = section;
        if (_settings.GroupChangesByModule)
        {
            var module = new ChangeTreeNode
            {
                Id = $"{id}:module:{repositoryName}",
                Name = repositoryName,
                Kind = ChangeTreeNodeKind.Module,
                Scope = scope,
                AllowsStaging = allowsStaging,
                IsChecked = scope == ChangeDiffScope.Staged,
                IsConflict = isConflict
            };
            section.Children.Add(module);
            parent = module;
        }
        foreach (var change in changes.OrderBy(change => change.Path, StringComparer.OrdinalIgnoreCase))
        {
            AddChangePath(
                parent,
                id,
                change,
                scope,
                allowsStaging,
                isConflict,
                _settings.GroupChangesByDirectory);
        }
        roots.Add(section);
    }

    /// <summary>
    /// 将单个文件按仓库相对路径插入目录树。
    /// </summary>
    /// <param name="root">状态或仓库模块根节点。</param>
    /// <param name="sectionId">所属状态分组标识。</param>
    /// <param name="change">真实文件变更。</param>
    /// <param name="scope">预览差异使用的 Git 区域。</param>
    /// <param name="allowsStaging">是否允许暂存切换。</param>
    /// <param name="isConflict">是否为冲突变更。</param>
    /// <param name="groupsByDirectory">是否按路径生成目录节点。</param>
    /// <returns>无返回值。</returns>
    private static void AddChangePath(
        ChangeTreeNode root,
        string sectionId,
        WorkingTreeChange change,
        ChangeDiffScope scope,
        bool allowsStaging,
        bool isConflict,
        bool groupsByDirectory)
    {
        var components = change.Path
            .Replace('\\', '/')
            .Split('/', StringSplitOptions.RemoveEmptyEntries);
        var parent = root;
        var directoryCount = groupsByDirectory ? Math.Max(0, components.Length - 1) : 0;
        for (var index = 0; index < directoryCount; index++)
        {
            var directoryPath = string.Join('/', components.Take(index + 1));
            var directoryId = $"{sectionId}:directory:{directoryPath}";
            var directory = parent.Children.FirstOrDefault(node => node.Id == directoryId);
            if (directory is null)
            {
                directory = new ChangeTreeNode
                {
                    Id = directoryId,
                    Name = components[index],
                    Kind = ChangeTreeNodeKind.Folder,
                    Scope = scope,
                    AllowsStaging = allowsStaging,
                    IsChecked = scope == ChangeDiffScope.Staged,
                    IsConflict = isConflict
                };
                parent.Children.Add(directory);
            }
            parent = directory;
        }
        parent.Children.Add(new ChangeTreeNode
        {
            Id = $"{sectionId}:file:{change.Path}",
            Name = groupsByDirectory ? change.FileName : change.Path,
            SecondaryText = change.StatusLabel,
            Kind = ChangeTreeNodeKind.File,
            Scope = scope,
            Change = change,
            AllowsStaging = allowsStaging,
            IsChecked = scope == ChangeDiffScope.Staged,
            IsConflict = isConflict
        });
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
        var keyword = RepositoryFilterTextBox?.Text.Trim() ?? string.Empty;
        var matchesKeyword = keyword.Length == 0 ||
                             repository.Name.Contains(keyword, StringComparison.OrdinalIgnoreCase) ||
                             repository.Path.Contains(keyword, StringComparison.OrdinalIgnoreCase) ||
                             repository.Branch.Contains(keyword, StringComparison.OrdinalIgnoreCase);
        if (!matchesKeyword)
        {
            return false;
        }
        return repository.IsFavorite || _showsUnfavoriteRepositories || keyword.Length > 0;
    }

    /// <summary>
    /// 展开或收起未收藏仓库，并在搜索时继续显示全部匹配项。
    /// </summary>
    /// <param name="sender">未收藏仓库入口按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleUnfavoriteRepositories_Click(object sender, RoutedEventArgs e)
    {
        _showsUnfavoriteRepositories = !_showsUnfavoriteRepositories;
        UnfavoriteRepositoriesChevron.Icon = _showsUnfavoriteRepositories
            ? FluentIcons.Common.Icon.ChevronDown
            : FluentIcons.Common.Icon.ChevronRight;
        _repositoryView?.Refresh();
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
        OnPropertyChanged(nameof(UnfavoriteRepositoryLabel));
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
    /// 结束拖动变更区分隔条后保存 macOS 对应的工具窗宽度。
    /// </summary>
    /// <param name="sender">变更区分隔条。</param>
    /// <param name="e">拖动完成事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ChangesSplitter_DragCompleted(object sender, DragCompletedEventArgs e)
    {
        _lastChangesPaneWidth = Math.Clamp(ChangesColumn.ActualWidth, 0, 720);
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
        BranchColumn.Width = new GridLength(_isBranchPaneCollapsed ? 36 : Math.Clamp(_lastBranchPaneWidth, 180, 520));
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
    /// 根据所选本地分支、远程分支或标签创建原生右键操作菜单。
    /// </summary>
    /// <param name="sender">分支树。</param>
    /// <param name="e">右键菜单打开事件参数。</param>
    /// <returns>无返回值。</returns>
    private void BranchTree_ContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        e.Handled = true;
        var selectedReference = SelectedReference;
        if (selectedReference is null || !selectedReference.CanSelect)
        {
            return;
        }
        var menu = new ContextMenu { PlacementTarget = BranchTree };
        if (selectedReference.Branch is BranchInfo branch)
        {
            menu.Items.Add(CreateMenuItem(
                branch.IsRemote ? "签出并跟踪" : "切换到此分支",
                async () => await CheckoutBranchAsync(branch),
                !branch.IsCurrent));
            if (!branch.IsRemote)
            {
                menu.Items.Add(CreateMenuItem("拉取", async () => await PullBranchAsync(branch), branch.IsCurrent));
                menu.Items.Add(CreateMenuItem("推送", async () => await PushBranchAsync(branch)));
            }
            menu.Items.Add(CreateMenuItem("获取", async () => await FetchBranchAsync(branch)));
            menu.Items.Add(new Separator());
            menu.Items.Add(CreateMenuItem("从此新建分支…", async () => await CreateBranchFromAsync(branch)));
            menu.Items.Add(CreateMenuItem("重命名…", async () => await RenameBranchAsync(branch), !branch.IsRemote));
            menu.Items.Add(CreateMenuItem("创建工作树…", async () => await CreateWorktreeAsync(branch)));
            if (!branch.IsCurrent)
            {
                menu.Items.Add(new Separator());
                menu.Items.Add(CreateMenuItem("合并到当前分支…", async () => await MergeBranchAsync(branch)));
                menu.Items.Add(CreateMenuItem("将当前分支变基到此处…", async () => await RebaseOntoBranchAsync(branch)));
                menu.Items.Add(CreateMenuItem("与当前分支比较", () => CompareBranch_Click(this, new RoutedEventArgs())));
            }
            menu.Items.Add(new Separator());
            menu.Items.Add(CreateMenuItem(branch.IsFavorite ? "取消收藏" : "收藏", () => ToggleFavoriteBranch(branch)));
            menu.Items.Add(CreateMenuItem("在日志中定位", () => NavigateBranchToLog_Click(this, new RoutedEventArgs())));
            menu.Items.Add(CreateMenuItem("复制分支名", () => System.Windows.Clipboard.SetText(branch.Name)));
            if (!branch.IsCurrent)
            {
                menu.Items.Add(new Separator());
                menu.Items.Add(CreateMenuItem("删除…", () => DeleteBranch_Click(this, new RoutedEventArgs())));
            }
        }
        else if (selectedReference.Tag is TagInfo tag)
        {
            menu.Items.Add(CreateMenuItem("在日志中定位", () => NavigateBranchToLog_Click(this, new RoutedEventArgs())));
            menu.Items.Add(CreateMenuItem("复制标签名", () => System.Windows.Clipboard.SetText(tag.Name)));
        }
        menu.IsOpen = menu.Items.Count > 0;
    }

    /// <summary>
    /// 切换本地分支，或从远程分支创建跟踪分支。
    /// </summary>
    /// <param name="branch">需要签出的分支。</param>
    /// <returns>表示签出完成的任务。</returns>
    private async Task CheckoutBranchAsync(BranchInfo branch)
    {
        if (branch.IsCurrent)
        {
            return;
        }
        var arguments = branch.IsRemote
            ? new[] { "switch", "--track", branch.Name }
            : new[] { "switch", branch.Name };
        await RunMutationAsync(arguments, $"已切换到 {branch.Name}。");
    }

    /// <summary>
    /// 从指定分支创建并切换到新本地分支。
    /// </summary>
    /// <param name="branch">新分支起点。</param>
    /// <returns>表示创建完成的任务。</returns>
    private async Task CreateBranchFromAsync(BranchInfo branch)
    {
        var name = PromptForText("新建分支", $"从 {branch.Name} 新建分支", string.Empty);
        if (string.IsNullOrWhiteSpace(name))
        {
            return;
        }
        var trimmedName = name.Trim();
        var arguments = branch.IsRemote
            ? new[] { "switch", "-c", trimmedName, "--track", branch.Name }
            : new[] { "switch", "-c", trimmedName, branch.Name };
        await RunMutationAsync(arguments, $"已创建并切换到 {trimmedName}。");
    }

    /// <summary>
    /// 重命名指定本地分支。
    /// </summary>
    /// <param name="branch">需要重命名的本地分支。</param>
    /// <returns>表示重命名完成的任务。</returns>
    private async Task RenameBranchAsync(BranchInfo branch)
    {
        if (branch.IsRemote)
        {
            return;
        }
        var name = PromptForText("重命名分支", branch.Name, branch.Name);
        if (string.IsNullOrWhiteSpace(name) || name.Trim() == branch.Name)
        {
            return;
        }
        await RunMutationAsync(["branch", "-m", branch.Name, name.Trim()], $"已重命名为 {name.Trim()}。");
    }

    /// <summary>
    /// 获取指定分支对应的远程引用。
    /// </summary>
    /// <param name="branch">本地或远程分支。</param>
    /// <returns>表示获取完成的任务。</returns>
    private async Task FetchBranchAsync(BranchInfo branch)
    {
        var remoteParts = branch.IsRemote
            ? branch.Name.Split('/', 2)
            : branch.Upstream?.Split('/', 2);
        if (remoteParts is not { Length: 2 })
        {
            await RunMutationAsync(["fetch", "--all", "--prune"], "Fetch 完成。");
            return;
        }
        await RunMutationAsync(["fetch", remoteParts[0], remoteParts[1]], $"已获取 {branch.Name}。");
    }

    /// <summary>
    /// 拉取当前本地分支的上游更新。
    /// </summary>
    /// <param name="branch">当前本地分支。</param>
    /// <returns>表示拉取完成的任务。</returns>
    private async Task PullBranchAsync(BranchInfo branch)
    {
        if (!branch.IsCurrent || branch.IsRemote)
        {
            return;
        }
        await RunMutationAsync(["pull", "--ff-only"], "Pull 完成。");
    }

    /// <summary>
    /// 推送指定本地分支到已有上游或首选远程。
    /// </summary>
    /// <param name="branch">需要推送的本地分支。</param>
    /// <returns>表示推送完成的任务。</returns>
    private async Task PushBranchAsync(BranchInfo branch)
    {
        if (branch.IsRemote || SelectedRepository is not { } repository) return;
        var arguments = BuildPushArguments(repository, branch.Name, branch.Upstream);
        if (arguments is not null)
            await RunMutationAsync(arguments, $"已推送 {branch.Name}。", target: repository);
    }

    /// <summary>
    /// 将指定分支合并到当前分支，并在执行前确认。
    /// </summary>
    /// <param name="branch">需要合并的来源分支。</param>
    /// <returns>表示合并完成的任务。</returns>
    private async Task MergeBranchAsync(BranchInfo branch)
    {
        await RunMutationAsync(["merge", "--no-edit", branch.Name], $"已合并 {branch.Name}。", true);
    }

    /// <summary>
    /// 将当前分支变基到指定分支，并在执行前确认。
    /// </summary>
    /// <param name="branch">变基目标分支。</param>
    /// <returns>表示变基完成的任务。</returns>
    private async Task RebaseOntoBranchAsync(BranchInfo branch)
    {
        await RunMutationAsync(["rebase", branch.Name], $"已变基到 {branch.Name}。", true);
    }

    /// <summary>
    /// 从指定分支在用户选择的目录创建 Git 工作树。
    /// </summary>
    /// <param name="branch">工作树起点分支。</param>
    /// <returns>表示工作树创建完成的任务。</returns>
    private async Task CreateWorktreeAsync(BranchInfo branch)
    {
        using var dialog = new System.Windows.Forms.FolderBrowserDialog
        {
            Description = $"选择 {branch.Name} 工作树所在目录",
            UseDescriptionForTitle = true,
            ShowNewFolderButton = true
        };
        if (dialog.ShowDialog() != System.Windows.Forms.DialogResult.OK)
        {
            return;
        }
        var newBranchName = PromptForText("创建工作树", "可选的新分支名称；留空直接使用所选分支", string.Empty);
        if (newBranchName is null)
        {
            return;
        }
        var arguments = new List<string> { "worktree", "add" };
        if (!string.IsNullOrWhiteSpace(newBranchName))
        {
            arguments.AddRange(["-b", newBranchName.Trim()]);
        }
        arguments.Add(dialog.SelectedPath);
        arguments.Add(branch.Name);
        await RunMutationAsync(arguments, $"已创建工作树 {dialog.SelectedPath}。");
    }

    /// <summary>
    /// 切换指定分支的收藏状态并重建分支树。
    /// </summary>
    /// <param name="branch">需要切换收藏状态的分支。</param>
    /// <returns>无返回值。</returns>
    private void ToggleFavoriteBranch(BranchInfo branch)
    {
        var index = _branches.FindIndex(item => item.Id == branch.Id);
        if (index < 0)
        {
            return;
        }
        _branches[index] = branch with { IsFavorite = !branch.IsFavorite };
        BuildReferenceTree(_currentAuthorEmail);
        SaveUiSettings();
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
            var result = await _gitService.RunAsync(repository.Path,
                ["diff", "--no-ext-diff", "--no-color", $"HEAD...{branch.Name}"], limitOutput: true);
            if (SelectedRepository?.Path != repository.Path) return;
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
        if (SelectedReference?.Branch is { } branch) await PushBranchAsync(branch);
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
    /// 为当前提交创建签出、命名、遴选、还原和复制操作菜单。
    /// </summary>
    /// <param name="sender">提交列表。</param>
    /// <param name="e">右键菜单打开事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CommitList_ContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        e.Handled = true;
        if (CommitList.SelectedItem is not CommitInfo commit)
        {
            return;
        }
        var menu = new ContextMenu { PlacementTarget = CommitList };
        menu.Items.Add(CreateMenuItem("签出修订", async () => await CheckoutCommitAsync(commit)));
        menu.Items.Add(CreateMenuItem("从提交新建分支…", async () => await CreateBranchAtCommitAsync(commit)));
        menu.Items.Add(CreateMenuItem("在提交创建标签…", async () => await CreateTagAtCommitAsync(commit)));
        menu.Items.Add(new Separator());
        menu.Items.Add(CreateMenuItem("Cherry-pick…", async () => await CherryPickCommitAsync(commit)));
        menu.Items.Add(CreateMenuItem("Revert…", async () => await RevertCommitAsync(commit)));
        menu.Items.Add(new Separator());
        menu.Items.Add(CreateMenuItem("复制提交哈希", () => System.Windows.Clipboard.SetText(commit.Hash)));
        menu.Items.Add(CreateMenuItem("复制提交主题", () => System.Windows.Clipboard.SetText(commit.Subject)));
        menu.IsOpen = true;
    }

    /// <summary>
    /// 以分离 HEAD 方式签出指定提交。
    /// </summary>
    /// <param name="commit">需要签出的提交。</param>
    /// <returns>表示签出完成的任务。</returns>
    private async Task CheckoutCommitAsync(CommitInfo commit)
    {
        await RunMutationAsync(["switch", "--detach", commit.Hash], $"已签出 {commit.ShortHash}。", true);
    }

    /// <summary>
    /// 从指定提交创建并切换到新分支。
    /// </summary>
    /// <param name="commit">新分支起点提交。</param>
    /// <returns>表示创建完成的任务。</returns>
    private async Task CreateBranchAtCommitAsync(CommitInfo commit)
    {
        var name = PromptForText("从提交新建分支", commit.ShortHash, string.Empty);
        if (string.IsNullOrWhiteSpace(name))
        {
            return;
        }
        await RunMutationAsync(
            ["switch", "-c", name.Trim(), commit.Hash],
            $"已创建并切换到 {name.Trim()}。");
    }

    /// <summary>
    /// 在指定提交创建轻量标签。
    /// </summary>
    /// <param name="commit">标签指向的提交。</param>
    /// <returns>表示标签创建完成的任务。</returns>
    private async Task CreateTagAtCommitAsync(CommitInfo commit)
    {
        var name = PromptForText("在提交创建标签", commit.ShortHash, string.Empty);
        if (string.IsNullOrWhiteSpace(name))
        {
            return;
        }
        await RunMutationAsync(["tag", name.Trim(), commit.Hash], $"已创建标签 {name.Trim()}。");
    }

    /// <summary>
    /// 确认后将指定提交遴选到当前分支。
    /// </summary>
    /// <param name="commit">需要遴选的提交。</param>
    /// <returns>表示遴选完成的任务。</returns>
    private async Task CherryPickCommitAsync(CommitInfo commit)
    {
        await RunMutationAsync(["cherry-pick", commit.Hash], $"已遴选 {commit.ShortHash}。", true);
    }

    /// <summary>
    /// 确认后通过新提交还原指定提交。
    /// </summary>
    /// <param name="commit">需要还原的提交。</param>
    /// <returns>表示还原完成的任务。</returns>
    private async Task RevertCommitAsync(CommitInfo commit)
    {
        await RunMutationAsync(["revert", "--no-edit", commit.Hash], $"已还原 {commit.ShortHash}。", true);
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
                ["WindowBackgroundBrush"] = "#090D13",
                ["WindowWashBrush"] = "#AD090D13",
                ["TitleBarBrush"] = "#F2090D13",
                ["TopBarBrush"] = "#F00B0F15",
                ["PanelBackgroundBrush"] = "#F00B0F15",
                ["PanelStrongBrush"] = "#FA10151D",
                ["PanelRaisedBrush"] = "#F50C1118",
                ["BorderBrush"] = "#212B3B",
                ["DividerBrush"] = "#16FFFFFF",
                ["TextBrush"] = "#E6EDF7",
                ["MutedTextBrush"] = "#91A1B8",
                ["TertiaryTextBrush"] = "#66758C",
                ["AccentBrush"] = "#599CFF",
                ["AccentSoftBrush"] = "#1F4273",
                ["SelectionBrush"] = "#1F304A",
                ["HoverBrush"] = "#26364B",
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
                ["WindowWashBrush"] = "#B8F0F2F7",
                ["TitleBarBrush"] = "#F4F5FA",
                ["TopBarBrush"] = "#F0F2F7",
                ["PanelBackgroundBrush"] = "#E8FFFFFF",
                ["PanelStrongBrush"] = "#FAFFFFFF",
                ["PanelRaisedBrush"] = "#F5FFFFFF",
                ["BorderBrush"] = "#C9D1DE",
                ["DividerBrush"] = "#13000000",
                ["TextBrush"] = "#141C29",
                ["MutedTextBrush"] = "#576578",
                ["TertiaryTextBrush"] = "#7D8A9C",
                ["AccentBrush"] = "#1A6BEB",
                ["AccentSoftBrush"] = "#CFE3FF",
                ["SelectionBrush"] = "#D6E6FC",
                ["HoverBrush"] = "#E7EDF6",
                ["SuccessBrush"] = "#149459",
                ["WarningBrush"] = "#BA730A",
                ["RemoteBrush"] = "#7847BF",
                ["GraphOrangeBrush"] = "#E68424",
                ["GraphMintBrush"] = "#28BFA0",
                ["DangerBrush"] = "#C92E38",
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
        if (_settings.LayoutVersion < 5)
        {
            _settings.RepositoryPaneWidth = 333;
            _settings.BranchPaneWidth = 231;
            _settings.ChangesPaneWidth = 380;
            _settings.LayoutVersion = 5;
        }
        _lastRepositoryPaneWidth = Math.Clamp(_settings.RepositoryPaneWidth, 160, 480);
        _lastBranchPaneWidth = Math.Clamp(_settings.BranchPaneWidth, 180, 520);
        _lastChangesPaneWidth = Math.Clamp(_settings.ChangesPaneWidth, 0, 720);
        _isRepositoryPaneCollapsed = _settings.RepositoryPaneCollapsed;
        _isBranchPaneCollapsed = _settings.BranchPaneCollapsed;
        _isTerminalExpanded = _settings.TerminalExpanded;
        ApplyRepositoryPaneState();
        ApplyBranchPaneState();
        ChangesColumn.Width = new GridLength(_lastChangesPaneWidth);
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
        if (ChangesColumn.ActualWidth >= 0)
        {
            _lastChangesPaneWidth = Math.Clamp(ChangesColumn.ActualWidth, 0, 720);
        }
        _settings.WorkspacePath = Directory.Exists(WorkspacePath) ? WorkspacePath : _settings.WorkspacePath;
        _settings.Theme = _isDarkTheme ? "dark" : "light";
        _settings.BackgroundOpacity = BackgroundOpacitySlider?.Value ?? _settings.BackgroundOpacity;
        _settings.BackgroundBlur = BackgroundBlurSlider?.Value ?? _settings.BackgroundBlur;
        _settings.RepositoryPaneWidth = _lastRepositoryPaneWidth;
        _settings.BranchPaneWidth = _lastBranchPaneWidth;
        _settings.ChangesPaneWidth = _lastChangesPaneWidth;
        _settings.RepositoryPaneCollapsed = _isRepositoryPaneCollapsed;
        _settings.BranchPaneCollapsed = _isBranchPaneCollapsed;
        _settings.TerminalExpanded = _isTerminalExpanded;
        _settings.LayoutVersion = 5;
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
    /// 选择变更树中的文件后读取对应暂存区或工作区差异。
    /// </summary>
    /// <param name="sender">变更树。</param>
    /// <param name="e">选择变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void ChangeTree_SelectedItemChanged(
        object sender,
        RoutedPropertyChangedEventArgs<object> e)
    {
        _selectedChangeNode = ChangeTreeView.SelectedItem as ChangeTreeNode;
        if (_selectedChangeNode?.Change is not WorkingTreeChange change)
        {
            return;
        }
        await LoadChangeDiffAsync(change, _selectedChangeNode.Scope);
    }

    /// <summary>
    /// 读取并显示指定文件在目标 Git 区域中的差异。
    /// </summary>
    /// <param name="change">需要预览的文件变更。</param>
    /// <param name="scope">暂存区或工作区。</param>
    /// <returns>表示预览加载完成的任务。</returns>
    private async Task LoadChangeDiffAsync(WorkingTreeChange change, ChangeDiffScope scope)
    {
        var repository = SelectedRepository;
        if (repository is null)
        {
            return;
        }
        _diffSource?.Cancel();
        _diffSource?.Dispose();
        _diffSource = new CancellationTokenSource();
        var token = _diffSource.Token;
        SelectedChangePath = change.Path;
        SelectedChangeStatus = scope == ChangeDiffScope.Staged ? "已暂存" : change.StatusLabel;
        DiffText.Text = "正在读取 Diff……";
        try
        {
            var preview = await _gitService.GetDiffAsync(
                repository.Path,
                change,
                scope,
                token);
            if (token.IsCancellationRequested || SelectedRepository?.Path != repository.Path) return;
            DiffText.Text = preview;
            if (string.IsNullOrEmpty(DiffText.Text))
            {
                DiffText.Text = "该文件在当前区域没有可显示的差异。";
            }
        }
        catch (OperationCanceledException)
        {
            // 快速切换文件时忽略上一项预览的取消结果。
        }
        catch (Exception exception)
        {
            if (!token.IsCancellationRequested && SelectedRepository?.Path == repository.Path)
                DiffText.Text = $"读取 Diff 失败：{exception.Message}";
        }
    }

    /// <summary>
    /// 点击变更树复选框时暂存或取消暂存整个状态组或单个文件。
    /// </summary>
    /// <param name="sender">携带变更树节点的复选框。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void ToggleChangeStage_Click(object sender, RoutedEventArgs e)
    {
        e.Handled = true;
        if (sender is not CheckBox { CommandParameter: ChangeTreeNode node } || !node.AllowsStaging)
        {
            return;
        }
        await StageChangesAsync(EnumerateChangeFiles(node).ToArray(), node.Scope);
    }

    /// <summary>统一处理单文件、整组及右键入口，强制加入忽略项前单独确认。</summary>
    /// <param name="changes">同一分组中选中的文件。</param>
    /// <param name="scope">当前操作区域。</param>
    /// <returns>等待实际操作和状态刷新完成的任务。</returns>
    private async Task StageChangesAsync(WorkingTreeChange[] changes, ChangeDiffScope scope)
    {
        if (SelectedRepository is not { } repository || changes.Length == 0) return;
        var ignored = scope == ChangeDiffScope.Unstaged && changes.All(change => change.IsIgnored);
        if (ignored && System.Windows.MessageBox.Show(this,
                $"将强制暂存 {changes.Length} 个忽略项，目录中的文件也可能被加入提交。继续吗？",
                "确认暂存忽略项", MessageBoxButton.OKCancel, MessageBoxImage.Warning) != MessageBoxResult.OK)
        {
            return;
        }
        var action = scope == ChangeDiffScope.Staged ? "取消暂存" : "暂存";
        await RunMutationAsync(GitService.StageArguments(changes, scope, repository.HasCommits),
            $"已{action} {changes.Length} 个文件。", target: repository);
    }

    /// <summary>
    /// 递归枚举变更树节点下的全部真实文件。
    /// </summary>
    /// <param name="node">状态、目录或文件节点。</param>
    /// <returns>节点下按树顺序排列的文件变更。</returns>
    private static IEnumerable<WorkingTreeChange> EnumerateChangeFiles(ChangeTreeNode node)
    {
        if (node.Change is not null)
        {
            yield return node.Change;
        }
        foreach (var child in node.Children)
        {
            foreach (var change in EnumerateChangeFiles(child))
            {
                yield return change;
            }
        }
    }

    /// <summary>
    /// 为选中的变更文件打开与 macOS 版一致的操作菜单。
    /// </summary>
    /// <param name="sender">变更树。</param>
    /// <param name="e">右键菜单打开事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ChangeTree_ContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        e.Handled = true;
        var selectedNode = _selectedChangeNode;
        if (selectedNode?.Change is not WorkingTreeChange change)
        {
            return;
        }
        var menu = new ContextMenu { PlacementTarget = ChangeTreeView };
        menu.Items.Add(CreateMenuItem(
            selectedNode.Scope == ChangeDiffScope.Staged ? "取消暂存" : "暂存",
            async () => await ToggleSelectedChangeStageAsync()));
        menu.Items.Add(CreateMenuItem(
            "显示差异",
            async () => await LoadChangeDiffAsync(change, selectedNode.Scope)));
        menu.Items.Add(new Separator());
        menu.Items.Add(CreateMenuItem(
            change.IsUntracked || change.IsIgnored ? "永久删除…" : "回滚修改…",
            async () => await DiscardChangeAsync(change, selectedNode.Scope),
            selectedNode.Scope == ChangeDiffScope.Unstaged));
        menu.Items.Add(new Separator());
        menu.Items.Add(CreateMenuItem("复制相对路径", () => System.Windows.Clipboard.SetText(change.Path)));
        menu.Items.Add(CreateMenuItem("在资源管理器中显示", () => RevealChangeInExplorer(change)));
        menu.IsOpen = true;
    }

    /// <summary>
    /// 在资源管理器中选中当前变更文件。
    /// </summary>
    /// <param name="change">需要定位的文件变更。</param>
    /// <returns>无返回值。</returns>
    private void RevealChangeInExplorer(WorkingTreeChange change)
    {
        if (SelectedRepository is null)
        {
            return;
        }
        var fullPath = System.IO.Path.GetFullPath(System.IO.Path.Combine(SelectedRepository.Path, change.Path));
        var startInfo = new ProcessStartInfo
        {
            FileName = "explorer.exe",
            UseShellExecute = false
        };
        startInfo.ArgumentList.Add($"/select,{fullPath}");
        Process.Start(startInfo);
    }

    /// <summary>
    /// 暂存或取消暂存当前选中的单个变更。
    /// </summary>
    /// <returns>表示 Git 操作完成的任务。</returns>
    private async Task ToggleSelectedChangeStageAsync()
    {
        if (_selectedChangeNode?.Change is not WorkingTreeChange change)
        {
            return;
        }
        await StageChangesAsync([change], _selectedChangeNode.Scope);
    }

    /// <summary>
    /// 重新读取当前选择文件的差异。
    /// </summary>
    /// <param name="sender">显示差异按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void ShowSelectedDiff_Click(object sender, RoutedEventArgs e)
    {
        if (_selectedChangeNode?.Change is WorkingTreeChange change)
        {
            await LoadChangeDiffAsync(change, _selectedChangeNode.Scope);
        }
    }

    /// <summary>
    /// 确认后回滚跟踪文件，或永久删除未跟踪和忽略内容。
    /// </summary>
    /// <param name="sender">撤销修改按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void DiscardSelectedChange_Click(object sender, RoutedEventArgs e)
    {
        if (_selectedChangeNode?.Change is WorkingTreeChange change)
        {
            await DiscardChangeAsync(change, _selectedChangeNode.Scope);
        }
    }

    /// <summary>
    /// 按文件类型和所选 Git 区域执行带二次确认的撤销或清理命令。
    /// </summary>
    /// <param name="change">需要处理的文件变更。</param>
    /// <param name="scope">当前选择的差异区域。</param>
    /// <returns>表示处理完成的任务。</returns>
    private async Task DiscardChangeAsync(WorkingTreeChange change, ChangeDiffScope scope)
    {
        if (SelectedRepository is not { } repository) return;
        if (change.IsConflicted)
        {
            ShowError("无法撤销", $"{change.Path} 处于合并冲突状态，请先解决冲突或中止当前 Git 操作。");
            return;
        }
        var plan = new DiscardPlan(repository, change, scope);
        if (System.Windows.MessageBox.Show(this, plan.Confirmation(),
                plan.RemovesFile ? "删除文件" : "撤销文件修改",
                MessageBoxButton.OKCancel, MessageBoxImage.Warning) != MessageBoxResult.OK)
        {
            return;
        }
        await RunExclusiveAsync(repository, async () =>
        {
            var arguments = await _gitService.DiscardArgumentsAsync(plan);
            await ExecuteCommandAsync(repository, arguments);
        }, plan.RemovesFile ? $"已删除 {change.Path}。" : $"已撤销 {change.Path} 的修改。");
    }

    /// <summary>
    /// 将当前工作区和未跟踪文件搁置到 Git stash。
    /// </summary>
    /// <param name="sender">搁置按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void StashAllChanges_Click(object sender, RoutedEventArgs e) =>
        await RunMutationAsync(["stash", "push", "--include-untracked"], "工作区修改已搁置。", false);

    /// <summary>
    /// 打开与 macOS 版一致的变更分组和忽略文件显示选项。
    /// </summary>
    /// <param name="sender">视图选项按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ChangeViewOptions_Click(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu { PlacementTarget = sender as UIElement };
        menu.Items.Add(new MenuItem { Header = "分组依据", IsEnabled = false });
        menu.Items.Add(CreateCheckMenuItem(
            "目录",
            _settings.GroupChangesByDirectory,
            isChecked => UpdateChangeGrouping(isChecked, _settings.GroupChangesByModule)));
        menu.Items.Add(CreateCheckMenuItem(
            "模块",
            _settings.GroupChangesByModule,
            isChecked => UpdateChangeGrouping(_settings.GroupChangesByDirectory, isChecked)));
        menu.Items.Add(new Separator());
        menu.Items.Add(CreateCheckMenuItem(
            "忽略的文件",
            _settings.ShowIgnoredChanges,
            async isChecked => await UpdateIgnoredChangesAsync(isChecked)));
        menu.IsOpen = true;
    }

    /// <summary>
    /// 更新目录与模块分组方式并立即重建当前变更树。
    /// </summary>
    /// <param name="groupsByDirectory">是否按目录分组。</param>
    /// <param name="groupsByModule">是否按仓库模块分组。</param>
    /// <returns>无返回值。</returns>
    private void UpdateChangeGrouping(bool groupsByDirectory, bool groupsByModule)
    {
        _settings.GroupChangesByDirectory = groupsByDirectory;
        _settings.GroupChangesByModule = groupsByModule;
        if (SelectedRepository is not null)
        {
            BuildChangeTree(SelectedRepository.Name);
        }
        SaveUiSettings();
    }

    /// <summary>
    /// 更新忽略文件可见性并重新读取当前仓库状态。
    /// </summary>
    /// <param name="isVisible">是否显示被 Git 忽略的文件。</param>
    /// <returns>表示仓库刷新完成的任务。</returns>
    private async Task UpdateIgnoredChangesAsync(bool isVisible)
    {
        _settings.ShowIgnoredChanges = isVisible;
        SaveUiSettings();
        if (SelectedRepository is not null)
        {
            await LoadSelectedRepositoryAsync();
        }
    }

    /// <summary>
    /// 展开变更树中的全部状态、模块和目录节点。
    /// </summary>
    /// <param name="sender">全部展开按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ExpandAllChanges_Click(object sender, RoutedEventArgs e) => SetChangeTreeExpansion(ChangeTree, true);

    /// <summary>
    /// 收起变更树中的全部状态、模块和目录节点。
    /// </summary>
    /// <param name="sender">全部收起按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CollapseAllChanges_Click(object sender, RoutedEventArgs e) => SetChangeTreeExpansion(ChangeTree, false);

    /// <summary>
    /// 递归设置变更树节点的展开状态。
    /// </summary>
    /// <param name="nodes">需要更新的变更树节点。</param>
    /// <param name="isExpanded">目标展开状态。</param>
    /// <returns>无返回值。</returns>
    private static void SetChangeTreeExpansion(IEnumerable<ChangeTreeNode> nodes, bool isExpanded)
    {
        foreach (var node in nodes)
        {
            node.IsExpanded = isExpanded;
            SetChangeTreeExpansion(node.Children, isExpanded);
        }
    }

    /// <summary>
    /// 打开最近提交消息菜单，并把选择结果填入提交编辑器。
    /// </summary>
    /// <param name="sender">提交历史按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CommitHistory_Click(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu { PlacementTarget = sender as UIElement };
        foreach (var commit in Commits.Take(12))
        {
            menu.Items.Add(CreateMenuItem(commit.Subject, () => CommitMessageTextBox.Text = commit.Subject));
        }
        if (menu.Items.Count == 0)
        {
            menu.Items.Add(new MenuItem { Header = "没有可用历史", IsEnabled = false });
        }
        menu.IsOpen = true;
    }

    /// <summary>
    /// 创建提交但不自动推送。
    /// </summary>
    /// <param name="sender">提交按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Commit_Click(object sender, RoutedEventArgs e) => await CommitAsync(false);

    /// <summary>
    /// 创建提交并在成功后推送当前分支。
    /// </summary>
    /// <param name="sender">提交并推送按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void CommitAndPush_Click(object sender, RoutedEventArgs e) => await CommitAsync(true);

    /// <summary>
    /// 按修正和推送选项执行与 macOS 版一致的提交序列。
    /// </summary>
    /// <param name="pushAfter">提交成功后是否立即推送。</param>
    /// <returns>表示提交和可选推送完成的任务。</returns>
    private async Task CommitAsync(bool pushAfter)
    {
        // 1. 先固定仓库、分支、消息和推送目标。
        if (SelectedRepository is not { } repository) return;
        var message = CommitMessageTextBox.Text.Trim();
        var amend = AmendCommitCheckBox.IsChecked == true;
        if (message.Length == 0 && !amend)
        {
            ShowError("无法提交", "请输入提交信息。");
            return;
        }
        if (pushAfter && repository.IsDetached)
        {
            ShowError("无法提交并推送", "Detached HEAD 可以提交，但不能直接推送；请先创建本地分支。");
            return;
        }
        var pushArguments = pushAfter ? BuildPushArguments(repository, repository.Branch, repository.Upstream) : null;
        if (pushAfter && pushArguments is null) return;
        // 2. 修正提交只影响本地 commit，不自动强制更新远程。
        var commitArguments = new List<string> { "commit" };
        if (amend)
        {
            commitArguments.Add("--amend");
        }
        if (message.Length == 0)
        {
            commitArguments.Add("--no-edit");
        }
        else
        {
            commitArguments.AddRange(["-m", message]);
        }
        await RunExclusiveAsync(repository, async () =>
        {
            // 3. 提交前核对分支，成功后仅清理本仓库未被继续编辑的草稿。
            await _gitService.VerifyTargetAsync(repository);
            await ExecuteCommandAsync(repository, commitArguments);
            if (SelectedRepository?.Path == repository.Path && CommitMessageTextBox.Text.Trim() == message)
            {
                CommitMessageTextBox.Clear();
                AmendCommitCheckBox.IsChecked = false;
            }
            if (pushArguments is null) return;

            // 4. 即使用户切仓，也只推送原仓库本次提交。外部切换分支时终止。
            await _gitService.VerifyTargetAsync(repository, afterCommit: true);
            await ExecuteCommandAsync(repository, pushArguments);
        }, pushAfter ? "提交并推送完成。" : "提交完成。");
    }

    /// <summary>明确推送的单个源分支、远程和目标分支，禁止隐式强推。</summary>
    /// <param name="repository">分支所属的原始仓库。</param>
    /// <param name="branch">本地分支名。</param>
    /// <param name="upstream">已配置的上游跟踪引用，首次推送为空。</param>
    /// <returns>普通推送参数，目标无法确定时提示并返回空。</returns>
    private IReadOnlyList<string>? BuildPushArguments(RepositorySummary repository, string branch, string? upstream)
    {
        // 1. 当前分支使用 Git 实际解析出的推送远程，不能默认把 fork 的修改写到上游。
        var remotes = repository.RemoteNames;
        var current = branch == repository.Branch;
        var remote = current ? repository.PushRemote : null;
        remote ??= upstream is null
            ? remotes.FirstOrDefault(name => name == "origin") ?? (remotes.Count == 1 ? remotes[0] : null)
            : remotes.OrderByDescending(name => name.Length)
                .FirstOrDefault(name => upstream.StartsWith(name + "/", StringComparison.Ordinal));
        if (remote is null || !remotes.Contains(remote))
        {
            ShowError("无法推送", "不能唯一确定远程，请在终端明确指定推送目标。");
            return null;
        }
        // 2. 非当前分支按菜单选中的上游操作，首次发布使用同名分支。
        var destination = branch;
        if (upstream is not null && current)
        {
            var prefix = $"refs/remotes/{remote}/";
            if (repository.PushTrackingRef is not { } reference ||
                !reference.StartsWith(prefix, StringComparison.Ordinal) || reference.Length <= prefix.Length)
            {
                ShowError("无法推送", "Git 无法唯一确定推送分支，请在终端明确指定远程和目标分支。");
                return null;
            }
            destination = reference[prefix.Length..];
        }
        else if (upstream is not null)
        {
            destination = upstream[(remote.Length + 1)..];
        }
        // 3. 使用明确的普通 refspec，不接受默认配置中可能存在的强推或多分支规则。
        var refspec = $"refs/heads/{branch}:refs/heads/{destination}";
        return upstream is null
            ? ["push", "--set-upstream", remote, refspec]
            : ["push", remote, refspec];
    }

    /// <summary>
    /// 创建统一的原生右键菜单项。
    /// </summary>
    /// <param name="header">菜单项标题。</param>
    /// <param name="action">点击后执行的操作。</param>
    /// <param name="isEnabled">菜单项是否可用。</param>
    /// <returns>已绑定点击行为的菜单项。</returns>
    private static MenuItem CreateMenuItem(string header, Action action, bool isEnabled = true)
    {
        var item = new MenuItem { Header = header, IsEnabled = isEnabled };
        item.Click += (_, _) => action();
        return item;
    }

    /// <summary>
    /// 创建用于视图偏好的原生勾选菜单项。
    /// </summary>
    /// <param name="header">菜单项标题。</param>
    /// <param name="isChecked">当前勾选状态。</param>
    /// <param name="onChanged">用户切换后接收新状态的操作。</param>
    /// <returns>已绑定切换行为的菜单项。</returns>
    private static MenuItem CreateCheckMenuItem(string header, bool isChecked, Action<bool> onChanged)
    {
        var item = new MenuItem
        {
            Header = header,
            IsCheckable = true,
            IsChecked = isChecked
        };
        item.Click += (_, _) => onChanged(item.IsChecked);
        return item;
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
        await RunExclusiveAsync(repository, async () =>
        {
            TerminalInput.Clear();
            _isTerminalExpanded = true;
            ApplyTerminalState();
            await ExecuteCommandAsync(repository, arguments);
        }, "命令执行完成。");
    }

    /// <summary>执行单条界面写命令，始终使用确认时的仓库。</summary>
    /// <param name="arguments">不含 git 的命令参数。</param>
    /// <param name="successMessage">操作成功时的状态栏文字。</param>
    /// <param name="confirmDestructive">是否需要弹出确认对话框。</param>
    /// <param name="target">已在调用处确认的仓库，未指定时在当前入口绑定。</param>
    /// <returns>包含命令和状态刷新在内的任务。</returns>
    private async Task RunMutationAsync(
        IReadOnlyList<string> arguments,
        string successMessage,
        bool confirmDestructive = false,
        RepositorySummary? target = null)
    {
        var repository = target ?? SelectedRepository;
        if (repository is null) return;
        if (confirmDestructive && System.Windows.MessageBox.Show(
                this, $"确定执行 git {string.Join(' ', arguments)}？", "确认 Git 操作",
                MessageBoxButton.OKCancel, MessageBoxImage.Warning) != MessageBoxResult.OK)
        {
            return;
        }
        await RunExclusiveAsync(repository, async () =>
        {
            if (arguments[0] == "push") await _gitService.VerifyTargetAsync(repository);
            await ExecuteCommandAsync(repository, arguments);
        }, successMessage);
    }

    /// <summary>在原仓库执行并记录单个步骤，失败时停止后续步骤。</summary>
    /// <param name="repository">操作发起时锁定的仓库。</param>
    /// <param name="arguments">Git 命令参数。</param>
    /// <returns>命令执行任务，失败时保留原始错误。</returns>
    private async Task ExecuteCommandAsync(RepositorySummary repository, IReadOnlyList<string> arguments)
    {
        var result = await _gitService.RunAsync(repository.Path, arguments, limitOutput: true);
        AppendTerminal(result);
        if (!result.IsSuccess)
            throw new InvalidOperationException($"{result.Command} 退出码 {result.ExitCode}\n{result.CombinedOutput}");
    }

    /// <summary>在 WPF 调度线程串行接收写入。提交和推送共享一次占用，终端也走该入口。</summary>
    /// <param name="repository">此次操作始终绑定的仓库。</param>
    /// <param name="operation">一个或连续多个 Git 操作。</param>
    /// <param name="successMessage">所有步骤均成功的提示。</param>
    /// <returns>命令及回读状态完成的任务。</returns>
    private async Task RunExclusiveAsync(RepositorySummary repository, Func<Task> operation, string successMessage)
    {
        // 1. 所有调用来自 UI 线程，在第一次 await 前完成检查和占用。
        if (IsBusy || SelectedRepository?.Path != repository.Path)
        {
            ShowError("操作未执行", "正在处理其他操作或仓库已切换，请稍后重新确认。");
            return;
        }
        BeginBusy($"正在操作 {repository.Name}……");
        string? error = null;
        try
        {
            // 2. 命令失败可能已经改变索引或留下合并冲突，保留原始诊断。
            try
            {
                await operation();
            }
            catch (Exception exception)
            {
                error = exception.Message;
            }

            // 3. 无论成功、失败或超时均刷新原仓库，不能覆盖已切换的详情。
            try
            {
                if (SelectedRepository?.Path == repository.Path)
                {
                    await LoadSelectedRepositoryAsync(propagateError: true);
                }
                else
                {
                    var summary = await _gitService.GetSummaryAsync(repository.Path);
                    var existing = Repositories.FirstOrDefault(item => item.Path == repository.Path);
                    if (existing is not null && SelectedRepository?.Path != repository.Path)
                        Repositories[Repositories.IndexOf(existing)] = summary with { IsFavorite = existing.IsFavorite };
                }
            }
            catch (Exception exception)
            {
                error = $"{error}\n刷新仓库失败：{exception.Message}".Trim();
            }
        }
        finally
        {
            EndBusy();
        }
        // 4. 刷新状态不能遮住原始命令错误。
        if (error is not null)
            ShowError($"Git 操作失败 · {repository.Name}", error);
        else if (SelectedRepository?.Path == repository.Path)
            StatusMessage = successMessage;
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
        if (TerminalOutput.Text.Length > TerminalCharacterLimit)
        {
            const string marker = "… 前部输出过长，已省略 …\n";
            var text = TerminalOutput.Text;
            var offset = text.Length - TerminalCharacterLimit + marker.Length;
            if (char.IsLowSurrogate(text[offset])) offset++;
            TerminalOutput.Text = marker + text[offset..];
        }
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
        ChangeTree.Clear();
        _selectedChangeNode = null;
        AuthorDisplay = "未配置 Git 作者";
        SelectedChangePath = "Diff 预览";
        SelectedChangeStatus = string.Empty;
        CleanWorkspacePanel.Visibility = Visibility.Visible;
        ChangeTreeView.Visibility = Visibility.Collapsed;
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

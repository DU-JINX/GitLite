using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.CompilerServices;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GitLite.Windows.Models;
using GitLite.Windows.Services;

namespace GitLite.Windows;

/// <summary>
/// GitLite Windows 主窗口及其交互协调逻辑。
/// </summary>
public partial class MainWindow : Window, INotifyPropertyChanged
{
    private readonly GitService _gitService = new();
    private readonly WorkspaceService _workspaceService = new();
    private CancellationTokenSource? _scanSource;
    private CancellationTokenSource? _detailsSource;
    private CancellationTokenSource? _diffSource;
    private RepositorySummary? _selectedRepository;
    private string _workspacePath = "尚未选择工作区";
    private string _statusMessage = "就绪";
    private int _busyOperationCount;
    private bool _suppressRepositorySelection;
    private bool _isDarkTheme;
    private ICollectionView? _repositoryView;
    private ICollectionView? _branchView;
    private ICollectionView? _commitView;

    public event PropertyChangedEventHandler? PropertyChanged;

    public ObservableCollection<RepositorySummary> Repositories { get; } = [];
    public ObservableCollection<WorkingTreeChange> Changes { get; } = [];
    public ObservableCollection<BranchInfo> Branches { get; } = [];
    public ObservableCollection<CommitInfo> Commits { get; } = [];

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

    public bool HasSelectedRepository => SelectedRepository is not null;
    public bool IsBusy => _busyOperationCount > 0;

    /// <summary>
    /// 创建主窗口并将当前对象设为数据上下文。
    /// </summary>
    public MainWindow()
    {
        InitializeComponent();
        DataContext = this;
        _repositoryView = CollectionViewSource.GetDefaultView(Repositories);
        _branchView = CollectionViewSource.GetDefaultView(Branches);
        _commitView = CollectionViewSource.GetDefaultView(Commits);
        _repositoryView.Filter = FilterRepository;
        _branchView.Filter = FilterBranch;
        _commitView.Filter = FilterCommit;
    }

    /// <summary>
    /// 在自定义顶栏空白区域拖动窗口，双击时切换最大化状态。
    /// </summary>
    /// <param name="sender">接收鼠标事件的顶栏。</param>
    /// <param name="e">鼠标按键事件参数。</param>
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
    /// 最小化当前主窗口。
    /// </summary>
    /// <param name="sender">最小化按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void MinimizeWindow_Click(object sender, RoutedEventArgs e)
    {
        WindowState = WindowState.Minimized;
    }

    /// <summary>
    /// 在最大化和普通窗口状态之间切换。
    /// </summary>
    /// <param name="sender">最大化按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void MaximizeWindow_Click(object sender, RoutedEventArgs e)
    {
        ToggleMaximizedState();
    }

    /// <summary>
    /// 关闭当前主窗口。
    /// </summary>
    /// <param name="sender">关闭按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CloseWindow_Click(object sender, RoutedEventArgs e)
    {
        Close();
    }

    /// <summary>
    /// 窗口状态变化后同步最大化按钮图标和窗口外边距。
    /// </summary>
    /// <param name="sender">状态发生变化的主窗口。</param>
    /// <param name="e">状态变更事件参数。</param>
    /// <returns>无返回值。</returns>
    private void Window_StateChanged(object sender, EventArgs e)
    {
        if (MaximizeButton is null)
        {
            return;
        }
        MaximizeButton.Content = WindowState == WindowState.Maximized ? "" : "";
        MaximizeButton.ToolTip = WindowState == WindowState.Maximized ? "还原" : "最大化";
    }

    /// <summary>
    /// 根据当前窗口状态执行最大化或还原。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ToggleMaximizedState()
    {
        WindowState = WindowState == WindowState.Maximized
            ? WindowState.Normal
            : WindowState.Maximized;
    }

    /// <summary>
    /// 沿视觉树向上查找指定类型的父控件。
    /// </summary>
    /// <typeparam name="T">需要查找的父控件类型。</typeparam>
    /// <param name="source">开始查找的视觉对象。</param>
    /// <returns>找到的父控件；视觉树中不存在时返回空值。</returns>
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
    /// 切换内容区标签，供左侧工具轨和底部终端按钮共用。
    /// </summary>
    /// <param name="sender">携带目标标签索引的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void NavigateTab_Click(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button { Tag: string value } && int.TryParse(value, out var index))
        {
            MainTabs.SelectedIndex = index;
        }
    }

    /// <summary>
    /// 切换与 macOS 版共享语义色的明暗主题。
    /// </summary>
    /// <param name="sender">主题切换按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ToggleTheme_Click(object sender, RoutedEventArgs e)
    {
        _isDarkTheme = !_isDarkTheme;
        var colors = _isDarkTheme
            ? new Dictionary<string, string>
            {
                ["WindowBackgroundBrush"] = "#09101A",
                ["WindowWashBrush"] = "#C409101A",
                ["TopBarBrush"] = "#F20C111B",
                ["PanelBackgroundBrush"] = "#ED0B0F16",
                ["PanelStrongBrush"] = "#F5101722",
                ["PanelRaisedBrush"] = "#FF182130",
                ["BorderBrush"] = "#263447",
                ["DividerBrush"] = "#202B3B",
                ["TextBrush"] = "#E7EDF7",
                ["MutedTextBrush"] = "#919FAF",
                ["TertiaryTextBrush"] = "#667588",
                ["AccentBrush"] = "#599CFF",
                ["AccentSoftBrush"] = "#253F62",
                ["SelectionBrush"] = "#1E304A",
                ["HoverBrush"] = "#192536",
                ["SuccessBrush"] = "#50D997",
                ["WarningBrush"] = "#F5BA3D",
                ["DangerBrush"] = "#FF646B",
                ["TerminalBackgroundBrush"] = "#0A0F16",
                ["TerminalTextBrush"] = "#DCE6F3"
            }
            : new Dictionary<string, string>
            {
                ["WindowBackgroundBrush"] = "#EDF0F5",
                ["WindowWashBrush"] = "#B8EDF0F5",
                ["TopBarBrush"] = "#F5FFFFFF",
                ["PanelBackgroundBrush"] = "#E8FFFFFF",
                ["PanelStrongBrush"] = "#F8FFFFFF",
                ["PanelRaisedBrush"] = "#FFFFFFFF",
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
                ["DangerBrush"] = "#C9303B",
                ["TerminalBackgroundBrush"] = "#F7F9FC",
                ["TerminalTextBrush"] = "#252B36"
            };
        foreach (var (key, color) in colors)
        {
            System.Windows.Application.Current.Resources[key] = new SolidColorBrush(
                (System.Windows.Media.Color)System.Windows.Media.ColorConverter.ConvertFromString(color));
        }
        BackgroundWash.Opacity = BackgroundImage.Source is null ? 1 : (_isDarkTheme ? 0.74 : 0.66);
        StatusMessage = _isDarkTheme ? "已切换到深色主题。" : "已切换到浅色主题。";
    }

    /// <summary>
    /// 选择一张本地图片作为主窗口背景。
    /// </summary>
    /// <param name="sender">背景选择按钮。</param>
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
        try
        {
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.UriSource = new Uri(dialog.FileName, UriKind.Absolute);
            image.EndInit();
            image.Freeze();
            BackgroundImage.Source = image;
            BackgroundImage.Opacity = _isDarkTheme ? 0.32 : 0.38;
            BackgroundWash.Opacity = _isDarkTheme ? 0.74 : 0.66;
            StatusMessage = $"已使用背景图片：{Path.GetFileName(dialog.FileName)}";
        }
        catch (Exception exception)
        {
            ShowError("无法读取背景图片", exception.Message);
        }
    }

    /// <summary>
    /// 移除当前窗口背景图片并恢复纯色主题。
    /// </summary>
    /// <param name="sender">移除背景按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void ClearBackground_Click(object sender, RoutedEventArgs e)
    {
        BackgroundImage.Source = null;
        BackgroundImage.Opacity = 0;
        BackgroundWash.Opacity = 1;
        StatusMessage = "已移除背景图片。";
    }

    /// <summary>
    /// 仓库搜索文本变化后立即刷新仓库列表。
    /// </summary>
    /// <param name="sender">仓库搜索框。</param>
    /// <param name="e">文本变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void RepositoryFilterTextBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _repositoryView?.Refresh();
    }

    /// <summary>
    /// 分支搜索文本变化后立即刷新分支列表。
    /// </summary>
    /// <param name="sender">分支搜索框。</param>
    /// <param name="e">文本变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void BranchFilterTextBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _branchView?.Refresh();
    }

    /// <summary>
    /// 提交搜索文本变化后立即刷新提交列表。
    /// </summary>
    /// <param name="sender">提交搜索框。</param>
    /// <param name="e">文本变化事件参数。</param>
    /// <returns>无返回值。</returns>
    private void CommitFilterTextBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        _commitView?.Refresh();
    }

    /// <summary>
    /// 判断仓库是否匹配当前搜索关键字。
    /// </summary>
    /// <param name="item">待判断的仓库对象。</param>
    /// <returns>匹配名称、路径或分支时返回 true。</returns>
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
    /// 判断分支是否匹配当前搜索关键字。
    /// </summary>
    /// <param name="item">待判断的分支对象。</param>
    /// <returns>匹配分支名称或种类时返回 true。</returns>
    private bool FilterBranch(object item)
    {
        if (item is not BranchInfo branch)
        {
            return false;
        }
        var keyword = BranchFilterTextBox?.Text.Trim();
        return string.IsNullOrEmpty(keyword) ||
               branch.Name.Contains(keyword, StringComparison.OrdinalIgnoreCase) ||
               branch.KindLabel.Contains(keyword, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// 判断提交是否匹配当前搜索关键字。
    /// </summary>
    /// <param name="item">待判断的提交对象。</param>
    /// <returns>匹配主题、哈希或作者时返回 true。</returns>
    private bool FilterCommit(object item)
    {
        if (item is not CommitInfo commit)
        {
            return false;
        }
        var keyword = CommitFilterTextBox?.Text.Trim();
        return string.IsNullOrEmpty(keyword) ||
               commit.Subject.Contains(keyword, StringComparison.OrdinalIgnoreCase) ||
               commit.Hash.Contains(keyword, StringComparison.OrdinalIgnoreCase) ||
               commit.Author.Contains(keyword, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// 窗口首次加载时恢复最近工作区。
    /// </summary>
    /// <param name="sender">触发加载事件的窗口。</param>
    /// <param name="e">窗口加载事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Window_Loaded(object sender, RoutedEventArgs e)
    {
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
    /// 关闭窗口时取消仍在运行的读取任务。
    /// </summary>
    /// <param name="sender">触发关闭事件的窗口。</param>
    /// <param name="e">窗口关闭事件参数。</param>
    /// <returns>无返回值。</returns>
    private void Window_Closing(object? sender, CancelEventArgs e)
    {
        _scanSource?.Cancel();
        _detailsSource?.Cancel();
        _diffSource?.Cancel();
    }

    /// <summary>
    /// 显示目录选择器并扫描新工作区。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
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
        _workspaceService.SaveWorkspacePath(WorkspacePath);
        await ScanWorkspaceAsync();
    }

    /// <summary>
    /// 重新扫描当前工作区。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void ScanWorkspace_Click(object sender, RoutedEventArgs e)
    {
        await ScanWorkspaceAsync();
    }

    /// <summary>
    /// 扫描工作区并加载每个有效仓库的摘要。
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
            var repositoryPaths = await _workspaceService.FindRepositoriesAsync(WorkspacePath, token);
            var summaryTasks = repositoryPaths.Select(path => LoadSummarySafelyAsync(path, token));
            var summaries = (await Task.WhenAll(summaryTasks))
                .Where(summary => summary is not null)
                .Cast<RepositorySummary>()
                .OrderBy(summary => summary.Name, StringComparer.OrdinalIgnoreCase)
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
    /// 尝试读取仓库摘要，忽略扫描期间失效的目录。
    /// </summary>
    /// <param name="repositoryPath">候选 Git 仓库目录。</param>
    /// <param name="cancellationToken">用于中止读取的取消令牌。</param>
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
    /// 用户切换仓库时加载对应详情。
    /// </summary>
    /// <param name="sender">仓库列表控件。</param>
    /// <param name="e">列表选择变更参数。</param>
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
    /// 从 Git 刷新当前选中仓库的变更、分支和提交。
    /// </summary>
    /// <returns>表示刷新完成的任务。</returns>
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
            ReplaceCollection(Changes, details.Changes);
            ReplaceCollection(Branches, details.Branches);
            ReplaceCollection(Commits, details.Commits);
            DiffText.Text = details.Changes.Count == 0 ? "工作区干净。" : "选择一个变更以查看 Diff。";
            UpdateRepositorySummary(details.Summary);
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
    /// 在侧栏中用最新摘要替换当前仓库。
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
        RepositoryList.SelectedItem = summary;
        SelectedRepository = summary;
        _suppressRepositorySelection = false;
    }

    /// <summary>
    /// 手动刷新当前仓库。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Refresh_Click(object sender, RoutedEventArgs e)
    {
        await LoadSelectedRepositoryAsync();
    }

    /// <summary>
    /// 获取当前仓库的远程引用。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Fetch_Click(object sender, RoutedEventArgs e)
    {
        await RunMutationAsync(["fetch", "--prune"], "Fetch 完成。");
    }

    /// <summary>
    /// 拉取当前分支。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Pull_Click(object sender, RoutedEventArgs e)
    {
        await RunMutationAsync(["pull", "--ff-only"], "Pull 完成。");
    }

    /// <summary>
    /// 推送当前分支。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Push_Click(object sender, RoutedEventArgs e)
    {
        await RunMutationAsync(["push"], "Push 完成。");
    }

    /// <summary>
    /// 在 Windows 资源管理器中打开当前仓库。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private void OpenRepository_Click(object sender, RoutedEventArgs e)
    {
        if (SelectedRepository is null)
        {
            return;
        }
        var startInfo = new ProcessStartInfo
        {
            FileName = "explorer.exe",
            UseShellExecute = false
        };
        startInfo.ArgumentList.Add(SelectedRepository.Path);
        Process.Start(startInfo);
    }

    /// <summary>
    /// 显示当前选择变更的 Diff。
    /// </summary>
    /// <param name="sender">变更列表控件。</param>
    /// <param name="e">列表选择变更参数。</param>
    /// <returns>无返回值。</returns>
    private async void ChangeList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        var repository = SelectedRepository;
        var change = ChangeList.SelectedItem as WorkingTreeChange;
        if (repository is null || change is null)
        {
            return;
        }
        _diffSource?.Cancel();
        _diffSource?.Dispose();
        _diffSource = new CancellationTokenSource();
        var token = _diffSource.Token;
        DiffText.Text = "正在读取 Diff……";
        try
        {
            var diff = await _gitService.GetDiffAsync(repository.Path, change, token);
            if (SelectedRepository?.Path == repository.Path &&
                (ChangeList.SelectedItem as WorkingTreeChange)?.Path == change.Path)
            {
                DiffText.Text = diff.Length == 0 ? "该范围没有可显示的 Diff。" : diff;
                DiffText.ScrollToHome();
            }
        }
        catch (OperationCanceledException)
        {
            // 选择其他文件时取消旧 Diff，无需提示。
        }
        catch (Exception exception)
        {
            DiffText.Text = exception.Message;
        }
    }

    /// <summary>
    /// 暂存选中的文件。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Stage_Click(object sender, RoutedEventArgs e)
    {
        if (ChangeList.SelectedItem is WorkingTreeChange change)
        {
            await RunMutationAsync(["add", "--", change.Path], $"已暂存 {change.Path}。", change.Path);
        }
    }

    /// <summary>
    /// 取消暂存选中的文件。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Unstage_Click(object sender, RoutedEventArgs e)
    {
        if (ChangeList.SelectedItem is WorkingTreeChange change && change.HasStagedChanges)
        {
            await RunMutationAsync(["restore", "--staged", "--", change.Path], $"已取消暂存 {change.Path}。", change.Path);
        }
    }

    /// <summary>
    /// 暂存当前仓库全部变更。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void StageAll_Click(object sender, RoutedEventArgs e)
    {
        await RunMutationAsync(["add", "--all"], "全部变更已暂存。");
    }

    /// <summary>
    /// 使用输入的提交信息创建提交。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void Commit_Click(object sender, RoutedEventArgs e)
    {
        var message = CommitMessageTextBox.Text.Trim();
        if (message.Length == 0)
        {
            ShowError("无法提交", "请输入提交信息。");
            return;
        }
        if (!Changes.Any(change => change.HasStagedChanges))
        {
            ShowError("无法提交", "请先暂存至少一个变更。");
            return;
        }
        if (await RunMutationAsync(["commit", "-m", message], "提交成功。"))
        {
            CommitMessageTextBox.Clear();
        }
    }

    /// <summary>
    /// 双击时切换到选中的本地分支。
    /// </summary>
    /// <param name="sender">分支列表控件。</param>
    /// <param name="e">鼠标双击事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void BranchList_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (BranchList.SelectedItem is not BranchInfo branch || branch.IsRemote || branch.IsCurrent)
        {
            return;
        }
        await RunMutationAsync(["switch", branch.Name], $"已切换到 {branch.Name}。");
    }

    /// <summary>
    /// 运行终端输入框中的 Git 子命令。
    /// </summary>
    /// <param name="sender">触发操作的按钮。</param>
    /// <param name="e">按钮事件参数。</param>
    /// <returns>无返回值。</returns>
    private async void RunTerminal_Click(object sender, RoutedEventArgs e)
    {
        await RunTerminalInputAsync();
    }

    /// <summary>
    /// 在终端输入框按回车时运行命令。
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
    /// 解析、校验并执行终端中的 Git 命令。
    /// </summary>
    /// <returns>表示命令执行完成的任务。</returns>
    private async Task RunTerminalInputAsync()
    {
        var repository = SelectedRepository;
        var input = TerminalInput.Text.Trim();
        if (repository is null || input.Length == 0 || IsBusy)
        {
            return;
        }
        try
        {
            var arguments = TokenizeCommand(input).ToList();
            if (arguments.Count > 0 && arguments[0] is "git" or "git.exe")
            {
                arguments.RemoveAt(0);
            }
            ValidateTerminalArguments(arguments);
            TerminalInput.Clear();
            BeginBusy($"正在运行 git {string.Join(' ', arguments)}……");
            var result = await _gitService.RunAsync(repository.Path, arguments);
            AppendTerminal(result);
            if (!result.IsSuccess)
            {
                ShowError("Git 命令失败", result.StandardError.Trim().Length > 0
                    ? result.StandardError.Trim()
                    : $"退出码 {result.ExitCode}");
                return;
            }
            StatusMessage = $"{result.Command} 执行完成。";
            await LoadSelectedRepositoryAsync();
        }
        catch (Exception exception)
        {
            ShowError("无法运行命令", exception.Message);
        }
        finally
        {
            EndBusy();
        }
    }

    /// <summary>
    /// 执行会影响仓库状态的 Git 操作，并在完成后刷新界面。
    /// </summary>
    /// <param name="arguments">不包含 git 前缀的参数。</param>
    /// <param name="successMessage">操作成功后显示的消息。</param>
    /// <param name="reselectChangePath">刷新后需要重新选择的文件路径。</param>
    /// <returns>命令成功时返回 true，否则返回 false。</returns>
    private async Task<bool> RunMutationAsync(
        IReadOnlyList<string> arguments,
        string successMessage,
        string? reselectChangePath = null)
    {
        var repository = SelectedRepository;
        if (repository is null || IsBusy)
        {
            return false;
        }
        BeginBusy($"正在运行 git {string.Join(' ', arguments)}……");
        try
        {
            var result = await _gitService.RunAsync(repository.Path, arguments);
            AppendTerminal(result);
            if (!result.IsSuccess)
            {
                ShowError("Git 操作失败", result.StandardError.Trim().Length > 0
                    ? result.StandardError.Trim()
                    : $"退出码 {result.ExitCode}");
                return false;
            }
            StatusMessage = successMessage;
            await LoadSelectedRepositoryAsync();
            if (reselectChangePath is not null)
            {
                ChangeList.SelectedItem = Changes.FirstOrDefault(change => change.Path == reselectChangePath);
            }
            return true;
        }
        catch (Exception exception)
        {
            ShowError("Git 操作失败", exception.Message);
            return false;
        }
        finally
        {
            EndBusy();
        }
    }

    /// <summary>
    /// 按常见引号和反斜杠规则拆分命令输入，不执行 Shell 展开。
    /// </summary>
    /// <param name="input">用户输入的命令文本。</param>
    /// <returns>保留引号内空格的参数列表。</returns>
    private static IReadOnlyList<string> TokenizeCommand(string input)
    {
        var tokens = new List<string>();
        var current = new StringBuilder();
        char? quote = null;
        var escaping = false;
        var started = false;
        foreach (var character in input)
        {
            if (escaping)
            {
                current.Append(character);
                escaping = false;
                started = true;
                continue;
            }
            if (character == '\\' && quote != '\'')
            {
                escaping = true;
                started = true;
                continue;
            }
            if (quote is not null)
            {
                if (character == quote)
                {
                    quote = null;
                }
                else
                {
                    current.Append(character);
                }
                started = true;
                continue;
            }
            if (character is '\'' or '"')
            {
                quote = character;
                started = true;
            }
            else if (char.IsWhiteSpace(character))
            {
                if (started)
                {
                    tokens.Add(current.ToString());
                    current.Clear();
                    started = false;
                }
            }
            else
            {
                current.Append(character);
                started = true;
            }
        }
        if (quote is not null)
        {
            throw new InvalidOperationException("引号没有闭合。");
        }
        if (escaping)
        {
            throw new InvalidOperationException("命令末尾不能是未完成的转义字符。");
        }
        if (started)
        {
            tokens.Add(current.ToString());
        }
        return tokens;
    }

    /// <summary>
    /// 阻止终端命令绕过当前仓库边界。
    /// </summary>
    /// <param name="arguments">已拆分的 Git 参数。</param>
    /// <returns>无返回值；发现禁止参数时抛出异常。</returns>
    private static void ValidateTerminalArguments(IReadOnlyList<string> arguments)
    {
        if (arguments.Count == 0)
        {
            throw new InvalidOperationException("请输入 Git 子命令。");
        }
        var blockedPrefixes = new[] { "-C", "--git-dir", "--work-tree", "--exec-path" };
        if (arguments.Any(argument => blockedPrefixes.Any(prefix =>
                argument.Equals(prefix, StringComparison.OrdinalIgnoreCase) ||
                argument.StartsWith(prefix + "=", StringComparison.OrdinalIgnoreCase))))
        {
            throw new InvalidOperationException("命令不能改写当前仓库、工作树或 Git 可执行路径。");
        }
    }

    /// <summary>
    /// 将一次 Git 调用追加到终端面板并限制总长度。
    /// </summary>
    /// <param name="result">需要展示的 Git 调用结果。</param>
    /// <returns>无返回值。</returns>
    private void AppendTerminal(GitResult result)
    {
        const int maximumCharacters = 300_000;
        var block = $"> {result.Command}{Environment.NewLine}{result.CombinedOutput}{Environment.NewLine}" +
                    $"[退出码 {result.ExitCode}]{Environment.NewLine}{Environment.NewLine}";
        TerminalOutput.AppendText(block);
        if (TerminalOutput.Text.Length > maximumCharacters)
        {
            TerminalOutput.Text = "……较早输出已截断……" + Environment.NewLine +
                                  TerminalOutput.Text[^maximumCharacters..];
        }
        TerminalOutput.ScrollToEnd();
    }

    /// <summary>
    /// 清空与仓库相关的界面数据。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void ClearRepositoryDetails()
    {
        Changes.Clear();
        Branches.Clear();
        Commits.Clear();
        DiffText.Text = "选择一个仓库。";
    }

    /// <summary>
    /// 用新序列替换可观察集合的全部内容。
    /// </summary>
    /// <typeparam name="T">集合元素类型。</typeparam>
    /// <param name="target">需要更新的界面集合。</param>
    /// <param name="values">新的元素序列。</param>
    /// <returns>无返回值。</returns>
    private static void ReplaceCollection<T>(ObservableCollection<T> target, IEnumerable<T> values)
    {
        target.Clear();
        foreach (var value in values)
        {
            target.Add(value);
        }
    }

    /// <summary>
    /// 标记一个后台操作开始并更新状态栏。
    /// </summary>
    /// <param name="message">操作期间显示的状态消息。</param>
    /// <returns>无返回值。</returns>
    private void BeginBusy(string message)
    {
        _busyOperationCount++;
        StatusMessage = message;
        OnPropertyChanged(nameof(IsBusy));
    }

    /// <summary>
    /// 标记一个后台操作结束。
    /// </summary>
    /// <returns>无返回值。</returns>
    private void EndBusy()
    {
        _busyOperationCount = Math.Max(0, _busyOperationCount - 1);
        OnPropertyChanged(nameof(IsBusy));
    }

    /// <summary>
    /// 显示错误对话框并同步更新状态栏。
    /// </summary>
    /// <param name="title">错误对话框标题。</param>
    /// <param name="message">完整错误消息。</param>
    /// <returns>无返回值。</returns>
    private void ShowError(string title, string message)
    {
        StatusMessage = message;
        System.Windows.MessageBox.Show(this, message, title, MessageBoxButton.OK, MessageBoxImage.Error);
    }

    /// <summary>
    /// 设置字段并通知绑定层属性已变化。
    /// </summary>
    /// <typeparam name="T">字段值类型。</typeparam>
    /// <param name="field">需要更新的字段引用。</param>
    /// <param name="value">新的字段值。</param>
    /// <param name="propertyName">由编译器填充的属性名称。</param>
    /// <returns>字段发生变化时返回 true，否则返回 false。</returns>
    private bool SetField<T>(
        ref T field,
        T value,
        [CallerMemberName] string? propertyName = null)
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
    /// 向 WPF 绑定层发送属性变更通知。
    /// </summary>
    /// <param name="propertyName">发生变化的属性名称。</param>
    /// <returns>无返回值。</returns>
    private void OnPropertyChanged([CallerMemberName] string? propertyName = null)
    {
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
    }
}

using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using GitLite.Windows.Models;
using Brush = System.Windows.Media.Brush;
using Brushes = System.Windows.Media.Brushes;
using Control = System.Windows.Controls.Control;
using Pen = System.Windows.Media.Pen;
using Point = System.Windows.Point;

namespace GitLite.Windows.Controls;

/// <summary>
/// 绘制与 macOS 版相同的 IDEA 风格多轨道提交拓扑图。
/// </summary>
public sealed class CommitGraphControl : Control
{
    public static readonly DependencyProperty LayoutProperty = DependencyProperty.Register(
        nameof(Layout),
        typeof(CommitGraphLayout),
        typeof(CommitGraphControl),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));

    public CommitGraphLayout? Layout
    {
        get => (CommitGraphLayout?)GetValue(LayoutProperty);
        set => SetValue(LayoutProperty, value);
    }

    /// <summary>
    /// 绘制当前提交行的贯穿轨道、父提交曲线和节点圆环。
    /// </summary>
    /// <param name="drawingContext">WPF 提供的绘图上下文。</param>
    /// <returns>无返回值。</returns>
    protected override void OnRender(DrawingContext drawingContext)
    {
        base.OnRender(drawingContext);
        var layout = Layout;
        if (layout is null || ActualHeight <= 0)
        {
            return;
        }

        var middleY = ActualHeight / 2;
        for (var lane = 0; lane < layout.TopLanes.Count; lane++)
        {
            var color = GraphColor(layout.TopLaneColors[lane]);
            if (lane == layout.NodeLane)
            {
                drawingContext.DrawLine(CreatePen(color), new Point(LaneX(lane), 0), new Point(LaneX(lane), middleY));
                continue;
            }
            var bottomLane = IndexOf(layout.BottomLanes, layout.TopLanes[lane]);
            if (bottomLane >= 0)
            {
                DrawCurve(
                    drawingContext,
                    CreatePen(color),
                    new Point(LaneX(lane), 0),
                    new Point(LaneX(lane), ActualHeight * 0.46),
                    new Point(LaneX(bottomLane), ActualHeight * 0.54),
                    new Point(LaneX(bottomLane), ActualHeight));
            }
        }

        for (var index = 0; index < layout.ParentLanes.Count; index++)
        {
            var parentLane = layout.ParentLanes[index];
            DrawCurve(
                drawingContext,
                CreatePen(GraphColor(layout.ParentColors[index])),
                new Point(LaneX(layout.NodeLane), middleY),
                new Point(LaneX(layout.NodeLane), ActualHeight * 0.68),
                new Point(LaneX(parentLane), ActualHeight * 0.78),
                new Point(LaneX(parentLane), ActualHeight));
        }

        var background = FindBrush("WindowBackgroundBrush", Brushes.White);
        var nodeColor = GraphColor(layout.NodeColor);
        drawingContext.DrawEllipse(
            background,
            new Pen(nodeColor, 2),
            new Point(LaneX(layout.NodeLane), middleY),
            4.5,
            4.5);
    }

    /// <summary>
    /// 绘制一条平滑三次贝塞尔曲线。
    /// </summary>
    /// <param name="drawingContext">目标绘图上下文。</param>
    /// <param name="pen">曲线使用的画笔。</param>
    /// <param name="start">曲线起点。</param>
    /// <param name="control1">第一个控制点。</param>
    /// <param name="control2">第二个控制点。</param>
    /// <param name="end">曲线终点。</param>
    /// <returns>无返回值。</returns>
    private static void DrawCurve(
        DrawingContext drawingContext,
        Pen pen,
        Point start,
        Point control1,
        Point control2,
        Point end)
    {
        var geometry = new StreamGeometry();
        using (var context = geometry.Open())
        {
            context.BeginFigure(start, false, false);
            context.BezierTo(control1, control2, end, true, false);
        }
        geometry.Freeze();
        drawingContext.DrawGeometry(null, pen, geometry);
    }

    /// <summary>
    /// 创建带圆角端点的图谱线条画笔。
    /// </summary>
    /// <param name="brush">线条颜色。</param>
    /// <returns>宽度为 1.5 的冻结画笔。</returns>
    private static Pen CreatePen(Brush brush)
    {
        var pen = new Pen(brush, 1.5)
        {
            StartLineCap = PenLineCap.Round,
            EndLineCap = PenLineCap.Round,
            LineJoin = PenLineJoin.Round
        };
        pen.Freeze();
        return pen;
    }

    /// <summary>
    /// 计算从零开始的图谱轨道水平坐标。
    /// </summary>
    /// <param name="lane">轨道索引。</param>
    /// <returns>控件内的水平坐标。</returns>
    private static double LaneX(int lane) => 8 + lane * 11;

    /// <summary>
    /// 在只读哈希序列中查找指定值。
    /// </summary>
    /// <param name="values">待搜索的字符串序列。</param>
    /// <param name="target">目标字符串。</param>
    /// <returns>找到时返回索引，否则返回 -1。</returns>
    private static int IndexOf(IReadOnlyList<string> values, string target)
    {
        for (var index = 0; index < values.Count; index++)
        {
            if (values[index].Equals(target, StringComparison.Ordinal))
            {
                return index;
            }
        }
        return -1;
    }

    /// <summary>
    /// 根据稳定颜色索引返回当前主题的图谱颜色。
    /// </summary>
    /// <param name="colorIndex">图谱算法分配的颜色索引。</param>
    /// <returns>当前主题对应的线条画刷。</returns>
    private Brush GraphColor(int colorIndex)
    {
        var keys = new[]
        {
            "WarningBrush",
            "SuccessBrush",
            "AccentBrush",
            "GraphOrangeBrush",
            "RemoteBrush",
            "GraphMintBrush"
        };
        return FindBrush(keys[Math.Abs(colorIndex) % keys.Length], Brushes.DodgerBlue);
    }

    /// <summary>
    /// 从应用资源中读取画刷，并在资源缺失时使用备用颜色。
    /// </summary>
    /// <param name="key">动态资源键。</param>
    /// <param name="fallback">资源缺失时使用的画刷。</param>
    /// <returns>可用于绘制的画刷。</returns>
    private Brush FindBrush(string key, Brush fallback)
    {
        return TryFindResource(key) as Brush ?? fallback;
    }
}

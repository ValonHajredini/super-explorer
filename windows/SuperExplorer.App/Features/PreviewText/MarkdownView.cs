using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.TextPreview;

/// <summary>What the rendered Markdown holds, for the test state.</summary>
internal sealed class MarkdownCounts
{
    public int Headings, Tables, TablesCut, TablesAsText, TableRowsHidden, CodeBlocks, TasksOpen, TasksDone, Quotes, Lists, Rules, Links, InertLinks, Images, HtmlBlocks;
    public object ToState(bool renderCut) => new
    {
        headings = Headings, tables = Tables, tablesCut = TablesCut, tablesAsText = TablesAsText, tableRowsHidden = TableRowsHidden,
        codeBlocks = CodeBlocks, tasksOpen = TasksOpen, tasksDone = TasksDone, quotes = Quotes, lists = Lists, rules = Rules,
        links = Links, inertLinks = InertLinks, images = Images, htmlBlocks = HtmlBlocks, renderCut,
    };
}

/// <summary>
/// Builds the pieces of a rendered Markdown document from the block model: ordinary text elements, so the system's fonts, colours,
/// selection and screen reader come with them. Images are never loaded (their alt text is drawn), raw HTML is drawn as text, and a
/// link is a link only when <see cref="MarkdownLinks"/> offers it — and then a click only asks.
/// </summary>
internal sealed class MarkdownView(TextPalette palette, Action<Uri> askAboutLink)
{
    private static readonly FontFamily Mono = new("Cascadia Mono, Consolas");

    public MarkdownCounts Counts { get; } = new();

    /// <summary>What each top-level block draws as: a table's plan is decided once, in document order, whatever the scroll does.</summary>
    public IReadOnlyList<MarkdownTableBudget.Plan?> Plans(IReadOnlyList<MarkdownBlock> blocks)
    {
        var budget = new MarkdownTableBudget();
        var plans = new MarkdownTableBudget.Plan?[blocks.Count];
        var counted = new MarkdownCounts();
        for (var i = 0; i < blocks.Count; i++) Plan(blocks[i], budget, plans, i);
        return plans;
    }

    private static void Plan(MarkdownBlock block, MarkdownTableBudget budget, MarkdownTableBudget.Plan?[] plans, int index)
    {
        if (block is MarkdownBlock.Table table)
            plans[index] = budget.PlanFor(table.Value.ColumnCount, table.Value.Rows.Count);
    }

    public FrameworkElement Build(MarkdownBlock block, MarkdownTableBudget.Plan? plan, int level = 0)
    {
        switch (block)
        {
            case MarkdownBlock.Heading heading:
            {
                Counts.Headings++;
                var text = Text(heading.Inlines, heading.Level switch { 1 => 24, 2 => 20, 3 => 17, 4 => 15, _ => 14 });
                text.FontWeight = FontWeights.SemiBold;
                text.Margin = new Thickness(0, heading.Level <= 2 ? 14 : 10, 0, 4);
                if (heading.Level <= 2) text.Margin = new Thickness(0, 14, 0, 6);
                AutomationProperties.SetHeadingLevel(text, (Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel)Math.Clamp(heading.Level, 1, 9));
                return text;
            }
            case MarkdownBlock.Paragraph paragraph:
            {
                var text = Text(paragraph.Inlines, 13.5);
                text.Margin = new Thickness(0, 4, 0, 4);
                return text;
            }
            case MarkdownBlock.Code code:
                Counts.CodeBlocks++;
                return CodeBox(code.Text.TrimEnd('\n', '\r'), TextKinds.FromFence(code.Language ?? ""));
            case MarkdownBlock.Quote quote:
            {
                Counts.Quotes++;
                var stack = new StackPanel();
                foreach (var inner in quote.Blocks) stack.Children.Add(Build(inner, null, level + 1));
                return new Border
                {
                    BorderBrush = palette.Line, BorderThickness = new Thickness(3, 0, 0, 0), Padding = new Thickness(10, 0, 0, 0),
                    Margin = new Thickness(0, 4, 0, 4), Child = stack, Opacity = 0.85,
                };
            }
            case MarkdownBlock.List list:
                return ListOf(list, level);
            case MarkdownBlock.Table table:
                return TableOf(table.Value, plan ?? MarkdownTableBudget.Plan.Text);
            case MarkdownBlock.Rule:
                Counts.Rules++;
                return new Border { Height = 1, Background = palette.Line, Margin = new Thickness(0, 10, 0, 10) };
            case MarkdownBlock.Html html:
            {
                Counts.HtmlBlocks++;
                var text = new TextBlock
                {
                    Text = html.Text, FontFamily = Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true,
                    Foreground = palette.Quiet, Margin = new Thickness(0, 4, 0, 4),
                };
                return text;
            }
            default:
                return new TextBlock();
        }
    }

    private FrameworkElement ListOf(MarkdownBlock.List list, int level)
    {
        Counts.Lists++;
        var stack = new StackPanel { Margin = new Thickness(0, 2, 0, 2) };
        var number = list.Start;
        foreach (var item in list.Items)
        {
            var row = new Grid { Margin = new Thickness(0, 1, 0, 1) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(26) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            string marker;
            if (item.Task is { } ticked)
            {
                marker = ticked ? "☑" : "☐"; // ☑ ☐
                if (ticked) Counts.TasksDone++; else Counts.TasksOpen++;
            }
            else marker = list.Ordered ? number + "." : "•";
            number++;
            var mark = new TextBlock { Text = marker, FontSize = 13.5, Opacity = 0.75, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 4, 8, 0) };
            if (item.Task is { } state) AutomationProperties.SetName(mark, state ? "Done" : "Not done");
            row.Children.Add(mark);
            var body = new StackPanel();
            foreach (var inner in item.Blocks) body.Children.Add(Build(inner, null, level + 1));
            Grid.SetColumn(body, 1);
            row.Children.Add(body);
            stack.Children.Add(row);
        }
        return stack;
    }

    private FrameworkElement TableOf(MarkdownTable table, MarkdownTableBudget.Plan plan)
    {
        Counts.Tables++;
        var columns = table.ColumnCount;
        if (!plan.IsGrid)
        {
            Counts.TablesAsText++;
            var lines = new List<string>();
            if (table.Header.Count > 0) lines.Add(string.Join(" | ", table.Header.Select(Plain)));
            foreach (var row in table.Rows) lines.Add(string.Join(" | ", row.Select(Plain)));
            var why = columns > MarkdownTableBudget.MaxColumns
                ? "This table has too many columns to draw as a table. Source shows it as written."
                : "Too many tables to draw as tables. Source shows it as written.";
            var box = new StackPanel { Margin = new Thickness(0, 6, 0, 6) };
            box.Children.Add(CodeBox(string.Join('\n', lines), null));
            box.Children.Add(new TextBlock { Text = why, FontSize = 12, Opacity = 0.7, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 0) });
            return box;
        }

        var grid = new Grid { Margin = new Thickness(0, 6, 0, 6), BorderBrush = palette.Line, BorderThickness = new Thickness(1) };
        for (var c = 0; c < columns; c++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var shown = Math.Min(plan.Rows, table.Rows.Count);
        var hasHeader = table.Header.Count > 0;
        var all = new List<IReadOnlyList<IReadOnlyList<MarkdownInline>>>();
        if (hasHeader) all.Add(table.Header);
        all.AddRange(table.Rows.Take(shown));
        for (var r = 0; r < all.Count; r++)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            for (var c = 0; c < columns; c++)
            {
                var cell = c < all[r].Count ? all[r][c] : [];
                var text = Text(cell, 13);
                text.TextAlignment = c < table.Alignments.Count ? table.Alignments[c] switch
                {
                    MarkdownAlignment.Center => TextAlignment.Center, MarkdownAlignment.Right => TextAlignment.Right, _ => TextAlignment.Left,
                } : TextAlignment.Left;
                if (hasHeader && r == 0) text.FontWeight = FontWeights.SemiBold;
                var border = new Border
                {
                    BorderBrush = palette.Line, BorderThickness = new Thickness(0, 0, c < columns - 1 ? 1 : 0, r < all.Count - 1 ? 1 : 0),
                    Padding = new Thickness(6, 3, 6, 3), Child = text,
                };
                if (hasHeader && r == 0) border.Background = palette.CodeBackground;
                Grid.SetRow(border, r);
                Grid.SetColumn(border, c);
                grid.Children.Add(border);
            }
        }
        if (shown >= table.Rows.Count) return grid;

        Counts.TablesCut++;
        Counts.TableRowsHidden += table.Rows.Count - shown;
        var holder = new StackPanel();
        holder.Children.Add(grid);
        holder.Children.Add(new TextBlock
        {
            Text = $"Showing the first {shown:N0} of {table.Rows.Count:N0} rows. Source has them all.",
            FontSize = 12, Opacity = 0.7, TextWrapping = TextWrapping.Wrap,
        });
        return holder;
    }

    private FrameworkElement CodeBox(string code, SyntaxLanguage? language)
    {
        var text = new TextBlock { FontFamily = Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        var spans = language is { } l && l != SyntaxLanguage.Plain ? SyntaxHighlighter.Spans(code, l) : [];
        AddColoured(text.Inlines, code, spans, palette);
        return new Border
        {
            Background = palette.CodeBackground, CornerRadius = new CornerRadius(6), Padding = new Thickness(10, 8, 10, 8),
            Margin = new Thickness(0, 6, 0, 6), Child = text,
        };
    }

    /// <summary>Runs for <paramref name="text"/>, coloured by <paramref name="spans"/> (offsets in the whole text); line breaks become line breaks.</summary>
    internal static void AddColoured(InlineCollection into, string text, IReadOnlyList<HighlightSpan> spans, TextPalette palette)
    {
        var at = 0;
        void Piece(int start, int end, Brush? brush)
        {
            while (start < end)
            {
                var stop = text.IndexOf('\n', start, end - start);
                var chunk = stop < 0 ? end : stop;
                if (chunk > start)
                {
                    var run = new Run { Text = text[start..chunk] };
                    if (brush != null) run.Foreground = brush;
                    into.Add(run);
                }
                if (stop < 0) return;
                into.Add(new LineBreak());
                start = stop + 1;
            }
        }
        foreach (var span in spans)
        {
            if (span.Location > at) Piece(at, span.Location, null);
            Piece(Math.Max(span.Location, at), Math.Min(span.End, text.Length), palette.For(span.Kind));
            at = Math.Max(at, Math.Min(span.End, text.Length));
        }
        if (at < text.Length) Piece(at, text.Length, null);
    }

    // MARK: inlines

    private TextBlock Text(IReadOnlyList<MarkdownInline> inlines, double size)
    {
        var text = new TextBlock { FontSize = size, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        foreach (var inline in inlines) Add(text.Inlines, inline);
        return text;
    }

    private void Add(InlineCollection into, MarkdownInline inline)
    {
        if (inline.LineBreak) { into.Add(new LineBreak()); return; }
        if (inline.Image != null)
        {
            Counts.Images++;
            into.Add(new Run
            {
                Text = inline.Text.Length > 0 ? $"[Image: {inline.Text}]" : "[Image]", FontStyle = Windows.UI.Text.FontStyle.Italic, Foreground = palette.Quiet,
            });
            return;
        }
        var run = new Run { Text = inline.Strike ? Struck(inline.Text) : inline.Text };
        if (inline.Bold) run.FontWeight = FontWeights.SemiBold;
        if (inline.Italic) run.FontStyle = Windows.UI.Text.FontStyle.Italic;
        if (inline.Code || inline.Html)
        {
            run.FontFamily = Mono;
            run.FontSize = 12.5;
            run.Foreground = inline.Html ? palette.Quiet : palette.For(SyntaxKind.String);
        }
        if (inline.Link != null)
        {
            if (MarkdownLinks.Offered(inline.Link) is { } uri)
            {
                Counts.Links++;
                var link = new Hyperlink();
                link.Inlines.Add(run);
                link.Click += (_, _) => askAboutLink(uri);
                ToolTipService.SetToolTip(link, uri.ToString());
                into.Add(link);
            }
            else
            {
                // a relative path, file:, javascript: …: it reads as text and goes nowhere
                Counts.InertLinks++;
                into.Add(run);
            }
            return;
        }
        into.Add(run);
    }

    private static string Struck(string text) =>
        text.Length > 2_000 ? text : string.Concat(text.Select(c => char.IsWhiteSpace(c) ? c.ToString() : c + "̶"));

    private static string Plain(IReadOnlyList<MarkdownInline> inlines) => string.Concat(inlines.Select(i => i.Text));
}

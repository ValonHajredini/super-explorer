using System.Text;
using Markdig;
using Markdig.Extensions.TaskLists;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using MdTable = Markdig.Extensions.Tables.Table;
using MdTableCell = Markdig.Extensions.Tables.TableCell;
using MdTableRow = Markdig.Extensions.Tables.TableRow;

namespace SuperExplorer.Core;

// Markdown for the preview, as data. Markdig (CommonMark + pipe tables, task lists, strikethrough, bare links) reads the text; this
// turns its tree into the app's own small block model. Nothing here executes or fetches anything: raw HTML stays text, an image is
// its alt text and an address (the app never loads it), a link is a string until MarkdownLinks says it may be offered.

/// <summary>A run of text with the style it has.</summary>
public sealed record MarkdownInline(string Text)
{
    public bool Bold { get; init; }
    public bool Italic { get; init; }
    public bool Code { get; init; }
    public bool Strike { get; init; }
    /// <summary>Raw HTML as the author wrote it (shown as code, never interpreted).</summary>
    public bool Html { get; init; }
    /// <summary>A hard line break inside a paragraph (<see cref="Text"/> is "\n").</summary>
    public bool LineBreak { get; init; }
    /// <summary>The destination as written, not yet checked.</summary>
    public string? Link { get; init; }
    /// <summary>An image's source as written (<see cref="Text"/> is its alt text). Never loaded.</summary>
    public string? Image { get; init; }
    /// <summary>Only while parsing: the "[ ]" / "[x]" that opens a task item (taken out again before the document is handed on).</summary>
    internal bool? TaskMarker { get; init; }
}

/// <summary>An item of a list. <see cref="Task"/>: null = a plain item; false / true = a task item, unticked / ticked.</summary>
public sealed record MarkdownItem(bool? Task, IReadOnlyList<MarkdownBlock> Blocks);

public enum MarkdownAlignment { Left, Center, Right }

public sealed record MarkdownTable(
    IReadOnlyList<MarkdownAlignment> Alignments, IReadOnlyList<IReadOnlyList<MarkdownInline>> Header,
    IReadOnlyList<IReadOnlyList<IReadOnlyList<MarkdownInline>>> Rows)
{
    public int ColumnCount => Math.Max(Alignments.Count, Math.Max(Header.Count, Rows.Count == 0 ? 0 : Rows.Max(r => r.Count)));
}

public abstract record MarkdownBlock
{
    public sealed record Heading(int Level, IReadOnlyList<MarkdownInline> Inlines) : MarkdownBlock;
    public sealed record Paragraph(IReadOnlyList<MarkdownInline> Inlines) : MarkdownBlock;
    public sealed record Code(string? Language, string Text) : MarkdownBlock;
    public sealed record Quote(IReadOnlyList<MarkdownBlock> Blocks) : MarkdownBlock;
    public sealed record List(bool Ordered, int Start, IReadOnlyList<MarkdownItem> Items) : MarkdownBlock;
    public sealed record Table(MarkdownTable Value) : MarkdownBlock;
    public sealed record Rule : MarkdownBlock;
    /// <summary>A raw HTML block, shown as text.</summary>
    public sealed record Html(string Text) : MarkdownBlock;
}

public static class MarkdownParser
{
    /// <summary>How deep blocks and inlines may nest before the rest is flattened (a file of 5,000 `>` must not recurse 5,000 deep).</summary>
    public const int MaxDepth = 24;
    private const int MaxInlineDepth = 32;

    private static readonly MarkdownPipeline Pipeline = new MarkdownPipelineBuilder()
        .UsePipeTables()
        .UseTaskLists()
        .UseEmphasisExtras(Markdig.Extensions.EmphasisExtras.EmphasisExtraOptions.Strikethrough)
        .UseAutoLinks()
        .Build();

    public static IReadOnlyList<MarkdownBlock> Parse(string source)
    {
        if (source.Length == 0) return [];
        MarkdownDocument document;
        try { document = Markdown.Parse(source, Pipeline); }
        catch (Exception) { return [new MarkdownBlock.Paragraph([new MarkdownInline(source)])]; }
        return Blocks(document, 0);
    }

    private static List<MarkdownBlock> Blocks(ContainerBlock container, int depth)
    {
        var result = new List<MarkdownBlock>();
        foreach (var child in container)
            if (Convert(child, depth) is { } block) result.Add(block);
        return result;
    }

    /// <summary>What a container deeper than the nesting limit shows: its text, flat, as one paragraph.</summary>
    private static List<MarkdownBlock> Flattened(ContainerBlock container)
    {
        var text = new StringBuilder();
        void Collect(Block block, int depth)
        {
            if (text.Length > 20_000 || depth > 100_000) return;
            switch (block)
            {
                case LeafBlock leaf:
                    var piece = leaf.Inline != null ? PlainText(leaf.Inline) : leaf.Lines.ToString();
                    if (piece.Length > 0) { if (text.Length > 0) text.Append(' '); text.Append(piece); }
                    break;
                case ContainerBlock inner:
                    foreach (var child in inner) Collect(child, depth + 1);
                    break;
            }
        }
        // iterative over the nesting so a file of 5,000 ">" cannot overflow the stack
        var queue = new Stack<Block>();
        for (var i = container.Count - 1; i >= 0; i--) queue.Push(container[i]);
        while (queue.Count > 0 && text.Length <= 20_000)
        {
            var block = queue.Pop();
            if (block is ContainerBlock inner) { for (var i = inner.Count - 1; i >= 0; i--) queue.Push(inner[i]); }
            else Collect(block, 0);
        }
        return text.Length == 0 ? [] : [new MarkdownBlock.Paragraph([new MarkdownInline(text.ToString())])];
    }

    private static MarkdownBlock? Convert(Block block, int depth)
    {
        switch (block)
        {
            case HeadingBlock heading:
                return new MarkdownBlock.Heading(Math.Clamp(heading.Level, 1, 6), Inlines(heading.Inline));
            case ParagraphBlock paragraph:
                return new MarkdownBlock.Paragraph(Inlines(paragraph.Inline));
            case FencedCodeBlock fenced:
            {
                var text = fenced.Lines.ToString();
                var info = fenced.Info;
                return new MarkdownBlock.Code(string.IsNullOrWhiteSpace(info) ? null : info, text);
            }
            case CodeBlock code:
                return new MarkdownBlock.Code(null, code.Lines.ToString());
            case ThematicBreakBlock:
                return new MarkdownBlock.Rule();
            case QuoteBlock quote:
                return new MarkdownBlock.Quote(depth >= MaxDepth ? Flattened(quote) : Blocks(quote, depth + 1));
            case ListBlock list:
            {
                var items = new List<MarkdownItem>();
                foreach (var entry in list)
                {
                    if (entry is not ListItemBlock item) continue;
                    var body = depth >= MaxDepth ? Flattened(item) : Blocks(item, depth + 1);
                    items.Add(new MarkdownItem(TakeTaskMarker(body, out var rewritten), rewritten));
                }
                var start = int.TryParse(list.OrderedStart, out var s) ? s : 1;
                return new MarkdownBlock.List(list.IsOrdered, list.IsOrdered ? start : 1, items);
            }
            case MdTable table:
                return new MarkdownBlock.Table(TableOf(table));
            case HtmlBlock html:
            {
                var text = html.Lines.ToString().Trim('\r', '\n');
                return text.Length == 0 ? null : new MarkdownBlock.Html(text);
            }
            case LinkReferenceDefinitionGroup:
            case LinkReferenceDefinition:
                return null;
            case ContainerBlock other:
                return new MarkdownBlock.Paragraph(Flattened(other) is [MarkdownBlock.Paragraph p, ..] ? p.Inlines : []);
            case LeafBlock leaf:
                return leaf.Inline != null ? new MarkdownBlock.Paragraph(Inlines(leaf.Inline)) : null;
            default:
                return null;
        }
    }

    /// <summary>`[ ] ` / `[x] ` at the start of an item's first paragraph (Markdig's task-list inline): removes it and says which it was.</summary>
    private static bool? TakeTaskMarker(List<MarkdownBlock> blocks, out IReadOnlyList<MarkdownBlock> rewritten)
    {
        rewritten = blocks;
        if (blocks.Count == 0 || blocks[0] is not MarkdownBlock.Paragraph { Inlines: [{ } first, ..] } paragraph) return null;
        if (first.TaskMarker is not { } ticked) return null;
        var rest = paragraph.Inlines.Skip(1).ToList();
        // Markdig leaves the space after "[ ]" at the start of the text that follows
        if (rest.Count > 0 && rest[0].Text.StartsWith(' ') && !rest[0].Code) rest[0] = rest[0] with { Text = rest[0].Text.TrimStart(' ') };
        if (rest.Count > 0 && rest[0].Text.Length == 0) rest.RemoveAt(0);
        var copy = new List<MarkdownBlock>(blocks) { [0] = new MarkdownBlock.Paragraph(rest) };
        rewritten = copy;
        return ticked;
    }

    private static MarkdownTable TableOf(MdTable table)
    {
        var header = new List<IReadOnlyList<MarkdownInline>>();
        var rows = new List<IReadOnlyList<IReadOnlyList<MarkdownInline>>>();
        foreach (var row in table.OfType<MdTableRow>())
        {
            var cells = row.OfType<MdTableCell>().Select(CellInlines).ToList();
            if (row.IsHeader) header = cells; else rows.Add(cells);
        }
        var alignments = table.ColumnDefinitions.Select(c => c.Alignment switch
        {
            Markdig.Extensions.Tables.TableColumnAlign.Center => MarkdownAlignment.Center,
            Markdig.Extensions.Tables.TableColumnAlign.Right => MarkdownAlignment.Right,
            _ => MarkdownAlignment.Left,
        }).ToList();
        return new MarkdownTable(alignments, header, rows);
    }

    private static IReadOnlyList<MarkdownInline> CellInlines(MdTableCell cell)
    {
        var result = new List<MarkdownInline>();
        foreach (var block in cell)
            if (block is LeafBlock { Inline: { } inline }) result.AddRange(Inlines(inline));
        return result;
    }

    // MARK: inlines

    private static IReadOnlyList<MarkdownInline> Inlines(ContainerInline? container)
    {
        var result = new List<MarkdownInline>();
        if (container != null) Walk(container, new Style(), result, 0);
        return Merge(result);
    }

    private readonly record struct Style(bool Bold = false, bool Italic = false, bool Strike = false, string? Link = null);

    private static void Walk(ContainerInline container, Style style, List<MarkdownInline> into, int depth)
    {
        if (depth > MaxInlineDepth) { Plain(container, style, into); return; }
        for (var inline = container.FirstChild; inline != null; inline = inline.NextSibling)
        {
            switch (inline)
            {
                case TaskList task:
                    into.Add(new MarkdownInline("") { TaskMarker = task.Checked });
                    break;
                case LiteralInline literal:
                    into.Add(Styled(literal.Content.ToString(), style));
                    break;
                case CodeInline code:
                    into.Add(Styled(code.Content, style) with { Code = true });
                    break;
                case LineBreakInline lineBreak:
                    into.Add(lineBreak.IsHard ? new MarkdownInline("\n") { LineBreak = true } : Styled(" ", style));
                    break;
                case HtmlInline html:
                    into.Add(new MarkdownInline(html.Tag) { Html = true });
                    break;
                case HtmlEntityInline entity:
                    into.Add(Styled(entity.Transcoded.ToString(), style));
                    break;
                case AutolinkInline auto:
                    into.Add(Styled(auto.Url, style) with { Link = auto.Url });
                    break;
                case LinkInline { IsImage: true } image:
                    into.Add(new MarkdownInline(PlainText(image)) { Image = image.Url ?? "" });
                    break;
                case LinkInline link:
                    Walk(link, style with { Link = link.Url ?? "" }, into, depth + 1);
                    break;
                case EmphasisInline emphasis:
                {
                    var next = emphasis.DelimiterChar switch
                    {
                        '~' => style with { Strike = true },
                        _ => emphasis.DelimiterCount >= 2 ? style with { Bold = true } : style with { Italic = true },
                    };
                    Walk(emphasis, next, into, depth + 1);
                    break;
                }
                case ContainerInline other:
                    Walk(other, style, into, depth + 1);
                    break;
                default:
                    break;
            }
        }
    }

    private static MarkdownInline Styled(string text, Style style) =>
        new(text) { Bold = style.Bold, Italic = style.Italic, Strike = style.Strike, Link = style.Link };

    private static void Plain(ContainerInline container, Style style, List<MarkdownInline> into)
    {
        var text = PlainText(container);
        if (text.Length > 0) into.Add(Styled(text, style));
    }

    /// <summary>The text of an inline tree with no styling (an image's alt text, a heading's plain words).</summary>
    internal static string PlainText(Inline? inline)
    {
        var text = new StringBuilder();
        var stack = new Stack<Inline>();
        if (inline != null) stack.Push(inline);
        while (stack.Count > 0 && text.Length < 20_000)
        {
            var current = stack.Pop();
            switch (current)
            {
                case LiteralInline literal: text.Append(literal.Content.ToString()); break;
                case CodeInline code: text.Append(code.Content); break;
                case LineBreakInline: text.Append(' '); break;
                case HtmlEntityInline entity: text.Append(entity.Transcoded.ToString()); break;
                case ContainerInline container:
                {
                    var children = new List<Inline>();
                    for (var child = container.FirstChild; child != null; child = child.NextSibling) children.Add(child);
                    for (var i = children.Count - 1; i >= 0; i--) stack.Push(children[i]);
                    break;
                }
            }
        }
        return text.ToString();
    }

    /// <summary>Neighbouring runs with the same style become one (fewer elements for the view).</summary>
    private static IReadOnlyList<MarkdownInline> Merge(List<MarkdownInline> runs)
    {
        var merged = new List<MarkdownInline>(runs.Count);
        foreach (var run in runs)
        {
            if (run.Text.Length == 0 && !run.LineBreak && run.Image == null && run.TaskMarker == null) continue;
            if (merged.Count > 0 && merged[^1] is { } last && !last.LineBreak && !run.LineBreak && last.Image == null && run.Image == null
                && last.Bold == run.Bold && last.Italic == run.Italic && last.Code == run.Code && last.Strike == run.Strike
                && last.Html == run.Html && last.Link == run.Link && last.TaskMarker == null && run.TaskMarker == null)
                merged[^1] = last with { Text = last.Text + run.Text };
            else merged.Add(run);
        }
        return merged;
    }
}

// MARK: - how much of a table is drawn as a table

/// <summary>
/// A table is laid out whole by the view, on the UI thread. So a rendered document draws a bounded number of cells as real tables: a
/// long table shows its first rows and says how many there are, a table too wide for any pane (or one that comes after the document's
/// budget is spent) is shown as its rows of text. Source always shows all of it.
/// </summary>
public sealed class MarkdownTableBudget(int cells = MarkdownTableBudget.MaxCellsPerDocument)
{
    /// <summary>More columns than this cannot be read in a pane of 240 to 640 pixels.</summary>
    public const int MaxColumns = 24;
    /// <summary>Cells of one table that are drawn (its header row included).</summary>
    public const int MaxCellsPerTable = 2_000;
    /// <summary>Cells of all the tables of one document.</summary>
    public const int MaxCellsPerDocument = 10_000;

    /// <summary>A real table with its header and the first <paramref name="Rows"/> body rows, or (Rows = null) the rows as lines of text.</summary>
    public readonly record struct Plan(bool IsGrid, int Rows)
    {
        public static Plan Text => new(false, 0);
        public static Plan Grid(int rows) => new(true, rows);
    }

    public int CellsLeft { get; private set; } = cells;

    /// <summary>What to draw of a table of <paramref name="columns"/> columns and <paramref name="rows"/> body rows; takes what it grants out of the document's budget.</summary>
    public Plan PlanFor(int columns, int rows)
    {
        if (columns <= 0 || columns > MaxColumns) return Plan.Text;
        var granted = Math.Min(MaxCellsPerTable, CellsLeft);
        var fits = granted / columns - 1; // body rows beside the header
        if (fits < Math.Min(Math.Max(rows, 0), 1)) return Plan.Text;
        var shown = Math.Min(Math.Max(rows, 0), fits);
        CellsLeft -= (shown + 1) * columns;
        return Plan.Grid(shown);
    }
}

// MARK: - links

/// <summary>
/// What a click on a link in a rendered document may do. The preview is a picture of the file, not a browser: a link is never followed
/// on its own. A web or mail address is offered (open in the default browser after the user confirms, or copy it); every other
/// destination — a relative path, a <c>file:</c> URL, <c>javascript:</c>, <c>data:</c>, an app's own scheme — is not a link at all.
/// </summary>
public static class MarkdownLinks
{
    public static readonly IReadOnlySet<string> AllowedSchemes = new HashSet<string> { "http", "https", "mailto" };

    /// <summary>The address to offer, or null when the destination must stay inert.</summary>
    public static Uri? Offered(string? destination)
    {
        var trimmed = destination?.Trim() ?? "";
        if (trimmed.Length == 0 || trimmed.Length > 2_000) return null;
        foreach (var c in trimmed) if (c is '\n' or '\r' or '\0' or '\u0085' or '\u2028' or '\u2029') return null;
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)) return null;
        var scheme = uri.Scheme.ToLowerInvariant();
        if (!AllowedSchemes.Contains(scheme)) return null;
        if (scheme != "mailto" && string.IsNullOrEmpty(uri.Host)) return null;
        return uri;
    }
}

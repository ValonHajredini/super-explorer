namespace SuperExplorer.Core.Tests;

/// <summary>w_04 · Enter goes exactly where you typed, never to a late suggestion.</summary>
public class PathEntryModelTests
{
    private sealed class Field
    {
        public string Text = "";
        public readonly List<(string Text, TaskCompletionSource<IReadOnlyList<string>> Answer)> Asked = [];
        public readonly List<(string Text, TaskCompletionSource<PathInput.Resolution> Answer)> Resolving = [];
        public readonly List<string> Went = [];
        public string? Error;
        public readonly PathEntryModel Model;

        public Field()
        {
            Model = new PathEntryModel(
                text => { var answer = new TaskCompletionSource<PathInput.Resolution>(); Resolving.Add((text, answer)); return answer.Task; },
                text => { var answer = new TaskCompletionSource<IReadOnlyList<string>>(); Asked.Add((text, answer)); return answer.Task; })
            {
                LiveText = () => Text,
                SetText = text => Text = text,
                Error = message => Error = message,
                Resolved = result => Went.Add(((PathInput.FolderTarget)result).Path),
            };
        }

        public void Type(string text) { Text = text; Model.TextChanged(); }
        public void Answer(int ask, params string[] items) => Asked[ask].Answer.SetResult(items);
        /// <summary>Every path that is being resolved exists.</summary>
        public void Exists()
        {
            foreach (var (text, answer) in Resolving.ToList()) answer.TrySetResult(new PathInput.FolderTarget(text));
        }
    }

    [Fact]
    public void EnterTakesTheTypedTextEvenWithAListUp()
    {
        var field = new Field();
        field.Type(@"C:\r");
        field.Answer(0, @"C:\resumes");
        field.Model.Enter();
        field.Exists();
        Assert.Equal([@"C:\r"], field.Went);
    }

    [Fact]
    public void ALateListForOlderTextIsDropped()
    {
        var field = new Field();
        field.Type(@"C:\r");
        field.Type(@"C:\res");
        field.Answer(1, @"C:\resumes");
        field.Answer(0, @"C:\reports"); // the older question answers last
        Assert.Equal(@"C:\res", field.Model.List!.Text);
        field.Model.Arrow(1);
        field.Model.Enter();
        field.Exists();
        Assert.Equal([@"C:\resumes"], field.Went);
    }

    [Fact]
    public void AnArrowOntoAComingListMakesEnterWaitForIt()
    {
        var field = new Field();
        field.Type(@"C:\r");
        Assert.True(field.Model.Arrow(1));
        field.Model.Enter();
        Assert.Empty(field.Resolving);
        field.Answer(1, @"C:\resumes");
        field.Exists();
        Assert.Equal([@"C:\resumes"], field.Went);
    }

    [Fact]
    public void TypingOnAfterEnterVoidsItAndAHighlightGoesWithItsText()
    {
        var field = new Field();
        field.Type(@"C:\a");
        field.Model.Enter();
        field.Type(@"C:\ab");
        field.Exists();
        Assert.Empty(field.Went);
        field.Answer(1, @"C:\abc");
        field.Model.Arrow(1);
        Assert.Equal(0, field.Model.Highlight);
        field.Type(@"C:\abx");
        Assert.Equal(-1, field.Model.Highlight);
        field.Model.Enter();
        field.Exists();
        Assert.Equal([@"C:\abx"], field.Went);
    }

    [Fact]
    public void TabCompletesAndAsksInsideAndItsOwnEchoChangesNothing()
    {
        var field = new Field();
        field.Type(@"C:\Al");
        Assert.True(field.Model.Complete()); // before the list arrived
        field.Answer(1, @"C:\Alpha");
        Assert.Equal(@"C:\Alpha\", field.Text);
        field.Model.TextChanged(); // the text box reports the completion
        Assert.Equal(3, field.Asked.Count);
        field.Answer(2, @"C:\Alpha\Inner");
        Assert.True(field.Model.Complete());
        Assert.Equal(@"C:\Alpha\Inner\", field.Text);
    }

    [Fact]
    public void AFailureIsShownAndNothingMoves()
    {
        var field = new Field();
        field.Type("nope");
        field.Model.Enter();
        field.Resolving[0].Answer.SetResult(new PathInput.Failure("“nope” doesn’t exist."));
        Assert.Equal("“nope” doesn’t exist.", field.Error);
        Assert.Empty(field.Went);
    }

    [Fact]
    public void ClosingTheFieldVoidsAnAnswer()
    {
        var field = new Field();
        field.Type(@"C:\a");
        field.Model.Enter();
        field.Model.Cancel();
        field.Exists();
        Assert.Empty(field.Went);
    }

    [Fact]
    public void ArrowsWrapAndQueueNoMoreThanTheBound()
    {
        Assert.Equal(2, PathFieldRules.ReplayMoves(3, [-1]));
        Assert.Equal(0, PathFieldRules.ReplayMoves(3, [1, 1, 1, 1]));
        var moves = new List<int>();
        for (var i = 0; i < 200; i++) PathFieldRules.QueueMove(moves, 1);
        Assert.Equal(PathFieldRules.MaxQueuedMoves, moves.Count);
    }
}

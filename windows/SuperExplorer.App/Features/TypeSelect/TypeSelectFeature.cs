using SuperExplorer.App.Extensibility;

namespace SuperExplorer.App.Features.TypeSelect;

/// <summary>Type to select in every view (w_29): the engine is <see cref="TypeSelector"/>, each view attaches it; this is the test state.</summary>
public sealed class TypeSelectFeature : Feature
{
    public override void Register(AppRegistry app) =>
        app.TestStates.Add(new TestStateContribution("type-select", 10, window => new
        {
            word = TypeSelector.LastWord,
            inProgress = TypeSelector.TypeSelectInProgress(window),
            selections = TypeSelector.Selections,
            ignored = TypeSelector.Ignored,
            lastIndex = TypeSelector.LastIndex,
            lastName = TypeSelector.LastName,
        }));
}

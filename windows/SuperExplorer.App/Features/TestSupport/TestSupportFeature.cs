using SuperExplorer.App.Extensibility;

namespace SuperExplorer.App.Features.TestSupport;

/// <summary>The smallest example of test state (<c>features.status-bar</c>): what the other features do with their own.</summary>
public sealed class TestSupportFeature : Feature
{
    public override void Register(AppRegistry app) =>
        app.TestStates.Add(new TestStateContribution("status-bar", 10, window => new
        {
            items = window.Model.Entries(window.Model.ActivePane.Id).Entries.Count,
        }));
}

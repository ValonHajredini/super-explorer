using SuperExplorer.App.Extensibility;

namespace SuperExplorer.App.Features.DetailsList;

public sealed class DetailsListFeature : Feature
{
    public override void Register(AppRegistry app) =>
        app.Views.Add(new ViewContribution("list", 10, "Details", context => new DetailsListView(context)));
}

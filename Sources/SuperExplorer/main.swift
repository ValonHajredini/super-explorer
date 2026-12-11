import AppKit

// On this macOS an app keeps its windows across a quit only if it says so (the default is "Close windows when quitting an
// application"). A registered default has the lowest precedence, so the user's own choice in System Settings ▸ Desktop & Dock wins.
UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": true])

// Entry point. `SuperExplorerApplication` is the principal class (also named in Info.plist).
let application = SuperExplorerApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// an e2e app is never a foreground app: no Dock icon, no focus theft. (Except one that tests window restoration: AppKit saves
// and restores the windows of regular apps only; it is still never activated, so it takes no focus.)
let environment = AppServices.shared.environment
application.setActivationPolicy(environment.isE2E && !environment.restoresWindows ? .accessory : .regular)
application.run()

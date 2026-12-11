import AppKit

// Entry point. `SuperExplorerApplication` is the principal class (also named in Info.plist).
let application = SuperExplorerApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// an e2e app is never a foreground app: no Dock icon, no focus theft
application.setActivationPolicy(AppServices.shared.environment.isE2E ? .accessory : .regular)
application.run()

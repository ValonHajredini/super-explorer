import AppKit
import SuperExplorerCore

// FIRST of all, before anything reads the environment: an installed app (`make release` / `make dmg`, stamped
// `SEDistributionBuild`) drops every SE_* variable, so no test seam can switch on in it (CLAUDE.md "Release builds").
// A plain build — debug, or `CONFIG=release make app` for the e2e suite — keeps them.
DistributionBuild.scrubEnvironment(info: Bundle.main.infoDictionary)

// Entry point. `SuperExplorerApplication` is the principal class (also named in Info.plist).
let application = SuperExplorerApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// an e2e app is never a foreground app: no Dock icon, no focus theft
application.setActivationPolicy(AppServices.shared.environment.isE2E ? .accessory : .regular)
application.run()

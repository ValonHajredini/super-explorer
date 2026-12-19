import AppKit
import SuperExplorerCore

// The first statement, as in the app's main.swift: an installed build (or one signed by a developer) ignores every SE_* variable, so a
// stray SE_E2E=1 can not start a test seam in a helper that runs for real.
DistributionBuild.scrubEnvironment(info: Bundle.main.infoDictionary)

let application = NSApplication.shared
let delegate = HelperDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()

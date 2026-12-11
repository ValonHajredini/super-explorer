import Foundation
import SuperExplorerCore

extension AtHomeEnvironment {
    /// R1's test seams as this process's environment says (empty unless `SE_E2E=1`).
    static let current = AtHomeEnvironment(env: ProcessInfo.processInfo.environment)
}

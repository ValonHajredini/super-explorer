import AppKit
import ObjectiveC

/// A feature is `final class XFeature: Feature` in `Sources/SuperExplorer/Features/<Name>/`, overriding `register(in:)`.
/// `FeatureLoader` finds every subclass at launch (the native version of Hap's glob) — there is no list to edit.
class Feature: NSObject {
    /// Add this feature's contributions to the registry. Runs once at launch, before the first window opens.
    class func register(in app: AppRegistry) {}
}

enum FeatureLoader {
    /// Every `Feature` subclass in the app's own executable, sorted by class name so registration order is deterministic.
    ///
    /// Uses `objc_copyClassNamesForImage` (names of the classes in ONE image) rather than `objc_copyClassList`: the full
    /// list contains system root classes (`JSExport`…) that crash when merely retained, and walking thousands of AppKit /
    /// WebKit classes is wasted work for features that all live in this executable.
    ///
    /// The image is asked for by the name the RUNTIME knows it under (`class_getImageName` of a class that lives in it), not
    /// by `Bundle.main.executablePath`: the two differ as soon as the app is started through a symlink (`swift run`,
    /// `.build/debug/…`, a linked `.app`), and then the lookup found no class at all — an app with no features.
    static func discover() -> [Feature.Type] {
        guard let image = class_getImageName(Feature.self) else { return [] }
        var count: UInt32 = 0
        guard let names = objc_copyClassNamesForImage(image, &count) else { return [] }
        defer { free(UnsafeMutableRawPointer(mutating: names)) }
        var found: [Feature.Type] = []
        for i in 0..<Int(count) {
            guard let cls = NSClassFromString(String(cString: names[i])) else { continue }
            var parent: AnyClass? = class_getSuperclass(cls)
            while let p = parent {
                if p == Feature.self {
                    if let type = cls as? Feature.Type { found.append(type) }
                    break
                }
                parent = class_getSuperclass(p)
            }
        }
        return found.sorted { NSStringFromClass($0) < NSStringFromClass($1) }
    }

    /// The class names of the features `loadAll` registered, in registration order (the test driver reports them).
    private(set) static var loadedFeatureNames: [String] = []

    /// Register every feature. Returns the class names, in order.
    @discardableResult
    static func loadAll(into registry: AppRegistry) -> [String] {
        let features = discover()
        for feature in features { feature.register(in: registry) }
        loadedFeatureNames = features.map { NSStringFromClass($0) }
        return loadedFeatureNames
    }
}

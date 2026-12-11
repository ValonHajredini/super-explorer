import AppKit

/// The legacy `NSObject` accessibility API (`accessibilityAttributeValue:` …), deprecated since macOS 10.10 but still the only
/// way to read what AppKit's table-row / outline-row proxies and SwiftUI's wrapper nodes answer. Called through the
/// Objective-C runtime so the deprecation does not warn on every use; behaviour is identical.
enum LegacyAX {
    static func attributeNames(of object: NSObject) -> [NSAccessibility.Attribute] {
        let selector = NSSelectorFromString("accessibilityAttributeNames")
        guard object.responds(to: selector), let result = object.perform(selector)?.takeUnretainedValue() as? [String] else { return [] }
        return result.map { NSAccessibility.Attribute(rawValue: $0) }
    }

    static func value(of object: NSObject, _ attribute: NSAccessibility.Attribute) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector, with: attribute.rawValue)?.takeUnretainedValue()
    }

    static func value(of object: NSObject, named name: String) -> Any? {
        value(of: object, NSAccessibility.Attribute(rawValue: name))
    }

    static func setValue(_ value: Any?, forAttribute name: String, on object: NSObject) {
        let selector = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        guard object.responds(to: selector) else { return }
        _ = object.perform(selector, with: value, with: name)
    }
}

import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("JSON that never raises")
struct FiniteJSONTests {
    private func decoded(_ object: Any) throws -> NSDictionary {
        let data = try #require(FiniteJSON.data(object))
        return try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    @Test("the infinite origin of CGRect.null and NaN are written as 0, at any depth")
    func nonFiniteNumbers() throws {
        let null = CGRect.null
        let reply: [String: Any] = [
            "ok": true,
            "result": [["frame": ["x": null.minX, "y": -null.minY, "width": null.width]], ["frame": ["x": Double.nan, "y": Float.infinity]]],
        ]
        let expected: NSDictionary = ["ok": true, "result": [["frame": ["x": 0, "y": 0, "width": 0]], ["frame": ["x": 0, "y": 0]]]]
        #expect(try decoded(reply) == expected)
    }

    @Test("finite values pass through unchanged")
    func finiteValues() throws {
        let reply: [String: Any] = ["b": true, "i": 7, "d": CGFloat(1.5), "s": "inf", "n": NSNull(), "a": [1, 2]]
        #expect(try decoded(reply) == reply as NSDictionary)
    }

    @Test("what JSON cannot hold at all is nil, not an exception")
    func unwritable() {
        #expect(FiniteJSON.data(["date": Date()]) == nil)
    }
}

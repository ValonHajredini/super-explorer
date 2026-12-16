import Foundation
import Testing

@testable import SuperExplorerCore

/// X19 · Updates: how version numbers are read and compared.
@Suite("Updates · versions")
struct UpdatesVersionTests {
    private func v(_ text: String) -> AppVersion { AppVersion(text)! }

    @Test func aTagAndAPlainNumberAreTheSameVersion() {
        #expect(v("v0.9.3") == v("0.9.3"))
        #expect(v("V1.0") == v("1.0.0"))
        #expect(v(" 0.9.3\n") == v("0.9.3"))
        #expect(v("v0.9.3").description == "0.9.3")
    }

    @Test func partsCompareAsNumbersNotAsText() {
        #expect(v("0.9.10") > v("0.9.9"))
        #expect(v("0.10.0") > v("0.9.99"))
        #expect(v("1.0.0") > v("0.99.99"))
        #expect(v("10.0") > v("9.9.9"))
    }

    @Test func aMissingPartIsZero() {
        #expect(v("1.2") == v("1.2.0"))
        #expect(v("1.2") == v("1.2.0.0"))
        #expect(v("1.2.1") > v("1.2"))
        #expect(v("1") < v("1.0.1"))
        #expect(v("1.2").hashValue == v("1.2.0").hashValue)
    }

    @Test func aPreReleaseIsLowerThanThePlainVersion() {
        #expect(v("1.0.0-beta.1") < v("1.0.0"))
        #expect(v("1.0.0-rc.1") > v("1.0.0-beta.2"))
        #expect(v("1.0.0-beta.2") > v("1.0.0-beta.1"))
        #expect(v("1.0.0-beta.10") > v("1.0.0-beta.9"))
        #expect(v("1.0.0-beta") < v("1.0.0-beta.1"))
        #expect(v("1.0.0-1") < v("1.0.0-beta"))
        #expect(v("0.9.4-beta") > v("0.9.3"))
        #expect(v("1.0.0-beta.1").preRelease == "beta.1")
    }

    @Test func buildMetadataNeverCounts() {
        #expect(v("1.0.0+369") == v("1.0.0"))
        #expect(v("1.0.0-beta+7") == v("1.0.0-beta"))
    }

    @Test func whatIsNotAVersionIsNotOne() {
        for text in ["", "dev", "v", "1.x", "1..2", "-1.0", "1.-2", "1.2.3.4.5.6.7", "9999999999.0", "latest", "１.２"] {
            #expect(AppVersion(text) == nil, "\(text)")
        }
    }
}

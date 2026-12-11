import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Volumes (Locations and the disk card)")
struct VolumesTests {
    private func vol(_ name: String, _ path: String, _ kind: VolumeInfo.Kind, alias: [String] = [], total: Int64? = nil, available: Int64? = nil) -> VolumeInfo {
        VolumeInfo(name: name, path: path, aliasPaths: alias, kind: kind, total: total, available: available)
    }

    @Test func orderIsBootThenInternalExternalNetworkEachByName() {
        let list = VolumeList.sorted([
            vol("Server", "/Volumes/Server", .network), vol("T7", "/Volumes/T7", .external), vol("Backup 10", "/Volumes/Backup 10", .external),
            vol("Macintosh HD", "/", .boot), vol("Backup 2", "/Volumes/Backup 2", .external), vol("Data", "/Volumes/Data", .internalDisk),
        ])
        #expect(list.map(\.name) == ["Macintosh HD", "Data", "Backup 2", "Backup 10", "T7", "Server"])  // "Backup 2" < "Backup 10"
    }

    @Test func onlyDrivesYouCanUnplugGetAnEjectButton() {
        #expect(!vol("HD", "/", .boot).canEject)
        #expect(!vol("Data", "/Volumes/Data", .internalDisk).canEject)
        #expect(vol("T7", "/Volumes/T7", .external).canEject)
        #expect(vol("Server", "/Volumes/Server", .network).canEject)
        #expect(VolumeInfo(name: "x", path: "/x", kind: .internalDisk, canEject: true).canEject)
    }

    @Test func aPathLivesOnTheVolumeWithTheLongestMatchingMountPath() {
        let hd = vol("Macintosh HD", "/", .boot, alias: ["/Volumes/Macintosh HD"])
        let t7 = vol("T7", "/Volumes/T7", .external)
        let t7b = vol("T7 backup", "/Volumes/T7 backup", .external)
        let all = [hd, t7, t7b]
        #expect(VolumeList.volume(for: "/Users/me/Documents", in: all)?.name == "Macintosh HD")
        #expect(VolumeList.volume(for: "/Volumes/T7", in: all)?.name == "T7")
        #expect(VolumeList.volume(for: "/Volumes/T7/Photos/2026", in: all)?.name == "T7")
        #expect(VolumeList.volume(for: "/Volumes/T7 backup/x", in: all)?.name == "T7 backup")  // not "T7" by prefix of a name
        #expect(VolumeList.volume(for: "/Volumes/Macintosh HD/Users", in: all)?.name == "Macintosh HD")  // the link macOS keeps
        #expect(VolumeList.volume(for: "/anything", in: []) == nil)
    }

    @Test func aVolumeThatWentAwayIsReported() {
        let hd = vol("HD", "/", .boot), t7 = vol("T7", "/Volumes/T7", .external), nas = vol("NAS", "/Volumes/NAS", .network)
        #expect(VolumeList.removed(from: [hd, t7, nas], to: [hd, nas]).map(\.name) == ["T7"])
        #expect(VolumeList.removed(from: [hd], to: [hd, t7]).isEmpty)
        #expect(t7.contains("/Volumes/T7/Photos") && !t7.contains("/Volumes/T7x"))
    }

    @Test func theUsageBar() {
        #expect(vol("HD", "/", .boot, total: 494_000_000_000, available: 120_000_000_000).usedFraction! == (374.0 / 494.0))
        #expect(vol("HD", "/", .boot).usedFraction == nil)
        #expect(vol("HD", "/", .boot, total: 0, available: 0).usedFraction == nil)
        #expect(vol("HD", "/", .boot, total: 100, available: 200).usedFraction == 0)  // never below / above the bar
    }

    @Test func theDiskCardLine() {
        #expect(DiskUsage.caption(available: 120_000_000_000, total: 494_000_000_000) == "120 GB available of 494 GB")
        #expect(DiskUsage.caption(available: 8_010_891_264, total: 994_610_155_520) == "8 GB available of 995 GB")
        #expect(DiskUsage.caption(available: nil, total: 5) == nil)
        #expect(DiskUsage.caption(available: 5, total: 0) == nil)
    }

    @Test func ejectErrorsSpeakPlainly() {
        let none = EjectFailure.message(volumeName: "T7", systemDescription: nil)
        #expect(none.title == "“T7” couldn’t be ejected.")
        #expect(none.detail.contains("programs may be using it"))
        let technical = EjectFailure.message(volumeName: "T7", systemDescription: "The operation couldn’t be completed. (NSCocoaErrorDomain error 5.)")
        #expect(technical.detail == none.detail)
        let readable = EjectFailure.message(volumeName: "T7", systemDescription: "The volume is read-only.")
        #expect(readable.detail == "The volume is read-only.")
    }

    @Test func theVolumesFolderSeamIsHonouredOnlyUnderE2E() {
        let real = URL(fileURLWithPath: "/Users/real", isDirectory: true)
        #expect(AppEnvironment(env: ["SE_VOLUMES_DIR": "/private/tmp/vols"], realHome: real).volumesDir == nil)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_VOLUMES_DIR": "/private/tmp/vols/"], realHome: real).volumesDir == PathUtil.url("/private/tmp/vols"))
        #expect(AppEnvironment(env: ["SE_E2E": "1"], realHome: real).volumesDir == nil)
    }
}

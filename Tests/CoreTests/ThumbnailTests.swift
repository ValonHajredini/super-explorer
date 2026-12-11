import CoreGraphics
import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Thumbnail sizing, policy and keys")
struct ThumbnailTests {
    @Test func aRequestRoundsUpToABucket() {
        #expect(ThumbnailSizing.bucket(forPoints: 20) == 32)
        #expect(ThumbnailSizing.bucket(forPoints: 64) == 64)
        #expect(ThumbnailSizing.bucket(forPoints: 65) == 96)
        #expect(ThumbnailSizing.bucket(forPoints: 256) == 256)
        #expect(ThumbnailSizing.bucket(forPoints: 900) == 256, "the largest bucket is the ceiling")
    }

    @Test func aMissingBucketFallsBackToLargerOnesFirst() {
        let order = ThumbnailSizing.fallbackBuckets(for: 96)
        #expect(order == [128, 160, 192, 256, 64, 48, 32])
        #expect(!order.contains(96))
        #expect(ThumbnailSizing.fallbackBuckets(for: 256) == [192, 160, 128, 96, 64, 48, 32])
    }

    @Test func aThumbnailKeepsItsOwnProportions() {
        // Q2.3: the proportions come from the pixels, not from the square that was asked for
        let wide = ThumbnailSizing.fitted(pixels: CGSize(width: 128, height: 80), scale: 2, into: 64)
        #expect(wide == CGSize(width: 64, height: 40))
        let tall = ThumbnailSizing.fitted(pixels: CGSize(width: 90, height: 128), scale: 2, into: 64)
        #expect(tall == CGSize(width: 45, height: 64))
        let square = ThumbnailSizing.fitted(pixels: CGSize(width: 128, height: 128), scale: 2, into: 64)
        #expect(square == CGSize(width: 64, height: 64))
        // a request for 96 pt drawn into a 80 pt tile is scaled down, proportions intact
        let down = ThumbnailSizing.fitted(pixels: CGSize(width: 192, height: 120), scale: 2, into: 80)
        #expect(down == CGSize(width: 80, height: 50))
    }

    @Test func aSmallPictureIsNotBlownUpButAnAlmostFullOneFillsTheBox() {
        #expect(ThumbnailSizing.fitted(pixels: CGSize(width: 48, height: 32), scale: 2, into: 64) == CGSize(width: 24, height: 16))
        #expect(ThumbnailSizing.fitted(pixels: CGSize(width: 127, height: 80), scale: 2, into: 64) == CGSize(width: 64, height: 40))
        #expect(ThumbnailSizing.fitted(pixels: .zero, scale: 2, into: 64) == .zero)
        #expect(ThumbnailSizing.fitted(pixels: CGSize(width: 10, height: 10), scale: 0, into: 64) == .zero)
    }

    @Test func onlyRegularFilesAreAskedAbout() {
        let folder = FileEntry(url: URL(fileURLWithPath: "/x/Alpha"), isDirectory: true)
        let app = FileEntry(url: URL(fileURLWithPath: "/x/Foo.app"), isDirectory: false, isPackage: true)
        let empty = FileEntry(url: URL(fileURLWithPath: "/x/empty.png"), isDirectory: false, size: 0)
        let photo = FileEntry(url: URL(fileURLWithPath: "/x/photo.png"), isDirectory: false, size: 12_000)
        let unknown = FileEntry(url: URL(fileURLWithPath: "/x/notes"), isDirectory: false)
        #expect(!ThumbnailPolicy.wantsThumbnail(folder))
        #expect(!ThumbnailPolicy.wantsThumbnail(app))
        #expect(!ThumbnailPolicy.wantsThumbnail(empty))
        #expect(ThumbnailPolicy.wantsThumbnail(photo))
        #expect(ThumbnailPolicy.wantsThumbnail(unknown))
    }

    @Test func aChangedFileGetsAnotherKey() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let a = ThumbnailKey(path: "/x/a.png", modified: t0, fileSize: 10, bucket: 64)
        #expect(a == ThumbnailKey(path: "/x/a.png", modified: t0, fileSize: 10, bucket: 64))
        #expect(a != ThumbnailKey(path: "/x/a.png", modified: t0.addingTimeInterval(1), fileSize: 10, bucket: 64), "edited → new thumbnail")
        #expect(a != ThumbnailKey(path: "/x/a.png", modified: t0, fileSize: 11, bucket: 64))
        #expect(a != ThumbnailKey(path: "/x/b.png", modified: t0, fileSize: 10, bucket: 64))
        #expect(a.with(bucket: 96).bucket == 96 && a.with(bucket: 96).identity == a.identity)
        #expect(a.string != a.with(bucket: 96).string)
    }
}

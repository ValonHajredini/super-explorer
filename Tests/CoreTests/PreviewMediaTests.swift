import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Video and audio preview (P6) — kinds, outcome, words, sound")
struct PreviewMediaTests {
    // MARK: which files are media

    @Test func videoAndAudioTypesAreClaimed() {
        #expect(PreviewMediaKinds.kind(contentType: "public.mpeg-4", ext: "mp4") == .video)
        #expect(PreviewMediaKinds.kind(contentType: "com.apple.quicktime-movie", ext: "mov") == .video)
        #expect(PreviewMediaKinds.kind(contentType: "public.mpeg-4-audio", ext: "m4a") == .audio)
        #expect(PreviewMediaKinds.kind(contentType: "public.mp3", ext: "mp3") == .audio)
        #expect(PreviewMediaKinds.kind(contentType: "public.aiff-audio", ext: "aiff") == .audio)
        #expect(PreviewMediaKinds.kind(contentType: "com.microsoft.waveform-audio", ext: "wav") == .audio)
        #expect(PreviewMediaKinds.kind(contentType: "org.xiph.flac", ext: "flac") == .audio)
        #expect(PreviewMediaKinds.kind(contentType: "public.aac-audio", ext: "aac") == .audio)
    }

    @Test func theNameDecidesWhenTheSystemGaveNoType() {
        for ext in ["mp3", "m4a", "aac", "wav", "aif", "aiff", "aifc", "flac", "caf"] {
            #expect(PreviewMediaKinds.kind(contentType: nil, ext: ext) == .audio, "\(ext)")
        }
        for ext in ["mp4", "m4v", "mov", "mkv", "webm", "avi"] {
            #expect(PreviewMediaKinds.kind(contentType: nil, ext: ext) == .video, "\(ext)")
        }
        #expect(PreviewMediaKinds.kind(contentType: nil, ext: "MP4") == .video, "the case of the extension does not matter")
        #expect(PreviewMediaKinds.kind(contentType: "public.data", ext: "mov") == .video, "an unhelpful type falls back to the name")
    }

    @Test func otherFilesAreNotMedia() {
        #expect(PreviewMediaKinds.kind(contentType: "public.plain-text", ext: "txt") == nil)
        #expect(PreviewMediaKinds.kind(contentType: "public.png", ext: "png") == nil)
        #expect(PreviewMediaKinds.kind(contentType: "com.adobe.pdf", ext: "pdf") == nil)
        #expect(PreviewMediaKinds.kind(contentType: "public.folder", ext: "") == nil)
        #expect(PreviewMediaKinds.kind(contentType: nil, ext: "") == nil)
    }

    @Test func aTypeScriptFileIsNotAVideoWhateverTheSystemGuessed() {
        // `.ts` is also MPEG-2 transport stream: the type table may say video, a developer's folder means source code
        #expect(PreviewMediaKinds.kind(contentType: "public.mpeg-2-transport-stream", ext: "ts") == nil)
        #expect(PreviewMediaKinds.kind(contentType: nil, ext: "ts") == nil)
        #expect(PreviewMediaKinds.kind(contentType: nil, ext: "m2ts") == .video)
    }

    @Test func aSmallMtsFileIsATypeScriptModuleABigOneACamcorderClip() {
        let type = "public.avchd-mpeg-2-transport-stream"
        #expect(PreviewMediaKinds.kind(contentType: type, ext: "mts", size: 4_200) == nil)
        #expect(PreviewMediaKinds.kind(contentType: type, ext: "MTS", size: 48_000_000) == .video)
        #expect(PreviewMediaKinds.kind(contentType: type, ext: "m2ts", size: 4_200) == .video, "nothing else calls itself m2ts")
    }

    @Test func aPlaylistIsNotMedia() {
        #expect(PreviewMediaKinds.kind(contentType: "public.m3u-playlist", ext: "m3u") == nil)
    }

    // MARK: what AVFoundation said

    @Test func outcomeSaysWhyAFileDoesNotPlay() {
        #expect(PreviewMediaRules.outcome(isPlayable: true, hasProtectedContent: false, hasPlayableTracks: true) == .playable)
        #expect(PreviewMediaRules.outcome(isPlayable: false, hasProtectedContent: false, hasPlayableTracks: true) == .unplayable)
        #expect(PreviewMediaRules.outcome(isPlayable: true, hasProtectedContent: false, hasPlayableTracks: false) == .unplayable, "nothing to play")
        // a copy-protected file is also "not playable" to AVFoundation, but the reason is the one the user can act on
        #expect(PreviewMediaRules.outcome(isPlayable: false, hasProtectedContent: true, hasPlayableTracks: true) == .protected)
        #expect(PreviewMediaRules.outcome(isPlayable: true, hasProtectedContent: true, hasPlayableTracks: true) == .protected)
    }

    @Test func theMessagesArePlainWords() {
        #expect(PreviewMediaRules.message(for: .playable, kind: .video) == nil)
        #expect(PreviewMediaRules.message(for: .unplayable, kind: .video)?.hasPrefix("This video can’t be played") == true)
        #expect(PreviewMediaRules.message(for: .unplayable, kind: .audio)?.hasPrefix("This audio can’t be played") == true)
        #expect(PreviewMediaRules.message(for: .protected, kind: .video)?.contains("DRM") == true)
        #expect(PreviewMediaRules.message(for: .protected, kind: .audio)?.contains("DRM") == true)
    }

    // MARK: the words of the rows

    @Test func durationIsWholeSecondsRoundedToTheNearest() {
        #expect(PreviewMediaFormat.duration(0) == "0:00")
        #expect(PreviewMediaFormat.duration(1.97) == "0:02", "a 2 s clip that encodes to 1.97 s is still 0:02")
        #expect(PreviewMediaFormat.duration(2.4) == "0:02")
        #expect(PreviewMediaFormat.duration(59.6) == "1:00")
        #expect(PreviewMediaFormat.duration(154) == "2:34")
        #expect(PreviewMediaFormat.duration(3600) == "1:00:00")
        #expect(PreviewMediaFormat.duration(3723) == "1:02:03")
        #expect(PreviewMediaFormat.duration(-5) == "0:00")
    }

    @Test func dimensionsAndFrameRate() {
        #expect(PreviewMediaFormat.dimensions(width: 1920, height: 1080) == "1920 × 1080")
        #expect(PreviewMediaFormat.frameRate(60) == "60 fps")
        #expect(PreviewMediaFormat.frameRate(29.97) == "29.97 fps")
        #expect(PreviewMediaFormat.frameRate(23.976023) == "23.98 fps")
        #expect(PreviewMediaFormat.frameRate(30.0001) == "30 fps")
    }

    @Test func aClipShotUprightIsShownUpright() {
        let natural = (width: 1920.0, height: 1080.0)
        let identity = (a: 1.0, b: 0.0, c: 0.0, d: 1.0)
        let quarterTurn = (a: 0.0, b: 1.0, c: -1.0, d: 0.0)  // what a phone stores for a portrait clip
        #expect(PreviewMediaFormat.displaySize(natural: natural, transform: identity) == (1920, 1080))
        #expect(PreviewMediaFormat.displaySize(natural: natural, transform: quarterTurn) == (1080, 1920))
        let half = (a: -1.0, b: 0.0, c: 0.0, d: -1.0)
        #expect(PreviewMediaFormat.displaySize(natural: natural, transform: half) == (1920, 1080))
    }

    @Test func codecNamesAreWhatPeopleSay() {
        #expect(PreviewMediaFormat.codecName(fourCC: "avc1") == "H.264")
        #expect(PreviewMediaFormat.codecName(fourCC: "hvc1") == "HEVC")
        #expect(PreviewMediaFormat.codecName(fourCC: "apch") == "ProRes")
        #expect(PreviewMediaFormat.codecName(fourCC: "aac ") == "AAC")
        #expect(PreviewMediaFormat.codecName(fourCC: "lpcm") == "PCM")
        #expect(PreviewMediaFormat.codecName(fourCC: ".mp3") == "MP3")
        #expect(PreviewMediaFormat.codecName(fourCC: "alac") == "Apple Lossless")
        #expect(PreviewMediaFormat.codecName(fourCC: "xyz ") == "XYZ", "an unknown code is shown as it is")
        #expect(PreviewMediaFormat.codecs(["H.264", "AAC", "AAC"]) == "H.264, AAC")
        #expect(PreviewMediaFormat.codecs([]) == nil)
        #expect(PreviewMediaFormat.codecs([""]) == nil)
    }

    @Test func tagsAreTrimmedAndEmptyOnesAreNothing() {
        #expect(PreviewMediaRules.clean("  Test Tone \n") == "Test Tone")
        #expect(PreviewMediaRules.clean("   ") == nil)
        #expect(PreviewMediaRules.clean("") == nil)
        #expect(PreviewMediaRules.clean(nil) == nil)
    }

    // MARK: the poster

    @Test func theFirstFrameOfAClipIsOftenBlackSoThePosterIsATenthInButNeverPastASecond() {
        #expect(PreviewMediaRules.posterTime(duration: 2) == 0.2)
        #expect(PreviewMediaRules.posterTime(duration: 600) == 1)
        #expect(PreviewMediaRules.posterTime(duration: 0) == 0)
        #expect(PreviewMediaRules.posterTime(duration: nil) == 0)
        #expect(PreviewMediaRules.posterTime(duration: .infinity) == 0)
    }

    // MARK: sound

    @Test func soundOnHoverIsOffByDefaultAndSilencesAVideoUntilThePointerIsOverIt() {
        #expect(PreviewMediaSettings().soundOnHover == false, "opt-in")
        // off: the user's own volume and mute decide, the pointer is irrelevant
        #expect(PreviewMediaRules.isMuted(soundOnHover: false, hovering: false, silenced: false) == false)
        #expect(PreviewMediaRules.isMuted(soundOnHover: false, hovering: true, silenced: false) == false)
        // on: silent unless hovering
        #expect(PreviewMediaRules.isMuted(soundOnHover: true, hovering: false, silenced: false))
        #expect(PreviewMediaRules.isMuted(soundOnHover: true, hovering: true, silenced: false) == false)
        // the test mode is silent whatever the user chose
        #expect(PreviewMediaRules.isMuted(soundOnHover: false, hovering: true, silenced: true))
        #expect(PreviewMediaRules.isMuted(soundOnHover: true, hovering: true, silenced: true))
    }

    @Test func settingsReadWhatEarlierBuildsWroteAndRoundTrip() throws {
        let empty = try JSONDecoder().decode(PreviewMediaSettings.self, from: Data("{}".utf8))
        #expect(empty == PreviewMediaSettings(soundOnHover: false))
        let on = try JSONEncoder().encode(PreviewMediaSettings(soundOnHover: true))
        #expect(try JSONDecoder().decode(PreviewMediaSettings.self, from: on).soundOnHover)
        #expect(PreviewMediaSettings.namespace == "preview-media")
    }

    @Test func factsOfAFileThatCannotBeReadAreEmpty() {
        let facts = MediaFacts.unplayable
        #expect(facts.outcome == .unplayable && !facts.hasVideo && facts.duration == nil && facts.codecs.isEmpty)
    }
}

import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor
@Suite struct SubtitleMenuTests {
    static let names = ["en": "English", "fr": "French", "de": "German", "es": "Spanish"]
    static func name(_ code: String) -> String { names[code] ?? code }

    static func option(_ id: String, _ language: String?) -> SubtitleOption {
        SubtitleOption(source: .track(key: id), language: language, title: id, origin: "put.io")
    }

    @Test func preferredFirstThenAlphabeticalThenOther() {
        let options = [Self.option("de1", "de"), Self.option("x", nil), Self.option("en1", "en"), Self.option("es1", "es"),
                       Self.option("fr1", "fr"), Self.option("en2", "en")]
        let groups = SubtitleMenu.groups(options, preferred: ["fr", "en"], name: Self.name)
        #expect(groups.map(\.name) == ["French", "English", "German", "Spanish", "Other"])
        #expect(groups[1].options.map(\.title) == ["en1", "en2"], "the source order is kept within a language")
        #expect(groups.last?.language == nil)
    }

    @Test func preferredLanguagesWithNothingAreLeftOut() {
        let groups = SubtitleMenu.groups([Self.option("en1", "en")], preferred: ["fr", "en"], name: Self.name)
        #expect(groups.map(\.name) == ["English"])
    }

    @Test func eachRowSaysWhereItComesFrom() {
        let inFile = SubtitleMenu.option(track: PutioSubtitle(key: "k1", language: "English", languageCode: "eng",
                                                              name: "English (from the file)", source: "mkv"), sourceName: "put.io")
        #expect(inFile.language == "en")
        #expect(inFile.sourceLine == "In the File")
        let fetched = SubtitleMenu.option(track: PutioSubtitle(key: "k2", language: "French", languageCode: "fre",
                                                               name: "Interstellar.2014.FR", source: "opensubtitles"), sourceName: "put.io")
        #expect(fetched.language == "fr")
        #expect(fetched.sourceLine == "put.io")
        #expect(fetched.title == "Interstellar.2014.FR")
        let named = SubtitleMenu.option(track: PutioSubtitle(key: "k3", language: "German"), sourceName: "Living Room")
        #expect(named.language == "de")
        #expect(named.sourceLine == "Living Room")
        let os = SubtitleMenu.option(result: SubtitleResult(fileID: 5, language: "pt-pt", release: "Rel", downloads: 1, hashMatch: true))
        #expect(os.language == "pt")
        #expect(os.sourceLine == "OpenSubtitles · matches this file")
        let unknown = SubtitleMenu.option(track: PutioSubtitle(key: "k4", language: nil, name: "Track 3"), sourceName: "put.io")
        #expect(unknown.language == nil)
    }

    @Test func timingLabelsAndSteps() {
        #expect(SubtitleTiming.steps == [-5, -1, -0.5, 0.5, 1, 5])
        #expect(SubtitleTiming.label(0) == "In sync")
        #expect(SubtitleTiming.label(-10) == "−10.0 s")
        #expect(SubtitleTiming.label(0.5) == "+0.5 s")
        #expect(SubtitleTiming.label(0.04) == "In sync")
        #expect(SubtitleTiming.steps.map(SubtitleTiming.stepTitle) == ["−5 s", "−1 s", "−0.5 s", "+0.5 s", "+1 s", "+5 s"])
    }

    @Test func stepsAddUpAndResetGoesBackToZero() async {
        let finder = SubtitleFinder(context: SubtitleFinderTests.episode, service: nil, putio: SubtitleFinderTests.putioSource(),
                                    store: LocalStore(fileURL: nil), cache: SubtitleFileCache(directory: nil), language: "en")
        await finder.choose(SubtitleFinderTests.putioTracks[1])
        await finder.shiftTiming(by: -5)
        await finder.shiftTiming(by: -5)
        #expect(SubtitleTiming.label(finder.choice?.offset ?? 0) == "−10.0 s")
        await finder.resetTiming()
        #expect(finder.choice?.offset == 0)
        #expect(finder.choice?.putioKey == "mkv-en", "the same subtitle stays on")
    }
}

@Test func spokenStepsSayOneSecond() {
    #expect(SubtitleTiming.spokenStep(-1) == "Show subtitles 1 second earlier")
    #expect(SubtitleTiming.spokenStep(0.5) == "Show subtitles 0.5 seconds later")
    #expect(SubtitleTiming.spokenStep(-5) == "Show subtitles 5 seconds earlier")
}

import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// OpenSubtitles that only has French.
private final class FrenchOnly: SubtitleService, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [[String]] = []
    var languagesAsked: [[String]] { lock.withLock { asked } }
    func search(_ search: SubtitleSearch) async throws -> [SubtitleResult] {
        lock.withLock { asked.append(search.languages) }
        return search.languages == ["fr"] ? [SubtitleResult(fileID: 9, language: "fr", release: "FR", downloads: 1)] : []
    }
    func download(fileID: Int, login: OpenSubtitlesLogin?) async throws -> SubtitleDownload {
        SubtitleDownload(link: URL(string: "https://dl.test/\(fileID).srt")!, remaining: nil)
    }
    func text(at link: URL) async throws -> String { "" }
    func login(username: String, password: String) async throws -> OpenSubtitlesLogin { throw OpenSubtitlesError.badCredentials }
}

@MainActor
@Suite struct SubtitleLanguagesTests {
    @Test func readingFallsBackToTheOneLanguage() {
        #expect(SubtitleLanguages.read(list: nil, first: "fr") == ["fr"])
        #expect(SubtitleLanguages.read(list: nil, first: nil) == [])
        #expect(SubtitleLanguages.read(list: ["fr", "en"], first: "fr") == ["fr", "en"])
    }

    @Test func anOlderBuildsChangeToTheFirstLanguageWins() {
        // An older build only knows subtitleLanguage, and writes the list back as it found it.
        #expect(SubtitleLanguages.read(list: ["fr", "en"], first: "de") == ["de", "fr", "en"])
        #expect(SubtitleLanguages.read(list: ["fr", "en"], first: "en") == ["en", "fr"])
        #expect(SubtitleLanguages.read(list: ["fr", "en"], first: nil) == [], "turned off there")
    }

    @Test func cleanAndMove() {
        #expect(SubtitleLanguages.clean([" fr", "", "en", "fr"]) == ["fr", "en"])
        #expect(SubtitleLanguages.moving(["fr", "en", "de"], from: 2, by: -1) == ["fr", "de", "en"])
        #expect(SubtitleLanguages.moving(["fr", "en", "de"], from: 0, by: -1) == ["fr", "en", "de"])
        #expect(SubtitleLanguages.moving(["fr", "en", "de"], from: 0, by: 1) == ["en", "fr", "de"])
    }

    @Test func settingsKeepTheFirstLanguageForOlderBuilds() throws {
        var settings = AppSettings.defaults
        settings.subtitleLanguages = ["fr", "en"]
        #expect(settings.subtitleLanguage == "fr")
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        #expect(object["subtitleLanguage"] as? String == "fr")
        #expect(object["subtitleLanguages"] as? [String] == ["fr", "en"])
        settings.subtitleLanguages = []
        #expect(settings.subtitleLanguage == nil)
        settings.subtitleLanguage = "de"
        #expect(settings.subtitleLanguages == ["de"])
        let older = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"subtitleLanguage":"fa"}"#.utf8))
        #expect(older.subtitleLanguages == ["fa"])
    }

    @Test func personalSettingsTooInTheProfileFile() throws {
        var personal = AppSettings.defaults.personal
        personal.subtitleLanguages = ["fr", "en"]
        let data = try JSONEncoder().encode(personal)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["subtitleLanguage"] as? String == "fr")
        #expect(try JSONDecoder().decode(PersonalSettings.self, from: data).subtitleLanguages == ["fr", "en"])
        let mixed = #"{"subtitleLanguage":"de","subtitleLanguages":["fr","en"]}"#
        #expect(try JSONDecoder().decode(PersonalSettings.self, from: Data(mixed.utf8)).subtitleLanguages == ["de", "fr", "en"])
        var settings = AppSettings.defaults
        settings.personal = personal
        #expect(settings.subtitleLanguages == ["fr", "en"])
    }

    static let tracks = [
        PutioSubtitle(key: "os-en", language: "English", languageCode: "eng", name: "Fetched", source: "opensubtitles"),
        PutioSubtitle(key: "mkv-en", language: "English", languageCode: "eng", name: "In file", source: "mkv"),
        PutioSubtitle(key: "fa", language: "Persian", languageCode: "per", name: "Farsi", source: "folder"),
    ]

    @Test func theFirstLanguageWithAnySubtitleWins() {
        #expect(SubtitleFinder.bestTrack(Self.tracks, for: ["ja", "fa", "en"])?.key == "fa")
        #expect(SubtitleFinder.bestTrack(Self.tracks, for: ["en", "fa"])?.key == "mkv-en", "inside the file first, as before")
        #expect(SubtitleFinder.bestTrack(Self.tracks, for: ["ja"]) == nil)
        #expect(SubtitleFinder.bestTrack(Self.tracks, for: []) == nil)
    }

    @Test func openSubtitlesStopsAtTheFirstLanguageWithResults() async {
        let service = FrenchOnly()
        let finder = SubtitleFinder(context: SubtitleFinderTests.episode, service: service, store: LocalStore(fileURL: nil),
                                    cache: SubtitleFileCache(directory: nil), language: "de", preferredLanguages: ["de", "fr", "en"])
        #expect(finder.language == "de", "the picker starts at the first preferred language")
        await finder.searchPreferred()
        #expect(finder.results.map(\.fileID) == [9])
        #expect(finder.language == "fr")
        // German by id then by title; then French by id, which has results: English is never asked.
        #expect(service.languagesAsked == [["de"], ["de"], ["fr"]])
    }
}

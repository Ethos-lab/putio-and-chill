import Foundation
import Testing
@testable import AMDBCore

@Suite struct SourcesFileTests {
    static func file(_ sources: String) -> Data { Data(#"{"version": 1, "sources": [\#(sources)]}"#.utf8) }

    static let simple = #"{"id": "one", "name": "One", "type": "json", "request": {"url": "https://example.org/s?q={query}"}, "fields": {"name": "title"}}"#

    @Test func readsRecipesWithDefaults() throws {
        let file = try SourcesFile.decode(Self.file(Self.simple + "," + Self.simple.replacingOccurrences(of: "\"one\"", with: "\"two\"")))
        #expect(file.problems.isEmpty)
        #expect(file.sources.map(\.id) == ["one", "two"])
        let one = file.sources[0]
        #expect(one.tag == "One")
        #expect(one.kinds == Set(SourceRecipe.QueryKind.allCases))
        #expect(one.match == .name)
        #expect(one.requests.first?.method == "GET")
        #expect(one.fields["name"]?.paths == ["title"])
    }

    @Test func wrongVersionOrNotJSON() {
        #expect(throws: SourcesFileError.wrongVersion(2)) { try SourcesFile.decode(Data(#"{"version": 2, "sources": []}"#.utf8)) }
        #expect(throws: SourcesFileError.wrongVersion(nil)) { try SourcesFile.decode(Data(#"{"sources": []}"#.utf8)) }
        #expect(throws: SourcesFileError.notJSON(line: 3)) { try SourcesFile.decode(Data("{\n\"version\": 1,\n\"sources\": [,]\n}".utf8)) }
        #expect(throws: SourcesFileError.notAnObject) { try SourcesFile.decode(Data("[]".utf8)) }
    }

    @Test func misspelledKeyLeavesOutThatSource() throws {
        let typo = Self.simple.replacingOccurrences(of: "\"one\"", with: "\"two\"").replacingOccurrences(of: "\"fields\"", with: "\"feilds\"")
        let file = try SourcesFile.decode(Self.file(Self.simple + "," + typo))
        #expect(file.sources.map(\.id) == ["one"])
        #expect(file.problems.count == 1)
        #expect(file.problems.first?.sourceID == "two")
        #expect(file.problems.first?.message.contains("feilds") == true)
    }

    @Test func plainHTTPIsRefused() throws {
        let file = try SourcesFile.decode(Self.file(Self.simple.replacingOccurrences(of: "https://", with: "http://")))
        #expect(file.sources.isEmpty)
        #expect(file.problems.first?.message.contains("https://") == true)
    }

    @Test func duplicateIDAndTooMany() throws {
        let file = try SourcesFile.decode(Self.file(Self.simple + "," + Self.simple))
        #expect(file.sources.count == 1)
        #expect(file.problems.first?.message.contains("already") == true)

        let many = (1...31).map { Self.simple.replacingOccurrences(of: "\"one\"", with: "\"s\($0)\"") }.joined(separator: ",")
        let big = try SourcesFile.decode(Self.file(many))
        #expect(big.sources.count == 30)
        #expect(big.problems.map(\.sourceID) == ["s31"])
    }

    @Test func htmlNeedsRowsAndBadRegexIsReported() throws {
        let html = #"{"id": "h", "name": "H", "type": "html", "request": {"url": "https://example.org/"}, "fields": {"name": {"regex": "<a>(.*?)</a>"}}}"#
        #expect(try SourcesFile.decode(Self.file(html)).problems.first?.message.contains("rows") == true)
        let bad = html.replacingOccurrences(of: "\"fields\"", with: #""rows": {"split": "<tr"}, "fields""#)
            .replacingOccurrences(of: "<a>(.*?)</a>", with: "(unclosed")
        #expect(try SourcesFile.decode(Self.file(bad)).problems.first?.message.contains("regex") == true)
    }

    @Test func requestAlternativesAndBody() throws {
        let recipe = #"""
        {"id": "p", "name": "P", "type": "json", "kinds": ["movie"],
         "request": [{"when": {"hasIMDb": true}, "url": "https://example.org/a", "query": {"limit": 5}},
                     {"method": "post", "url": "https://example.org/b", "body": {"q": "{query}", "size": 50, "safe": true}}],
         "fields": {"name": ["title", "filename"]}}
        """#
        let source = try #require(try SourcesFile.decode(Self.file(recipe)).sources.first)
        #expect(source.kinds == [.movie])
        #expect(source.requests.map(\.hasIMDb) == [true, nil])
        #expect(source.requests[0].query == ["limit": "5"])
        #expect(source.requests[1].method == "POST")
        #expect(source.requests[1].body == .object(["q": .string("{query}"), "size": .number(50), "safe": .bool(true)]))
        #expect(source.fields["name"]?.paths == ["title", "filename"])
    }
}

@Suite struct SourcesFileTrackerTests {
    @Test func trackersComeFromTheFile() throws {
        let json = #"{"version": 1, "trackers": ["udp://t.example:1337/announce"], "sources": [\#(SourcesFileTests.simple)]}"#
        let file = try SourcesFile.decode(Data(json.utf8))
        #expect(file.sources.first?.trackers == ["udp://t.example:1337/announce"])
        #expect(try SourcesFile.decode(SourcesFileTests.file(SourcesFileTests.simple)).sources.first?.trackers == [])
        #expect(throws: SourcesFileError.badTrackers) {
            try SourcesFile.decode(Data(#"{"version": 1, "trackers": ["javascript:x"], "sources": []}"#.utf8))
        }
    }

    @Test func magnetsHaveNoBuiltInTrackers() {
        #expect(!Magnet.make(infoHash: String(repeating: "a", count: 40), name: "x").contains("&tr="))
    }
}

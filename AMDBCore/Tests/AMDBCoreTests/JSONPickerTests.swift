import Foundation
import Testing
@testable import AMDBCore

@Suite struct JSONPickerTests {
    static func json(_ text: String) throws -> Any { try JSONSerialization.jsonObject(with: Data(text.utf8)) }

    @Test func nestedListsKeepTheirParent() throws {
        let root = try Self.json(#"{"data":{"movies":[{"title":"A","year":2020,"torrents":[{"q":"720p"},{"q":"1080p"}]},{"title":"B","torrents":[{"q":"2160p"}]},{"title":"C"}]}}"#)
        let items = JSONPicker.items(root, path: "data.movies[].torrents[]")
        #expect(items.compactMap { JSONPicker.string($0, "q") } == ["720p", "1080p", "2160p"])
        #expect(items.compactMap { JSONPicker.string($0, "parent.title") } == ["A", "A", "B"])
        #expect(JSONPicker.int64(items[0], "parent.year") == 2020)
        #expect(JSONPicker.int64(items[2], "parent.year") == nil)
    }

    @Test func topLevelListAndIndexes() throws {
        let root = try Self.json(#"[{"name":["a.mkv"],"size":[123]},{"name":["b.nfo"],"size":["45"],"seeders":"523","x":null}]"#)
        let items = JSONPicker.items(root, path: nil)
        #expect(items.count == 2)
        #expect(JSONPicker.string(items[0], "name[0]") == "a.mkv")
        #expect(JSONPicker.int64(items[0], "size[0]") == 123)
        #expect(JSONPicker.int64(items[1], "size[0]") == 45)
        #expect(JSONPicker.int64(items[1], "seeders") == 523)
        #expect(JSONPicker.string(items[1], "x") == nil)
        #expect(JSONPicker.string(items[1], "missing.deeper") == nil)
    }

    @Test func missingListIsEmpty() throws {
        #expect(JSONPicker.items(try Self.json(#"{"torrents":null}"#), path: "torrents[]").isEmpty)
        #expect(JSONPicker.items(try Self.json(#"{"status":"ok"}"#), path: "data.movies[].torrents[]").isEmpty)
    }
}

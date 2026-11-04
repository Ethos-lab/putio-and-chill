import Foundation
import Testing
@testable import AMDBCore

/// The repo's sources file (sources/search-sources.json), the one users put in their put.io.
enum Recipes {
    static let fileURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "sources/search-sources.json")

    static func file() throws -> SourcesFile {
        try SourcesFile.decode(Data(contentsOf: fileURL))
    }

    static func recipe(_ id: String) throws -> SourceRecipe {
        let file = try file()
        #expect(file.problems.isEmpty, "\(file.problems)")
        return try #require(file.sources.first { $0.id == id })
    }

    static func provider(_ id: String, transport: any HTTPTransport, change: (inout SourceRecipe) -> Void = { _ in }) throws -> RecipeProvider {
        var recipe = try recipe(id)
        change(&recipe)
        return RecipeProvider(recipe: recipe, transport: transport)
    }
}

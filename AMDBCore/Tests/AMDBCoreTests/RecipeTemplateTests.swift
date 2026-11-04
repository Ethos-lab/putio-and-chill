import Foundation
import Testing
@testable import AMDBCore

@Suite struct RecipeTemplateTests {
    @Test func searchValues() {
        let episode = RecipeTemplate.values(for: .episode(imdbID: "tt11280740", title: "Severance", season: 2, episode: 4))
        #expect(episode["query"] == "Severance S02E04")
        #expect(episode["imdbDigits"] == "11280740")
        #expect(episode["season"] == "2")
        #expect(episode["episode"] == "4")
        let movie = RecipeTemplate.values(for: .movie(imdbID: nil, title: "Dune: Part Two", year: 2024), page: 2)
        #expect(movie["query"] == "Dune Part Two 2024")
        #expect(movie["title"] == "Dune Part Two")
        #expect(movie["year"] == "2024")
        #expect(movie["page"] == "2")
        #expect(movie["imdb"] == nil)
        #expect(RecipeTemplate.values(for: .text("x"))["title"] == nil)
    }

    @Test func transformsAndDefaults() {
        #expect(RecipeTemplate("q={query|keywords}").render(["query": "Grey's Anatomy S20E01"]) == "q=Greys Anatomy S20E01")
        #expect(RecipeTemplate("[{type|upper|default:WEB}]").render(["type": "bluray"]) == "[BLURAY]")
        #expect(RecipeTemplate("[{type|upper|default:WEB}]").render([:]) == "[WEB]")
        #expect(RecipeTemplate("{imdb}").render([:]) == nil)
        #expect(RecipeTemplate("{imdb}").render(["imdb": ""]) == nil)
        #expect(RecipeTemplate("no variables").render([:]) == "no variables")
    }

    @Test func pathEncoding() {
        let url = RecipeTemplate("https://x.org/keywords:{query}:order/").render(["query": "Dune Part Two"], encode: RecipeTemplate.pathEncode)
        #expect(url == "https://x.org/keywords:Dune%20Part%20Two:order/")
        #expect(RecipeTemplate("https://x.org{detail}").render(["detail": "/post-detail/8a/x/"], encode: RecipeTemplate.pathEncode)
            == "https://x.org/post-detail/8a/x/")
    }
}

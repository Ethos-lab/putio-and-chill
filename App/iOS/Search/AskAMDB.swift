import AMDBCore
import AMDBKit
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Ask Arcana reads most sentences itself (AskReader). For the rest, where Apple Intelligence is on, it fills in search
/// filters and names titles; each title is looked up on TMDB before it's shown.
enum AskAMDB {
    /// Apple Intelligence is on and its model is ready (iOS 26+, supported iPhone/iPad).
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    static func request(for text: String) async throws -> AskRequest {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            let response = try await session.respond(to: text, generating: AskPlan.self)
            return response.content.request
        }
        #endif
        return AskRequest()
    }

    /// Why Apple Intelligence didn't answer, for the person who asked ("couldn't answer that right now" said nothing).
    static func explain(_ error: any Error) -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal:
                return "Apple Intelligence wouldn't answer that one. Try saying it differently."
            case .exceededContextWindowSize:
                return "That's too long for Apple Intelligence. Try a shorter request."
            case .assetsUnavailable:
                return "Apple Intelligence isn't ready yet: its model may still be downloading. Try again later."
            case .rateLimited, .concurrentRequests:
                return "Apple Intelligence is busy. Try again in a moment."
            case .unsupportedLanguageOrLocale:
                return "Apple Intelligence doesn't understand that language yet."
            default:
                break
            }
        }
        #endif
        // Anything else (the safety check failing to run, say): which part failed, briefly.
        let error = error as NSError
        let part = error.domain.split(separator: ".").last.map(String.init) ?? error.domain
        return "Apple Intelligence couldn't answer that (\(part) error \(error.code)). Try again later."
    }

    private static let instructions = """
        You turn a person's request for something to watch into search filters for a movie database. \
        Only fill in what the request says or clearly implies; leave everything else empty. \
        Decades mean year ranges (the 90s are 1990 to 1999). "Short" means under 100 minutes. \
        Words like "acclaimed", "great" or "best" mean a minimum rating of 7.5. \
        Countries or languages become an ISO 639-1 original language code (Korean is ko, French is fr). \
        If they name a specific title to be like, put it in similarTo. \
        In titles, list real movies or shows that fit the request, including the one they describe if they describe a plot.
        """
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct AskPlan {
    @Guide(description: "movie, tv, or any. Use tv for series or shows, movie for films; any if not said.")
    var kind: String
    @Guide(description: "Genres, only from: Action, Adventure, Animation, Comedy, Crime, Documentary, Drama, Family, Fantasy, History, Horror, Music, Mystery, Romance, Science Fiction, Thriller, War, Western.", .maximumCount(3))
    var genres: [String]
    @Guide(description: "Earliest release year, only if the request implies one.")
    var yearFrom: Int?
    @Guide(description: "Latest release year, only if the request implies one.")
    var yearTo: Int?
    @Guide(description: "Maximum length in minutes, only if length is mentioned.")
    var maxRuntimeMinutes: Int?
    @Guide(description: "Minimum rating from 0 to 10, only if quality is mentioned.")
    var minRating: Double?
    @Guide(description: "A specific movie or show title the person wants something similar to.")
    var similarTo: String?
    @Guide(description: "Up to three short topic words, like heist, time travel, space, revenge.", .maximumCount(3))
    var keywords: [String]
    @Guide(description: "Up to ten real, released movies or shows that fit the request best, best first. Exact English titles only.", .maximumCount(10))
    var titles: [String]
    @Guide(description: "ISO 639-1 original language code if a language or country is asked for.")
    var language: String?
    @Guide(description: "popular, rating, or newest.")
    var sort: String

    var request: AskRequest {
        var request = AskRequest(kind: AskRequest.Kind(rawValue: kind.lowercased()) ?? .any,
                   genres: genres.filter { name in AskRequest.genreNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame } },
                   yearFrom: yearFrom, yearTo: yearTo, maxRuntime: maxRuntimeMinutes.flatMap { $0 > 0 ? $0 : nil },
                   minRating: minRating.flatMap { (1...10).contains($0) ? $0 : nil },
                   similarTo: similarTo.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 },
                   keywords: keywords.filter { !$0.isEmpty }, language: language.flatMap { $0.count == 2 ? $0.lowercased() : nil },
                   sort: AskRequest.Sort(rawValue: sort.lowercased()) ?? .popular)
        request.titles = titles.filter { !$0.isEmpty }
        return request
    }
}
#endif

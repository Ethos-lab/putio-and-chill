import AMDBCore
import Foundation
import Observation

/// Reads the user's search sources from `search-sources.json` in the top folder of their put.io, and keeps the last
/// good copy on the device so searches work while put.io is slow or down. Every outcome is in `status`.
@Observable @MainActor
public final class SourcesFileLoader {
    public enum Status: Equatable, Sendable {
        /// Not read yet (or signed out of put.io).
        case notLoaded
        /// put.io has no search-sources.json.
        case noFile
        case loaded(count: Int, readAt: Date)
        /// The file couldn't be read; the last good copy (if any) is still used.
        case failed(String)
    }

    /// Files bigger than this aren't a sources file.
    public static let maxFileBytes: Int64 = 1_000_000
    /// How often coming back to the app reads the file again.
    public static let refreshInterval: TimeInterval = 3600

    public private(set) var status: Status = .notLoaded
    /// The sources in use.
    public private(set) var file: SourcesFile?
    /// When the copy in use was read from put.io.
    public private(set) var readAt: Date?
    public private(set) var isLoading = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let http: HTTPRequester
    @ObservationIgnored private var lastAttempt: Date?

    static let dataKey = "amdb.searchSources"
    static let dateKey = "amdb.searchSources.readAt"

    public init(defaults: UserDefaults = .standard, transport: any HTTPTransport = URLSessionTransport()) {
        self.defaults = defaults
        self.http = HTTPRequester(service: "putio", transport: transport)
        if let data = defaults.data(forKey: Self.dataKey), let cached = try? SourcesFile.decode(data) {
            file = cached
            readAt = defaults.object(forKey: Self.dateKey) as? Date
            status = .loaded(count: cached.sources.count, readAt: readAt ?? .distantPast)
        }
    }

    /// Reads the file from put.io: always when `force`, otherwise at most once an hour. Returns whether the sources
    /// in use changed.
    @discardableResult
    public func load(putio: (any PutioService)?, force: Bool = false, now: Date = Date()) async -> Bool {
        guard let putio else {
            let changed = file != nil
            forget()
            status = .notLoaded
            return changed
        }
        if !force, let lastAttempt, now.timeIntervalSince(lastAttempt) < Self.refreshInterval { return false }
        guard !isLoading else { return false }
        isLoading = true
        defer { isLoading = false }
        lastAttempt = now

        let top: PutioFileList
        do {
            top = try await putio.listFiles(parentID: 0)
        } catch {
            status = .failed("Couldn't read your put.io to find \(SourcesFile.fileName): \(Self.describe(error))")
            return false
        }
        guard let entry = top.files.first(where: { !$0.isFolder && $0.name.caseInsensitiveCompare(SourcesFile.fileName) == .orderedSame })
        else {
            let changed = file != nil
            forget()
            status = .noFile
            return changed
        }
        if let size = entry.size, size > Self.maxFileBytes {
            status = .failed("\(SourcesFile.fileName) is over 1 MB, so it wasn't read.")
            return false
        }
        let data: Data
        do {
            let url = try await putio.originalURL(fileID: entry.id)
            data = try await http.data(.get(url, headers: ["Accept": "application/json, text/plain, */*"]))
        } catch {
            status = .failed("Couldn't download \(SourcesFile.fileName) from put.io: \(Self.describe(error))")
            return false
        }
        let decoded: SourcesFile
        do {
            decoded = try SourcesFile.decode(data)
        } catch {
            status = .failed(error.message)
            return false
        }
        let changed = decoded != file
        file = decoded
        readAt = now
        defaults.set(data, forKey: Self.dataKey)
        defaults.set(now, forKey: Self.dateKey)
        status = .loaded(count: decoded.sources.count, readAt: now)
        return changed
    }

    /// One line for Settings: what was read and when, or what went wrong.
    public func statusText(now: Date = Date()) -> String {
        let name = SourcesFile.fileName
        switch status {
        case .notLoaded:
            return file == nil ? "\(name) hasn't been read from put.io yet." : Self.count(file?.sources.count ?? 0, from: name, readAt: readAt, now: now)
        case .noFile:
            return "There's no \(name) in the top folder of your put.io, so there's nothing to search."
        case let .loaded(count, readAt):
            return Self.count(count, from: name, readAt: readAt, now: now)
        case let .failed(message):
            guard let readAt, file != nil else { return message }
            return "\(message) Still using the copy read \(Self.relative(readAt, now: now))."
        }
    }

    private static func count(_ count: Int, from name: String, readAt: Date?, now: Date) -> String {
        let sources = count == 1 ? "1 source" : "\(count) sources"
        guard let readAt, readAt != .distantPast else { return "\(sources) from \(name)." }
        return "\(sources) from \(name), read \(relative(readAt, now: now))."
    }

    private static func relative(_ date: Date, now: Date) -> String {
        now.timeIntervalSince(date) < 60 ? "just now" : RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
    }

    /// Drops the sources in use (another put.io account signed in); the next `load` reads that account's file.
    public func forgetFile() {
        forget()
        status = .notLoaded
    }

    private func forget() {
        file = nil
        readAt = nil
        lastAttempt = nil
        defaults.removeObject(forKey: Self.dataKey)
        defaults.removeObject(forKey: Self.dateKey)
    }

    private static func describe(_ error: any Error) -> String {
        (error as? AppError)?.message ?? error.localizedDescription
    }
}

extension SourcesFileLoader {
    /// The status is something to fix (no file, or the file couldn't be read).
    public var statusIsProblem: Bool {
        switch status {
        case .noFile, .failed: true
        case .notLoaded, .loaded: false
        }
    }
}

extension SourceRecipe {
    /// "Movies and episodes · JSON", for Settings.
    public var summary: String {
        let order: [(QueryKind, String)] = [(.movie, "movies"), (.episode, "episodes"), (.season, "seasons"), (.text, "text")]
        let names = order.filter { kinds.contains($0.0) }.map(\.1)
        let what = names.count == order.count ? "Everything" : names.joined(separator: ", ").capitalizedFirst
        let how = switch type {
        case .json: "JSON"
        case .html: "web page"
        case .torznab: "Torznab server"
        }
        return "\(what) · \(how)"
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

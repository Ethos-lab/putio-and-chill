import Foundation

/// The pictures a profile can have without a photo.
public enum ProfileIcon: String, CaseIterable, Sendable {
    case popcorn, film, clapper, masks, tv, game, crown, star, flame, moon, paw, headphones

    /// The SF Symbol drawn for it.
    public var symbol: String {
        switch self {
        case .popcorn: "popcorn.fill"
        case .film: "film.fill"
        case .clapper: "movieclapper.fill"
        case .masks: "theatermasks.fill"
        case .tv: "tv.fill"
        case .game: "gamecontroller.fill"
        case .crown: "crown.fill"
        case .star: "star.fill"
        case .flame: "flame.fill"
        case .moon: "moon.stars.fill"
        case .paw: "pawprint.fill"
        case .headphones: "headphones"
        }
    }

    /// Unknown names (a newer build's icon) show as popcorn.
    public static func named(_ name: String) -> ProfileIcon { ProfileIcon(rawValue: name) ?? .popcorn }
}

public struct ProfilePicture: Codable, Sendable, Equatable {
    /// A `ProfileIcon` raw value; kept as a string so a newer build's icon survives a save here.
    public var icon: String
    /// When the photo was set; nil: no photo. Also the photo's version, so caches know when to fetch it again.
    public var photoAt: Date?

    public init(icon: ProfileIcon, photoAt: Date? = nil) { self.icon = icon.rawValue; self.photoAt = photoAt }
}

/// The settings that belong to a person (a profile), not the house. Everything else in `AppSettings` stays shared, or
/// is the device's own (downloads, the player for videos it can't play): those never change with the profile.
public struct PersonalSettings: Codable, Sendable, Equatable {
    public var audioLanguage: String?
    public var subtitleLanguages: [String] = [] {
        didSet { if subtitleLanguage != subtitleLanguages.first { subtitleLanguage = subtitleLanguages.first } }
    }
    /// The first preferred language (older builds read only this). Setting it makes the list that one language.
    public var subtitleLanguage: String? {
        didSet { if subtitleLanguages.first != subtitleLanguage { subtitleLanguages = subtitleLanguage.map { [$0] } ?? [] } }
    }
    public var subtitleStyle: SubtitleStyle
    public var autoPlayNextEpisode: Bool
    public var autoPlayCountdown: Bool
    public var defaultResolution: Int?
    public var oneTapGet: Bool
    public var smartGet: SmartGetRule
    public var episodeAlerts: Bool
    public var episodeAlertHour: Int
    /// After a movie or an episode was watched, ask how it was (`AppModel.shouldAskToRate`).
    public var askForRating: Bool
    /// Skip TV episodes' intros automatically when their times are known (`IntroTracker`).
    public var skipIntros: Bool
    /// Settings this build doesn't know (a newer build's, or the device settings older files carried), as a JSON
    /// object, written back unchanged by `ProfileFile` (not part of Codable, nor of `==`).
    public var extra: Data?

    public init(audioLanguage: String?, subtitleLanguage: String?, subtitleLanguages: [String] = [], subtitleStyle: SubtitleStyle,
                autoPlayNextEpisode: Bool, autoPlayCountdown: Bool, defaultResolution: Int?, oneTapGet: Bool, smartGet: SmartGetRule,
                episodeAlerts: Bool, episodeAlertHour: Int, askForRating: Bool = true, skipIntros: Bool = false) {
        self.audioLanguage = audioLanguage
        self.subtitleLanguages = subtitleLanguages.isEmpty ? (subtitleLanguage.map { [$0] } ?? []) : subtitleLanguages
        self.subtitleLanguage = self.subtitleLanguages.first
        self.subtitleStyle = subtitleStyle
        self.autoPlayNextEpisode = autoPlayNextEpisode; self.autoPlayCountdown = autoPlayCountdown
        self.defaultResolution = defaultResolution; self.oneTapGet = oneTapGet; self.smartGet = smartGet
        self.episodeAlerts = episodeAlerts; self.episodeAlertHour = episodeAlertHour; self.askForRating = askForRating
        self.skipIntros = skipIntros
        extra = nil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case audioLanguage, subtitleLanguage, subtitleLanguages, subtitleStyle, autoPlayNextEpisode, autoPlayCountdown, defaultResolution
        case oneTapGet, smartGet, episodeAlerts, episodeAlertHour, askForRating, skipIntros
    }

    /// The same settings; what this build doesn't know (`extra`) doesn't count.
    public static func == (a: PersonalSettings, b: PersonalSettings) -> Bool {
        a.audioLanguage == b.audioLanguage && a.subtitleLanguages == b.subtitleLanguages && a.subtitleStyle == b.subtitleStyle
            && a.autoPlayNextEpisode == b.autoPlayNextEpisode && a.autoPlayCountdown == b.autoPlayCountdown
            && a.defaultResolution == b.defaultResolution && a.oneTapGet == b.oneTapGet && a.smartGet == b.smartGet
            && a.episodeAlerts == b.episodeAlerts && a.episodeAlertHour == b.episodeAlertHour
            && a.askForRating == b.askForRating && a.skipIntros == b.skipIntros
    }
}

extension PersonalSettings {
    /// A file from an older or newer build: missing or unknown values fall back to the app's defaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.defaults.personal
        audioLanguage = try c.decodeIfPresent(String.self, forKey: .audioLanguage)
        let first = try c.decodeIfPresent(String.self, forKey: .subtitleLanguage)
        subtitleLanguages = SubtitleLanguages.read(list: try? c.decodeIfPresent([String].self, forKey: .subtitleLanguages),
                                                   first: first)
        subtitleLanguage = subtitleLanguages.first
        subtitleStyle = (try? c.decodeIfPresent(SubtitleStyle.self, forKey: .subtitleStyle)) ?? d.subtitleStyle
        autoPlayNextEpisode = try c.decodeIfPresent(Bool.self, forKey: .autoPlayNextEpisode) ?? d.autoPlayNextEpisode
        autoPlayCountdown = try c.decodeIfPresent(Bool.self, forKey: .autoPlayCountdown) ?? d.autoPlayCountdown
        defaultResolution = try c.decodeIfPresent(Int.self, forKey: .defaultResolution)
        oneTapGet = try c.decodeIfPresent(Bool.self, forKey: .oneTapGet) ?? d.oneTapGet
        smartGet = (try? c.decodeIfPresent(SmartGetRule.self, forKey: .smartGet)) ?? d.smartGet
        episodeAlerts = try c.decodeIfPresent(Bool.self, forKey: .episodeAlerts) ?? d.episodeAlerts
        episodeAlertHour = min(max(try c.decodeIfPresent(Int.self, forKey: .episodeAlertHour) ?? d.episodeAlertHour, 0), 23)
        // Added in build 55: older files don't have it, and a value this build can't read is the default.
        askForRating = (try? c.decodeIfPresent(Bool.self, forKey: .askForRating)) ?? d.askForRating
        // Added in build 59.
        skipIntros = (try? c.decodeIfPresent(Bool.self, forKey: .skipIntros)) ?? d.skipIntros
        extra = nil
    }
}

extension AppSettings {
    /// The settings that belong to a person (a profile), not the house. Setting them leaves `extra` behind (it's the
    /// profile file's) and the device's own settings alone.
    public var personal: PersonalSettings {
        get {
            PersonalSettings(audioLanguage: audioLanguage, subtitleLanguage: subtitleLanguage, subtitleLanguages: subtitleLanguages,
                             subtitleStyle: subtitleStyle,
                             autoPlayNextEpisode: autoPlayNextEpisode, autoPlayCountdown: autoPlayCountdown,
                             defaultResolution: defaultResolution, oneTapGet: oneTapGet, smartGet: smartGet,
                             episodeAlerts: episodeAlerts, episodeAlertHour: episodeAlertHour, askForRating: askForRating,
                             skipIntros: skipIntros)
        }
        set {
            audioLanguage = newValue.audioLanguage; subtitleLanguages = newValue.subtitleLanguages
            subtitleStyle = newValue.subtitleStyle; autoPlayNextEpisode = newValue.autoPlayNextEpisode
            autoPlayCountdown = newValue.autoPlayCountdown; defaultResolution = newValue.defaultResolution
            oneTapGet = newValue.oneTapGet; smartGet = newValue.smartGet
            episodeAlerts = newValue.episodeAlerts; episodeAlertHour = newValue.episodeAlertHour
            askForRating = newValue.askForRating
            skipIntros = newValue.skipIntros
        }
    }
}

/// What a profile has watched, as its file carries it. Positions and removed cards are per file (keyed by file ID);
/// what was seen is per title (`titles`).
public struct ProfileWatchState: Codable, Sendable, Equatable {
    public var positions: [Int64: WatchProgress] = [:]
    /// Continue Watching cards the user removed, with what the card showed then (`ContinueWatching.swift`).
    public var hiddenCards: [Int64: Int] = [:]
    public var log: [WatchLogEntry] = []
    /// Movies and episodes seen (or started again since), by `TitleMarks.key`. The file keeps them at its top level
    /// (`seen`), not in `watch`: an older build keeps unknown top-level fields, never unknown ones in here.
    public var titles: [String: TitleMark] = [:]

    public init(positions: [Int64: WatchProgress] = [:], hiddenCards: [Int64: Int] = [:], log: [WatchLogEntry] = [],
                titles: [String: TitleMark] = [:]) {
        self.positions = positions; self.hiddenCards = hiddenCards; self.log = log; self.titles = titles
    }
}

/// One person's profile: who they are, their personal settings and what they watched and saved. Saved as one JSON file
/// in put.io (`ProfileFile`). Each part carries its own date so two copies merge part by part (`merged`).
public struct Profile: Codable, Sendable, Equatable, Identifiable {
    /// The file format this build writes.
    public static let version = 1

    public var version: Int
    /// Lowercase UUID; also the file name.
    public var id: String
    public var name: String
    public var picture: ProfilePicture
    /// The profile made from the app's data before profiles: it keeps put.io's and the servers' watch state.
    public var isMain: Bool
    public var createdAt: Date
    /// Name or picture last changed.
    public var identityAt: Date
    /// Last saved.
    public var updatedAt: Date
    public var settings: PersonalSettings
    public var settingsAt: Date
    public var watch: ProfileWatchState
    public var myList: [MyListChange]
    public var followed: [MyListChange]
    public var imdbLink: String?
    public var imdbLinkAt: Date
    public var recentSearches: [String]
    /// Subtitles picked per put.io file ID.
    public var subtitleChoices: [Int64: SubtitleChoice]
    /// The profile's own ratings, 1–10, by `TitleMarks.key` (`TitleRatings`). At the top level of the file
    /// (`ratings`), like `seen`: an older build keeps unknown top-level fields. Only ever in the profile file.
    public var ratings: [String: TitleRating]
    /// The child's birth month and year: a Kids profile (nil: an ordinary one). Never on the main profile. At the top level of the file ("kids"), so an older build keeps it.
    public var kids: KidsInfo?
    /// The parent PIN (main profile only), "kidsPin" in its file.
    public var kidsPin: KidsPin?
    /// A `kids` this build can't read, kept and written back unchanged (not part of Codable). While it's there the
    /// profile counts as a Kids profile aged 0, the most restrictive, never an unrestricted one.
    public var unreadKids: Data?
    /// A `kidsPin` (main profile) this build can't read: a PIN exists but can't be checked. Kept and written back.
    public var unreadKidsPin: Data?
    /// Top-level fields this build doesn't know, as JSON, written back unchanged (not part of Codable).
    public var extra: Data?
    /// Marks of the file's `seen` this build can't read (a newer build's), as a JSON object by title key, written back
    /// unchanged for titles this build has no mark of its own (not part of Codable).
    public var unreadSeen: Data?
    /// Ratings of the file's `ratings` this build can't read, kept and written back as `unreadSeen` is.
    public var unreadRatings: Data?

    public init(id: String = UUID().uuidString.lowercased(), name: String, icon: ProfileIcon, isMain: Bool,
                settings: PersonalSettings, now: Date) {
        version = Self.version; self.id = id; self.name = name; picture = ProfilePicture(icon: icon); self.isMain = isMain
        createdAt = now; identityAt = now; updatedAt = now; self.settings = settings; settingsAt = now
        watch = ProfileWatchState(); myList = []; followed = []; imdbLink = nil; imdbLinkAt = now; recentSearches = []
        subtitleChoices = [:]; ratings = [:]; kids = nil; kidsPin = nil; unreadKids = nil; unreadKidsPin = nil; extra = nil; unreadSeen = nil; unreadRatings = nil
    }

    /// A Kids profile: a readable `kids`, or one this build can't read (never treated as unrestricted).
    public var isKids: Bool { !isMain && !isGuest && (kids != nil || unreadKids != nil) }

    // MARK: Guest

    /// The built-in Guest's id: the same on every device, and never a UUID (put.io's profile files are only read
    /// under a UUID name), so no file can be taken for it.
    public static let guestID = "guest"
    public static let guestName = "Guest"

    /// The built-in Guest (`Profiles.listed`): no file in put.io, records nothing (`AppModel.isGuest`).
    public var isGuest: Bool { id == Self.guestID }

    /// A profile named "Guest" (any case) from before the built-in one, that isn't the main or a Kids profile: the
    /// built-in Guest replaces it (`Profiles` deletes its file the first time it sees it).
    public var isOldGuest: Bool {
        !isGuest && !isMain && !isKids && Self.isGuestName(name)
    }

    /// "Guest", any case, spaces around it ignored.
    static func isGuestName(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(guestName) == .orderedSame
    }

    /// The device's language (ISO 639-1), Guest's subtitle language.
    public static var deviceLanguage: String? {
        Locale.current.language.languageCode?.identifier.lowercased()
    }

    /// The built-in Guest: the app's default settings, with `language` (the device's) as its subtitle language; no
    /// watch state, lists, ratings or IMDb link.
    public static func guest(language: String? = deviceLanguage) -> Profile {
        var settings = AppSettings.defaults.personal
        if let language, language.count == 2 { settings.subtitleLanguages = [language] }
        return Profile(id: guestID, name: guestName, icon: .popcorn, isMain: false, settings: settings,
                       now: Date(timeIntervalSince1970: 0))
    }

    /// The child's age on `date`; 0 when `kids` can't be read; nil for an ordinary profile.
    public func kidsAge(on date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Int? {
        guard isKids else { return nil }
        return kids?.age(on: date, calendar: calendar) ?? 0
    }

    /// A parent PIN is set, even one this build can't read.
    public var hasKidsPin: Bool { kidsPin.map { !$0.isCleared } ?? (unreadKidsPin != nil) }

    /// Whether `pin` is the parent PIN; an unreadable one matches nothing.
    public func kidsPinMatches(_ pin: String) -> Bool { kidsPin?.matches(pin) ?? false }

    /// The same content ignoring `updatedAt` (to tell whether anything changed since the last save).
    public func sameContent(as other: Profile) -> Bool {
        var other = other
        other.updatedAt = updatedAt
        return self == other
    }
}

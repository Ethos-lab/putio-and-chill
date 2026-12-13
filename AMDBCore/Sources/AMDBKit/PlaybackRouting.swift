import AMDBCore
import Foundation

/// Which player plays a video.
public enum PlaybackEngineKind: String, Codable, Sendable, CaseIterable {
    /// Apple's player on put.io's HLS stream: AirPlay, Picture in Picture and the system's controls all work.
    case apple
    /// The built-in player (FFmpeg) on the original file: plays what Apple's can't, without put.io converting it.
    case builtIn
}

/// Settings → Playback: what happens to a video Apple's player can't play.
public enum UnsupportedVideoPlayer: String, Codable, Sendable, CaseIterable {
    /// Play the original file with the built-in player (put.io converts it only if that fails too).
    case builtIn
    /// Have put.io convert it to MP4 first, as before.
    case convert
}

/// One step of playing a file.
public enum PlaybackStep: Equatable, Sendable {
    case play(PlaybackEngineKind)
    /// put.io converts it to MP4, then Apple's player plays the stream.
    case convert
    /// Nothing left to try.
    case fail
}

/// Whether Apple's player can decode what's in a file, from put.io's codec info.
public enum CodecVerdict: Equatable, Sendable {
    case applePlays
    /// The codec it can't decode ("mpeg4", "dts"…).
    case appleCannotPlay(String)
    case unknown

    /// Decides from the codecs. Only a codec known not to play makes it `appleCannotPlay`; anything not on either
    /// list leaves it `unknown` (the failure path decides then). Several audio tracks: one Apple can play is enough.
    /// `hardwareVP9` / `hardwareAV1`: this device decodes them in hardware (Apple's player needs that).
    public static func of(_ info: PutioMediaInfo, hardwareVP9: Bool = false, hardwareAV1: Bool = false) -> CodecVerdict {
        // Cover art in a file shows up as a video stream: ignore stills.
        let video = info.videoCodecs.first { !stillCodecs.contains($0) }
        if let video {
            if unsupportedVideo.contains(video)
                || (video == "vp9" && !hardwareVP9) || (video == "av1" && !hardwareAV1) {
                return .appleCannotPlay(video)
            }
        }
        if !info.audioCodecs.isEmpty, info.audioCodecs.allSatisfy(unsupportedAudio.contains) {
            return .appleCannotPlay(info.audioCodecs[0])
        }
        let videoKnown = video.map { supportedVideo.contains($0) || ($0 == "vp9" && hardwareVP9) || ($0 == "av1" && hardwareAV1) }
        let audioKnown = info.audioCodecs.isEmpty || info.audioCodecs.contains(where: supportedAudio.contains)
        return videoKnown == true && audioKnown ? .applePlays : .unknown
    }

    static let stillCodecs: Set<String> = ["mjpeg", "png", "bmp", "gif", "webp"]
    static let supportedVideo: Set<String> = ["h264", "hevc", "h265", "avc", "avc1", "hvc1", "prores"]
    static let unsupportedVideo: Set<String> = [
        "mpeg4", "xvid", "divx", "dx50", "div3", "msmpeg4", "msmpeg4v1", "msmpeg4v2", "msmpeg4v3", "mpeg1video",
        "mpeg2video", "mpeg2", "vc1", "wmv1", "wmv2", "wmv3", "vp8", "vp6", "vp6f", "vp6a", "flv1", "theora",
        "rv10", "rv20", "rv30", "rv40",
    ]
    static let supportedAudio: Set<String> = ["aac", "ac3", "eac3", "mp3", "flac", "alac", "opus", "pcm_s16le", "pcm_s24le"]
    static let unsupportedAudio: Set<String> = [
        "dts", "dca", "truehd", "mlp", "wmav1", "wmav2", "wmapro", "wmalossless", "wmavoice", "vorbis", "cook", "sipr",
        "atrac3", "ralf", "ra_144", "ra_288", "nellymoser", "speex", "pcm_dvd", "pcm_bluray",
    ]
}

/// The routing rules, without side effects (so they can be tested on their own).
public enum PlaybackRoute {
    /// The first player to try. Apple's stays the default: most files play there, with AirPlay and the system's
    /// Picture in Picture. The built-in player goes first only when it worked for this file before, or when put.io
    /// says the file needs converting and its codecs confirm Apple's player can't decode it.
    public static func first(remembered: PlaybackEngineKind?, needsConvert: Bool, verdict: CodecVerdict,
                             preference: UnsupportedVideoPlayer, builtInAvailable: Bool) -> PlaybackStep {
        guard builtInAvailable, preference == .builtIn else { return .play(.apple) }
        if let remembered { return .play(remembered) }
        if needsConvert, case .appleCannotPlay = verdict { return .play(.builtIn) }
        return .play(.apple)
    }

    /// What to do after `failed` didn't play. put.io's conversion comes last, and only when put.io says the
    /// file needs it (it also flags videos that only web browsers can't play).
    public static func after(failed: PlaybackEngineKind, tried: Set<PlaybackEngineKind>, needsConvert: Bool,
                             verdict: CodecVerdict, preference: UnsupportedVideoPlayer, builtInAvailable: Bool) -> PlaybackStep {
        let builtIn = builtInAvailable && preference == .builtIn
        switch failed {
        case .apple:
            if builtIn, !tried.contains(.builtIn) { return .play(.builtIn) }
        case .builtIn:
            // Went straight to the built-in player (remembered, say) and it failed: Apple's may still play it.
            if case .appleCannotPlay = verdict {} else if !tried.contains(.apple) { return .play(.apple) }
        }
        return needsConvert ? .convert : .fail
    }
}

/// How an offline copy of a put.io file is made.
public enum DownloadRoute: Equatable, Sendable {
    /// Apple's stream download (HLS), for Apple's player.
    case stream
    /// The original file, for the built-in player.
    case original
    /// put.io converts it to MP4 first, then its stream is downloaded (the Mac, which has no built-in player, or
    /// Settings prefers converting).
    case convert

    /// Where to start. Like playing, but put.io's codec info decides on its own when it says Apple's player can't
    /// decode the file, even without put.io's "needs converting" flag: a download that fails costs much more than a
    /// player that moves on. `mp4Ready`: put.io already made an MP4 (its stream then plays anywhere).
    public static func first(remembered: PlaybackEngineKind?, verdict: CodecVerdict, mp4Ready: Bool,
                             preference: UnsupportedVideoPlayer, builtInAvailable: Bool) -> DownloadRoute {
        let builtIn = builtInAvailable && preference == .builtIn
        if builtIn, remembered == .builtIn { return .original }
        guard case .appleCannotPlay = verdict, !mp4Ready else { return .stream }
        return builtIn ? .original : .convert
    }

    /// What to try after `failed` didn't work; nil when nothing is left. `converted`: put.io's MP4 was already made
    /// for this download (it isn't asked twice).
    public static func after(failed: DownloadRoute, converted: Bool, preference: UnsupportedVideoPlayer,
                             builtInAvailable: Bool) -> DownloadRoute? {
        switch failed {
        case .stream:
            if builtInAvailable, preference == .builtIn { return .original }
            if !converted { return .convert }
            return builtInAvailable ? .original : nil
        case .convert:
            return builtInAvailable ? .original : nil
        case .original:
            return nil
        }
    }
}

/// Remembers which player worked for each file, so the next play goes straight there.
@MainActor
public final class PlaybackEngineMemory {
    private let defaults: UserDefaults
    private let key: String
    private let limit: Int
    private var entries: [String: String]

    public init(defaults: UserDefaults, key: String = "amdb.playbackEngines", limit: Int = 2000) {
        self.defaults = defaults
        self.key = key
        self.limit = limit
        entries = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    public func engine(fileID: Int64) -> PlaybackEngineKind? { entries[String(fileID)].flatMap(PlaybackEngineKind.init) }

    public func remember(_ engine: PlaybackEngineKind, fileID: Int64) {
        guard entries[String(fileID)] != engine.rawValue else { return }
        // Only files that needed the built-in player matter much; keep the list from growing without bound.
        if entries.count >= limit, let oldest = entries.keys.first { entries[oldest] = nil }
        entries[String(fileID)] = engine.rawValue
        defaults.set(entries, forKey: key)
    }

    public func forget(fileID: Int64) {
        guard entries[String(fileID)] != nil else { return }
        entries[String(fileID)] = nil
        defaults.set(entries, forKey: key)
    }
}

/// Runs the routing for one playback: asks put.io about the file (briefly), picks the first player, and the next
/// one when a player fails. The player screen does the playing; this only decides.
@MainActor
public final class PlaybackPlan {
    public struct Options: Sendable {
        public var preference: UnsupportedVideoPlayer
        /// The built-in player exists on this platform (it doesn't in the Mac app).
        public var builtInAvailable: Bool
        public var hardwareVP9: Bool
        public var hardwareAV1: Bool
        /// How long to wait for put.io's codec info before just starting with Apple's player.
        public var infoTimeout: Duration

        public init(preference: UnsupportedVideoPlayer, builtInAvailable: Bool, hardwareVP9: Bool = false,
                    hardwareAV1: Bool = false, infoTimeout: Duration = .seconds(4)) {
            self.preference = preference; self.builtInAvailable = builtInAvailable
            self.hardwareVP9 = hardwareVP9; self.hardwareAV1 = hardwareAV1; self.infoTimeout = infoTimeout
        }
    }

    public let fileID: Int64
    public private(set) var options: Options
    public private(set) var verdict: CodecVerdict = .unknown
    public private(set) var tried: Set<PlaybackEngineKind> = []
    public private(set) var converted = false
    private let memory: PlaybackEngineMemory
    private let mediaInfo: @Sendable (Int64) async -> PutioMediaInfo?
    private let needsConversion: (Int64) async -> Bool
    private var info: PutioMediaInfo?

    /// - Parameters:
    ///   - mediaInfo: put.io's codec info for the file (nil when unknown or unreachable).
    ///   - needsConversion: whether put.io says the file needs converting for Apple devices right now.
    public init(fileID: Int64, options: Options, memory: PlaybackEngineMemory,
                mediaInfo: @escaping @Sendable (Int64) async -> PutioMediaInfo?,
                needsConversion: @escaping (Int64) async -> Bool) {
        self.fileID = fileID
        self.options = options
        self.memory = memory
        self.mediaInfo = mediaInfo
        self.needsConversion = needsConversion
    }

    /// The player to start with.
    public func firstStep() async -> PlaybackStep {
        let remembered = memory.engine(fileID: fileID)
        var needsConvert = false
        if options.builtInAvailable, options.preference == .builtIn, remembered == nil {
            info = await Self.within(options.infoTimeout) { [mediaInfo, fileID] in await mediaInfo(fileID) }
            if let info {
                verdict = CodecVerdict.of(info, hardwareVP9: options.hardwareVP9, hardwareAV1: options.hardwareAV1)
                needsConvert = info.needConvert == true && info.isMp4Available != true
            }
        }
        let step = PlaybackRoute.first(remembered: remembered, needsConvert: needsConvert, verdict: verdict,
                                       preference: options.preference, builtInAvailable: options.builtInAvailable)
        if case let .play(engine) = step { tried.insert(engine) }
        return step
    }

    /// How to download the file (`DownloadRoute.first`). put.io is given longer to answer than when playing: nothing
    /// is waiting on screen, and a wrong guess costs a failed download.
    public func downloadRoute(infoTimeout: Duration = .seconds(15)) async -> DownloadRoute {
        let remembered = memory.engine(fileID: fileID)
        var mp4Ready = false
        let builtIn = options.builtInAvailable && options.preference == .builtIn
        if !(builtIn && remembered == .builtIn) {
            info = await Self.within(infoTimeout) { [mediaInfo, fileID] in await mediaInfo(fileID) }
            if let info {
                verdict = CodecVerdict.of(info, hardwareVP9: options.hardwareVP9, hardwareAV1: options.hardwareAV1)
                mp4Ready = info.isMp4Available == true
            }
        }
        return DownloadRoute.first(remembered: remembered, verdict: verdict, mp4Ready: mp4Ready,
                                   preference: options.preference, builtInAvailable: options.builtInAvailable)
    }

    /// `engine` didn't play: the next thing to try.
    public func step(afterFailureOf engine: PlaybackEngineKind) async -> PlaybackStep {
        tried.insert(engine)
        // A remembered player that stops working (the file changed, say) is forgotten.
        if memory.engine(fileID: fileID) == engine { memory.forget(fileID: fileID) }
        let needsConvert = converted ? false : await needsConversion(fileID)
        let step = PlaybackRoute.after(failed: engine, tried: tried, needsConvert: needsConvert, verdict: verdict,
                                       preference: options.preference, builtInAvailable: options.builtInAvailable)
        if case let .play(next) = step { tried.insert(next) }
        if step == .convert { converted = true }
        return step
    }

    /// `engine` is playing: remembered for next time. Apple's player is the default anyway, so it's only remembered
    /// for a file where the built-in one was tried or would have been picked (the list stays small).
    public func succeeded(_ engine: PlaybackEngineKind) {
        let routed: Bool = if case .appleCannotPlay = verdict { true } else { false }
        guard engine == .builtIn || tried.contains(.builtIn) || routed || memory.engine(fileID: fileID) != nil else { return }
        memory.remember(engine, fileID: fileID)
    }

    /// `work`'s answer, or nil after `timeout` (the work is left to finish on its own).
    static func within<T: Sendable>(_ timeout: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// How a video from a source other than put.io plays (a Jellyfin, Plex or WebDAV server, a folder): its original file
/// in Apple's player or the built-in one, or the source's HLS transcode in Apple's player (where the source has one).
public enum SourceStep: Equatable, Sendable {
    case original(PlaybackEngineKind)
    /// The source transcodes it (H.264/AAC HLS) for Apple's player.
    case hls
    /// Nothing left to try.
    case fail

    /// What to ask the source for (nil: nothing).
    public var preference: PlaybackPreference? {
        switch self {
        case .original: .original
        case .hls: .hls
        case .fail: nil
        }
    }

    /// The step a stream the source gave stands for: a transcode served in place of the original (Plex over its
    /// relay) is the `.hls` step (Apple's player), whatever was asked for.
    public func served(as kind: SourcePlayback.Kind) -> SourceStep { kind == .hls ? .hls : self }

    /// The player that plays it.
    public var engine: PlaybackEngineKind? {
        switch self {
        case let .original(engine): engine
        case .hls: .apple
        case .fail: nil
        }
    }
}

/// The routing rules for other sources' videos, from the container and codecs the source reports, or, for a plain
/// file (WebDAV, folders), its extension. No side effects.
public enum SourceRoute {
    /// Apple's player plays the original file: an MP4 / MOV with H.264 or HEVC video and audio it decodes (or none).
    /// Unknown video (none reported) counts as not playable: the built-in player is the safer guess then. Jellyfin and
    /// Plex name codecs alike ("h264", "hevc", "aac", "eac3"); Plex's DTS ("dca") and TrueHD aren't Apple's.
    public static func applePlays(container: String?, videoCodec: String?, audioCodec: String?) -> Bool {
        // Jellyfin may report ffprobe's format list for any ISO media file ("mov,mp4,m4a,3gp,3g2,mj2").
        let formats = (container ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard formats.contains(where: appleContainers.contains) else { return false }
        guard let video = videoCodec?.lowercased(), appleVideo.contains(video) else { return false }
        guard let audio = audioCodec?.lowercased() else { return true }
        return appleAudio.contains(audio)
    }

    /// The same, for any source's entry; false for put.io's (no source: put.io routes its own way). A Jellyfin or Plex
    /// entry goes by its codecs; a WebDAV or folder file (no codec info) by its extension: mp4, m4v and mov are worth
    /// Apple's player first, anything else isn't.
    public static func applePlays(_ source: EntrySource?) -> Bool {
        guard let source else { return false }
        let info = source.mediaInfo
        switch source {
        case .jellyfin, .plex:
            return applePlays(container: info.container, videoCodec: info.videoCodec, audioCodec: info.audioCodec)
        case .webdav, .folder:
            return info.container.map { appleContainers.contains($0.lowercased()) } ?? false
        }
    }

    /// The first thing to try: the original in Apple's player when it plays it; else the original in the built-in
    /// player (always, for a source that can't transcode); else (the Mac app has no built-in player, or Settings
    /// prefers converting) the source's transcode, or nothing for a source without one.
    /// `appleNeedsCredentials`: the file needs a sign-in Apple's player can't be given (`MediaSource.applePlayerNeedsCredentials`),
    /// so where there is a built-in player it goes there first (the Mac app, with no built-in player, still tries Apple's).
    public static func first(applePlays: Bool, canTranscode: Bool = true, preference: UnsupportedVideoPlayer,
                             builtInAvailable: Bool, appleNeedsCredentials: Bool = false) -> SourceStep {
        if applePlays, appleNeedsCredentials, builtInAvailable { return .original(.builtIn) }
        if applePlays { return .original(.apple) }
        if builtInAvailable, preference == .builtIn || !canTranscode { return .original(.builtIn) }
        return canTranscode ? .hls : .fail
    }

    /// `failed` didn't play. A source that transcodes: the original file once more as its transcode, then nothing. One
    /// that can't (WebDAV, folders): Apple's player failing goes to the built-in one where there is one, and that
    /// failing is the end (never a `.hls` retry, which would only get the same file back).
    public static func after(failed: SourceStep, canTranscode: Bool = true, builtInAvailable: Bool = true) -> SourceStep {
        guard canTranscode else {
            return failed == .original(.apple) && builtInAvailable ? .original(.builtIn) : .fail
        }
        if case .original = failed { return .hls }
        return .fail
    }

    /// What the player says once nothing's left to try: on the Mac (no built-in player) a file Apple's player can't
    /// play from a source that can't transcode it is played elsewhere instead.
    /// `formatIsApples`: the file is in a container Apple's player plays (mp4, m4v, mov), so its failing isn't about the
    /// format (the Mac message would be wrong): the server or the file is the likelier cause.
    public static func failureMessage(canTranscode: Bool, builtInAvailable: Bool, formatIsApples: Bool = false) -> String {
        if !canTranscode, !builtInAvailable {
            return formatIsApples ? "This video couldn't be played. Check that its server or folder is reachable." : macMessage
        }
        return canTranscode ? "This video couldn't be played. Try again in a moment." : "This video couldn't be played."
    }

    public static let macMessage = "This video can't play on the Mac. Try it on iPhone, iPad or Apple TV."

    static let appleContainers: Set<String> = ["mp4", "m4v", "mov"]
    static let appleVideo: Set<String> = ["h264", "avc", "avc1", "hevc", "h265", "hvc1"]
    static let appleAudio: Set<String> = ["aac", "ac3", "eac3", "mp3", "alac", "flac"]
}

import AMDBCore
import Foundation

/// Why a download stopped, in the words people see. Never a raw system error.
public enum DownloadProblem: Codable, Equatable, Sendable {
    case noSpace, goneFromPutio, other

    public var message: String {
        switch self {
        case .noSpace: "Not enough space on this device"
        case .goneFromPutio: "This file is no longer in put.io"
        case .other: "Couldn't download. Tap to try again."
        }
    }
}

/// Where a download is.
public enum DownloadPhase: Codable, Equatable, Sendable {
    case waiting, preparing
    case downloading(progress: Double)
    case paused
    case waitingForConnection
    /// put.io is making an MP4 (Mac).
    case converting
    case done
    /// The files were deleted outside the app.
    case removed
    case failed(DownloadProblem)

    public var label: String {
        switch self {
        case .waiting: "Waiting"
        case .preparing: "Preparing…"
        case .downloading: "Downloading"
        case .paused: "Paused"
        case .waitingForConnection: "Waiting for a connection"
        case .converting: "Converting for Mac…"
        case .done: "Available offline"
        case .removed: "Removed from this device"
        case let .failed(problem): problem.message
        }
    }

    /// `label`, except that put.io's conversion only says "for Mac" on the Mac (on iPhone and iPad it happens with
    /// "Convert with put.io" in Settings).
    public func label(onMac: Bool) -> String {
        if self == .converting, !onMac { return "Converting with put.io…" }
        return label
    }
}

/// What an error from a download means for the queue.
public enum DownloadFailure: Equatable, Sendable {
    /// Pause or cancel (not a failure): do not report it as one.
    case cancelled
    /// No connection: wait (`DownloadPhase.waitingForConnection`), and `DownloadQueue.connectionChanged(online:)` when it returns.
    case connectionLost
    case problem(DownloadProblem)
}

public enum DownloadProblemMapper {
    private static let lostCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorDataNotAllowed,
        NSURLErrorInternationalRoamingOff, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
    ]

    public static func failure(for error: Error) -> DownloadFailure {
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            if ns.code == NSURLErrorCancelled { return .cancelled }
            if lostCodes.contains(ns.code) { return .connectionLost }
        }
        if isNoSpace(ns) { return .problem(.noSpace) }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            if isNoSpace(underlying) { return .problem(.noSpace) }
            if underlying.domain == NSURLErrorDomain, lostCodes.contains(underlying.code) { return .connectionLost }
        }
        if let app = error as? AppError {
            switch app {
            // HTTPClient turns URLErrors for a lost connection into .offline and a timeout into .timeout.
            case .offline, .timeout: return .connectionLost
            // put.io has no link for a file it no longer has (404/410), or answers with something that isn't one.
            case let .http(service, status) where service == "putio" && (status == 404 || status == 410):
                return .problem(.goneFromPutio)
            case let .decoding(service, detail) where service == "putio" && detail == "bad url":
                return .problem(.goneFromPutio)
            default: return .problem(.other)
            }
        }
        return .problem(.other)
    }

    private static func isNoSpace(_ ns: NSError) -> Bool {
        (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && (ns.code == Int(ENOSPC) || ns.code == Int(EDQUOT)))
            // Apple's stream downloads: AVError.diskFull.
            || (ns.domain == "AVFoundationErrorDomain" && ns.code == -11807)
    }
}

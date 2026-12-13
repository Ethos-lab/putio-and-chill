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
}

public enum DownloadProblemMapper {
    /// nil means the connection was lost: wait for it (`DownloadPhase.waitingForConnection`) instead of failing.
    public static func problem(for error: Error) -> DownloadProblem? {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                 NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
                return nil
            default: break
            }
        }
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return .noSpace }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) || ns.code == Int(EDQUOT) { return .noSpace }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error, let inner = problem(forNested: underlying) {
            return inner
        }
        if let app = error as? AppError {
            switch app {
            case .timeout: return nil
            // put.io has no link for a file it no longer has (404), or answers with something that isn't one.
            case let .http(service, status) where service == "putio" && (status == 404 || status == 410): return .goneFromPutio
            case let .decoding(service, detail) where service == "putio" && detail == "bad url": return .goneFromPutio
            default: return .other
            }
        }
        return .other
    }

    /// An underlying error only counts when it is itself a space problem.
    private static func problem(forNested error: Error) -> DownloadProblem? {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return .noSpace }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) || ns.code == Int(EDQUOT) { return .noSpace }
        return nil
    }
}

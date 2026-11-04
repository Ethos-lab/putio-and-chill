import Foundation

/// A typed server address (Jellyfin, WebDAV): `normalize` turns it into a URL; plain `http://` only on the home network.
public enum ServerAddress {
    public enum Problem: Error, Equatable {
        case invalid
        case insecureRemote
    }

    /// No scheme gets `http://` on the home network and `https://` elsewhere; plain `http://` is only allowed on the
    /// home network. Port and path are kept (trailing slashes dropped); query and fragment are dropped.
    public static func normalize(_ input: String) throws(Problem) -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .invalid }
        if !text.contains("://") {
            guard let host = URLComponents(string: "x://" + text)?.host, !host.isEmpty else { throw .invalid }
            text = (isLocal(host: host) ? "http://" : "https://") + text
        }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty else {
            throw .invalid
        }
        if scheme == "http", !isLocal(host: host) { throw .insecureRemote }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url else { throw .invalid }
        return url
    }

    /// Home-network hosts: localhost, `*.local`, a single-label name (a NAS's `nas`, resolved by the router's DNS: no
    /// public name has no dot), loopback, private and link-local addresses.
    public static func isLocal(host rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host == "localhost" || host.hasSuffix(".local") { return true }
        if !host.isEmpty, !host.contains("."), !host.contains(":"), !host.allSatisfy(\.isNumber) { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        if octets.count == 4, host.split(separator: ".").count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
            switch (octets[0], octets[1]) {
            case (127, _), (10, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            default: return false
            }
        }
        if host.contains(":") {
            if host == "::1" { return true }
            let first = host.split(separator: ":", omittingEmptySubsequences: true).first.flatMap { Int($0, radix: 16) } ?? -1
            guard first >= 0 else { return false }
            return (first & 0xffc0) == 0xfe80 || (first & 0xfe00) == 0xfc00
        }
        return false
    }
}

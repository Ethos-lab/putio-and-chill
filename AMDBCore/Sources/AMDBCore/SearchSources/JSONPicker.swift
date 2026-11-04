import Foundation

/// One result in a JSON answer, with the item it came from (`parent.` reaches it).
public struct JSONItem: @unchecked Sendable {
    public let value: Any
    public let parent: Box?

    public final class Box: @unchecked Sendable {
        public let item: JSONItem
        init(_ item: JSONItem) { self.item = item }
    }

    init(_ value: Any, parent: JSONItem?) {
        self.value = value
        self.parent = parent.map(Box.init)
    }
}

/// Paths over decoded JSON: `data.movies[].torrents[]` steps into keys and flattens lists; `name[0]` takes an element;
/// `parent.title` reads the enclosing item.
public enum JSONPicker {
    /// The results at `path`. Without a path, the answer itself is the list (or the one result).
    public static func items(_ root: Any, path: String?) -> [JSONItem] {
        let top = JSONItem(root, parent: nil)
        guard let path, !path.isEmpty else {
            if let list = root as? [Any] { return list.map { JSONItem($0, parent: top) } }
            return [top]
        }
        var current = [top]
        for segment in path.split(separator: ".").map(String.init) {
            let flatten = segment.hasSuffix("[]")
            let key = flatten ? String(segment.dropLast(2)) : segment
            current = current.flatMap { item -> [JSONItem] in
                guard let value = key.isEmpty ? item.value : child(item.value, key) else { return [] }
                if flatten {
                    guard let list = value as? [Any] else { return [] }
                    return list.map { JSONItem($0, parent: item) }
                }
                return [JSONItem(value, parent: item.parent?.item)]
            }
        }
        return current
    }

    /// The value at `path`, from `item`.
    public static func value(_ item: JSONItem, _ path: String) -> Any? {
        var current: JSONItem? = item
        var value: Any? = item.value
        for segment in path.split(separator: ".").map(String.init) {
            if segment == "parent" {
                current = current?.parent?.item
                value = current?.value
                continue
            }
            guard let found = value else { return nil }
            value = child(found, segment)
            current = value.map { JSONItem($0, parent: current) }
        }
        return value is NSNull ? nil : value
    }

    public static func string(_ item: JSONItem, _ path: String) -> String? {
        switch value(item, path) {
        case let text as String: text
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): number.boolValue ? "true" : "false"
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    public static func int64(_ item: JSONItem, _ path: String) -> Int64? {
        switch value(item, path) {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): nil
        case let number as NSNumber: number.int64Value
        case let text as String: Int64(text.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    /// `key`, `key[2]` or `[2]`.
    private static func child(_ value: Any, _ segment: String) -> Any? {
        var key = segment
        var index: Int?
        if key.hasSuffix("]"), let open = key.lastIndex(of: "[") {
            index = Int(key[key.index(after: open)..<key.index(before: key.endIndex)])
            key = String(key[..<open])
        }
        var found: Any? = value
        if !key.isEmpty { found = (value as? [String: Any])?[key] }
        if let index {
            guard let list = found as? [Any], list.indices.contains(index) else { return nil }
            found = list[index]
        }
        return found is NSNull ? nil : found
    }
}

import Foundation

/// A stored list that drops the items it can't read instead of failing whole: one folder or rule written by a
/// newer build, or damaged, never costs the user every preference. A missing list reads as empty.
@propertyWrapper
public struct Lossy<Element: Codable & Sendable & Hashable>: Codable, Sendable, Hashable {
    public var wrappedValue: [Element]

    public init(wrappedValue: [Element] = []) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else {
                // A failed decode doesn't move on: skip the item.
                _ = try container.decode(Skipped.self)
            }
        }
        wrappedValue = elements
    }

    public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }

    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

extension KeyedDecodingContainer {
    /// A `Lossy` list whose key is missing is empty.
    public func decode<Element>(_ type: Lossy<Element>.Type, forKey key: Key) throws -> Lossy<Element> {
        try decodeIfPresent(type, forKey: key) ?? Lossy()
    }
}

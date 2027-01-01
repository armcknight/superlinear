import Foundation

/// An enum decoded from JSON that another system writes, such as `gh` or
/// Linear, which can add values after this build. Such an enum has no
/// `unknown` case: a value this build does not know is nil, so a property of
/// such a type is optional, and a switch over it gives nil its own answer.
///
/// `KeyedDecodingContainer.decodeIfPresent` below is what a synthesized
/// `Decodable` calls for an optional property, so a struct that holds one as
/// `T?` decodes an unknown value as nil without an `init(from:)` of its own.
/// A non-optional property still throws on one: keep those to JSON that
/// superlinear writes itself.
protocol ExternalEnum: RawRepresentable, Codable, Sendable where RawValue == String {}

extension ExternalEnum {
    /// The value for `text`; nil for nil, and for a value this build does
    /// not know.
    static func parse(_ text: String?) -> Self? {
        text.flatMap(Self.init(rawValue:))
    }
}

extension KeyedDecodingContainer {
    /// The value at `key`; nil when it is absent or null, and when it is a
    /// value this build does not know.
    func decodeIfPresent<T: ExternalEnum>(_ type: T.Type, forKey key: Key) throws -> T? {
        T.parse(try decodeIfPresent(String.self, forKey: key))
    }
}

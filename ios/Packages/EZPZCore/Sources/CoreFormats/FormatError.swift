/// A file the app cannot read (Android's `FormatException`). The message is written for the person who chose the file ("This .LPS file
/// contains no readable points."), so a screen can show it as it is.
public struct FormatError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var description: String { message }
}

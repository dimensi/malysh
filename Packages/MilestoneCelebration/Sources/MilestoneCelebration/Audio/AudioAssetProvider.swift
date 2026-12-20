import Foundation

public struct AudioAssetProvider: Sendable {
    private let resolve: @Sendable (String) -> URL?

    public init(resolve: @escaping @Sendable (String) -> URL?) {
        self.resolve = resolve
    }

    public init(directory: URL) {
        self.init { directory.appendingPathComponent($0).appendingPathExtension("wav") }
    }

    public func url(for name: String) -> URL? {
        resolve(name)
    }
}

import CoreGraphics

/// Photos supplied by the presenting app for a single birthday celebration.
public struct CelebrationPhotos {
    public let first: CGImage?
    public let last: CGImage?
    public let newborn: CGImage?
    /// Month numbers in the range 1...12.
    public let months: [Int: CGImage]
    public let finale: String

    public init(first: CGImage?, last: CGImage?, newborn: CGImage?, months: [Int: CGImage], finale: String) {
        self.first = first
        self.last = last
        self.newborn = newborn
        self.months = months
        self.finale = finale
    }

    var hasImages: Bool {
        first != nil || last != nil || newborn != nil || (1 ... 12).contains { months[$0] != nil }
    }
}

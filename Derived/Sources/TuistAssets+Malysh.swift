// swiftlint:disable:this file_name
// swiftlint:disable all
// swift-format-ignore-file
// swiftformat:disable all
// Generated using tuist — https://github.com/tuist/tuist



#if os(macOS)
#if hasFeature(InternalImportsByDefault)
public import AppKit
#else
import AppKit
#endif
#else
#if hasFeature(InternalImportsByDefault)
public import UIKit
#else
import UIKit
#endif
#endif

#if canImport(SwiftUI)
#if hasFeature(InternalImportsByDefault)
public import SwiftUI
#else
import SwiftUI
#endif
#endif

// MARK: - Asset Catalogs

public enum MalyshAsset: Sendable {
  public enum Assets {
  public static let accentColor = MalyshColors(name: "AccentColor")
    public static let activityBrandMark = MalyshImages(name: "ActivityBrandMark")
    public static let activityFeeding = MalyshColors(name: "ActivityFeeding")
    public static let activityFeedingLockScreen = MalyshColors(name: "ActivityFeedingLockScreen")
    public static let babyBear = MalyshImages(name: "BabyBear")
    public static let brandMark = MalyshImages(name: "BrandMark")
    public static let diaper = MalyshColors(name: "Diaper")
    public static let feeding = MalyshColors(name: "Feeding")
    public static let feedingReminderSnooze = MalyshImages(name: "FeedingReminderSnooze")
    public static let health = MalyshColors(name: "Health")
    public static let healthFamily = MalyshImages(name: "HealthFamily")
    public static let onAccent = MalyshColors(name: "OnAccent")
    public static let proDiary = MalyshImages(name: "ProDiary")
    public static let proSchedule = MalyshImages(name: "ProSchedule")
    public static let sharingThumbnail = MalyshImages(name: "SharingThumbnail")
    public static let sleep = MalyshColors(name: "Sleep")
    public static let stoolConsistencyFirm = MalyshImages(name: "StoolConsistency-firm")
    public static let stoolConsistencyHardDry = MalyshImages(name: "StoolConsistency-hardDry")
    public static let stoolConsistencyLoose = MalyshImages(name: "StoolConsistency-loose")
    public static let stoolConsistencyMushy = MalyshImages(name: "StoolConsistency-mushy")
    public static let stoolConsistencySoft = MalyshImages(name: "StoolConsistency-soft")
    public static let stoolConsistencyWatery = MalyshImages(name: "StoolConsistency-watery")
    public static let stoolSampleBlack = MalyshColors(name: "StoolSample-black")
    public static let stoolSampleBrown = MalyshColors(name: "StoolSample-brown")
    public static let stoolSampleDarkGreen = MalyshColors(name: "StoolSample-darkGreen")
    public static let stoolSampleGray = MalyshColors(name: "StoolSample-gray")
    public static let stoolSampleGreen = MalyshColors(name: "StoolSample-green")
    public static let stoolSampleMustard = MalyshColors(name: "StoolSample-mustard")
    public static let stoolSamplePale = MalyshColors(name: "StoolSample-pale")
    public static let stoolSampleRed = MalyshColors(name: "StoolSample-red")
    public static let stoolSampleYellow = MalyshColors(name: "StoolSample-yellow")
    public static let widgetDiaperArt = MalyshImages(name: "WidgetDiaperArt")
    public static let widgetFeedingArt = MalyshImages(name: "WidgetFeedingArt")
    public static let widgetSleepArt = MalyshImages(name: "WidgetSleepArt")
  }
  public enum HoldingGuide {
  public static let holdingGuideChestToChestBentLegs = MalyshImages(name: "HoldingGuide-chest-to-chest-bent-legs")
    public static let holdingGuideCradle = MalyshImages(name: "HoldingGuide-cradle")
    public static let holdingGuideForearm = MalyshImages(name: "HoldingGuide-forearm")
    public static let holdingGuideHip = MalyshImages(name: "HoldingGuide-hip")
    public static let holdingGuideOutward = MalyshImages(name: "HoldingGuide-outward")
    public static let holdingGuideShoulder = MalyshImages(name: "HoldingGuide-shoulder")
  }
}

// MARK: - Implementation Details

public final class MalyshColors: Sendable {
  public let name: String

  #if os(macOS)
  public typealias Color = NSColor
  #elseif os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
  public typealias Color = UIColor
  #endif

  @available(iOS 11.0, tvOS 11.0, watchOS 4.0, macOS 10.13, visionOS 1.0, *)
  public var color: Color {
    guard let color = Color(asset: self) else {
      fatalError("Unable to load color asset named \(name).")
    }
    return color
  }

  #if canImport(SwiftUI)
  @available(iOS 13.0, tvOS 13.0, watchOS 6.0, macOS 10.15, visionOS 1.0, *)
  public var swiftUIColor: SwiftUI.Color {
      return SwiftUI.Color(asset: self)
  }
  #endif

  fileprivate init(name: String) {
    self.name = name
  }
}

public extension MalyshColors.Color {
  @available(iOS 11.0, tvOS 11.0, watchOS 4.0, macOS 10.13, visionOS 1.0, *)
  convenience init?(asset: MalyshColors) {
    let bundle = Bundle.module
    #if os(iOS) || os(tvOS) || os(visionOS)
    self.init(named: asset.name, in: bundle, compatibleWith: nil)
    #elseif os(macOS)
    self.init(named: NSColor.Name(asset.name), bundle: bundle)
    #elseif os(watchOS)
    self.init(named: asset.name)
    #endif
  }
}

#if canImport(SwiftUI)
@available(iOS 13.0, tvOS 13.0, watchOS 6.0, macOS 10.15, visionOS 1.0, *)
public extension SwiftUI.Color {
  init(asset: MalyshColors) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle)
  }
}
#endif

public struct MalyshImages: Sendable {
  public let name: String

  #if os(macOS)
  public typealias Image = NSImage
  #elseif os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
  public typealias Image = UIImage
  #endif

  public var image: Image {
    let bundle = Bundle.module
    #if os(iOS) || os(tvOS) || os(visionOS)
    let image = Image(named: name, in: bundle, compatibleWith: nil)
    #elseif os(macOS)
    let image = bundle.image(forResource: NSImage.Name(name))
    #elseif os(watchOS)
    let image = Image(named: name)
    #endif
    guard let result = image else {
      fatalError("Unable to load image asset named \(name).")
    }
    return result
  }

  #if canImport(SwiftUI)
  @available(iOS 13.0, tvOS 13.0, watchOS 6.0, macOS 10.15, visionOS 1.0, *)
  public var swiftUIImage: SwiftUI.Image {
    SwiftUI.Image(asset: self)
  }
  #endif
}

#if canImport(SwiftUI)
@available(iOS 13.0, tvOS 13.0, watchOS 6.0, macOS 10.15, visionOS 1.0, *)
public extension SwiftUI.Image {
  init(asset: MalyshImages) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle)
  }

  init(asset: MalyshImages, label: Text) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle, label: label)
  }

  init(decorative asset: MalyshImages) {
    let bundle = Bundle.module
    self.init(decorative: asset.name, bundle: bundle)
  }
}
#endif

// swiftformat:enable all
// swiftlint:enable all

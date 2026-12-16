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

public enum MalyshWatchWidgetsAsset: Sendable {
  public static let accentColor = MalyshWatchWidgetsColors(name: "AccentColor")
  public static let activityBrandMark = MalyshWatchWidgetsImages(name: "ActivityBrandMark")
  public static let activityFeeding = MalyshWatchWidgetsColors(name: "ActivityFeeding")
  public static let activityFeedingLockScreen = MalyshWatchWidgetsColors(name: "ActivityFeedingLockScreen")
  public static let babyBear = MalyshWatchWidgetsImages(name: "BabyBear")
  public static let brandMark = MalyshWatchWidgetsImages(name: "BrandMark")
  public static let diaper = MalyshWatchWidgetsColors(name: "Diaper")
  public static let feeding = MalyshWatchWidgetsColors(name: "Feeding")
  public static let feedingReminderSnooze = MalyshWatchWidgetsImages(name: "FeedingReminderSnooze")
  public static let health = MalyshWatchWidgetsColors(name: "Health")
  public static let healthFamily = MalyshWatchWidgetsImages(name: "HealthFamily")
  public static let onAccent = MalyshWatchWidgetsColors(name: "OnAccent")
  public static let proDiary = MalyshWatchWidgetsImages(name: "ProDiary")
  public static let proSchedule = MalyshWatchWidgetsImages(name: "ProSchedule")
  public static let sharingThumbnail = MalyshWatchWidgetsImages(name: "SharingThumbnail")
  public static let sleep = MalyshWatchWidgetsColors(name: "Sleep")
  public static let stoolConsistencyFirm = MalyshWatchWidgetsImages(name: "StoolConsistency-firm")
  public static let stoolConsistencyHardDry = MalyshWatchWidgetsImages(name: "StoolConsistency-hardDry")
  public static let stoolConsistencyLoose = MalyshWatchWidgetsImages(name: "StoolConsistency-loose")
  public static let stoolConsistencyMushy = MalyshWatchWidgetsImages(name: "StoolConsistency-mushy")
  public static let stoolConsistencySoft = MalyshWatchWidgetsImages(name: "StoolConsistency-soft")
  public static let stoolConsistencyWatery = MalyshWatchWidgetsImages(name: "StoolConsistency-watery")
  public static let stoolSampleBlack = MalyshWatchWidgetsColors(name: "StoolSample-black")
  public static let stoolSampleBrown = MalyshWatchWidgetsColors(name: "StoolSample-brown")
  public static let stoolSampleDarkGreen = MalyshWatchWidgetsColors(name: "StoolSample-darkGreen")
  public static let stoolSampleGray = MalyshWatchWidgetsColors(name: "StoolSample-gray")
  public static let stoolSampleGreen = MalyshWatchWidgetsColors(name: "StoolSample-green")
  public static let stoolSampleMustard = MalyshWatchWidgetsColors(name: "StoolSample-mustard")
  public static let stoolSamplePale = MalyshWatchWidgetsColors(name: "StoolSample-pale")
  public static let stoolSampleRed = MalyshWatchWidgetsColors(name: "StoolSample-red")
  public static let stoolSampleYellow = MalyshWatchWidgetsColors(name: "StoolSample-yellow")
  public static let widgetDiaperArt = MalyshWatchWidgetsImages(name: "WidgetDiaperArt")
  public static let widgetFeedingArt = MalyshWatchWidgetsImages(name: "WidgetFeedingArt")
  public static let widgetSleepArt = MalyshWatchWidgetsImages(name: "WidgetSleepArt")
}

// MARK: - Implementation Details

public final class MalyshWatchWidgetsColors: Sendable {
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

public extension MalyshWatchWidgetsColors.Color {
  @available(iOS 11.0, tvOS 11.0, watchOS 4.0, macOS 10.13, visionOS 1.0, *)
  convenience init?(asset: MalyshWatchWidgetsColors) {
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
  init(asset: MalyshWatchWidgetsColors) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle)
  }
}
#endif

public struct MalyshWatchWidgetsImages: Sendable {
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
  init(asset: MalyshWatchWidgetsImages) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle)
  }

  init(asset: MalyshWatchWidgetsImages, label: Text) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle, label: label)
  }

  init(decorative asset: MalyshWatchWidgetsImages) {
    let bundle = Bundle.module
    self.init(decorative: asset.name, bundle: bundle)
  }
}
#endif

// swiftformat:enable all
// swiftlint:enable all

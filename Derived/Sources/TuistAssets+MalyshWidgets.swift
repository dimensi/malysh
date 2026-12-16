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

public enum MalyshWidgetsAsset: Sendable {
  public enum Assets {
  public static let accentColor = MalyshWidgetsColors(name: "AccentColor")
    public static let activityBrandMark = MalyshWidgetsImages(name: "ActivityBrandMark")
    public static let activityFeeding = MalyshWidgetsColors(name: "ActivityFeeding")
    public static let activityFeedingLockScreen = MalyshWidgetsColors(name: "ActivityFeedingLockScreen")
    public static let babyBear = MalyshWidgetsImages(name: "BabyBear")
    public static let brandMark = MalyshWidgetsImages(name: "BrandMark")
    public static let diaper = MalyshWidgetsColors(name: "Diaper")
    public static let feeding = MalyshWidgetsColors(name: "Feeding")
    public static let feedingReminderSnooze = MalyshWidgetsImages(name: "FeedingReminderSnooze")
    public static let health = MalyshWidgetsColors(name: "Health")
    public static let healthFamily = MalyshWidgetsImages(name: "HealthFamily")
    public static let onAccent = MalyshWidgetsColors(name: "OnAccent")
    public static let proDiary = MalyshWidgetsImages(name: "ProDiary")
    public static let proSchedule = MalyshWidgetsImages(name: "ProSchedule")
    public static let sharingThumbnail = MalyshWidgetsImages(name: "SharingThumbnail")
    public static let sleep = MalyshWidgetsColors(name: "Sleep")
    public static let stoolConsistencyFirm = MalyshWidgetsImages(name: "StoolConsistency-firm")
    public static let stoolConsistencyHardDry = MalyshWidgetsImages(name: "StoolConsistency-hardDry")
    public static let stoolConsistencyLoose = MalyshWidgetsImages(name: "StoolConsistency-loose")
    public static let stoolConsistencyMushy = MalyshWidgetsImages(name: "StoolConsistency-mushy")
    public static let stoolConsistencySoft = MalyshWidgetsImages(name: "StoolConsistency-soft")
    public static let stoolConsistencyWatery = MalyshWidgetsImages(name: "StoolConsistency-watery")
    public static let stoolSampleBlack = MalyshWidgetsColors(name: "StoolSample-black")
    public static let stoolSampleBrown = MalyshWidgetsColors(name: "StoolSample-brown")
    public static let stoolSampleDarkGreen = MalyshWidgetsColors(name: "StoolSample-darkGreen")
    public static let stoolSampleGray = MalyshWidgetsColors(name: "StoolSample-gray")
    public static let stoolSampleGreen = MalyshWidgetsColors(name: "StoolSample-green")
    public static let stoolSampleMustard = MalyshWidgetsColors(name: "StoolSample-mustard")
    public static let stoolSamplePale = MalyshWidgetsColors(name: "StoolSample-pale")
    public static let stoolSampleRed = MalyshWidgetsColors(name: "StoolSample-red")
    public static let stoolSampleYellow = MalyshWidgetsColors(name: "StoolSample-yellow")
    public static let widgetDiaperArt = MalyshWidgetsImages(name: "WidgetDiaperArt")
    public static let widgetFeedingArt = MalyshWidgetsImages(name: "WidgetFeedingArt")
    public static let widgetSleepArt = MalyshWidgetsImages(name: "WidgetSleepArt")
  }
  public enum MalyshScenes {
  public static let sceneBottle = MalyshWidgetsImages(name: "SceneBottle")
    public static let sceneBottleMini = MalyshWidgetsImages(name: "SceneBottleMini")
    public static let sceneCloudBack = MalyshWidgetsImages(name: "SceneCloudBack")
    public static let sceneCloudFront = MalyshWidgetsImages(name: "SceneCloudFront")
    public static let sceneDiaper = MalyshWidgetsImages(name: "SceneDiaper")
    public static let sceneDrop = MalyshWidgetsImages(name: "SceneDrop")
    public static let sceneHeart = MalyshWidgetsImages(name: "SceneHeart")
    public static let sceneMoon = MalyshWidgetsImages(name: "SceneMoon")
    public static let sceneMoonMini = MalyshWidgetsImages(name: "SceneMoonMini")
    public static let sceneStars = MalyshWidgetsImages(name: "SceneStars")
    public static let sceneStool = MalyshWidgetsImages(name: "SceneStool")
    public static let sceneSun = MalyshWidgetsImages(name: "SceneSun")
  }
}

// MARK: - Implementation Details

public final class MalyshWidgetsColors: Sendable {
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

public extension MalyshWidgetsColors.Color {
  @available(iOS 11.0, tvOS 11.0, watchOS 4.0, macOS 10.13, visionOS 1.0, *)
  convenience init?(asset: MalyshWidgetsColors) {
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
  init(asset: MalyshWidgetsColors) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle)
  }
}
#endif

public struct MalyshWidgetsImages: Sendable {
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
  init(asset: MalyshWidgetsImages) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle)
  }

  init(asset: MalyshWidgetsImages, label: Text) {
    let bundle = Bundle.module
    self.init(asset.name, bundle: bundle, label: label)
  }

  init(decorative asset: MalyshWidgetsImages) {
    let bundle = Bundle.module
    self.init(decorative: asset.name, bundle: bundle)
  }
}
#endif

// swiftformat:enable all
// swiftlint:enable all

import ProjectDescription

let minimumIOS = "27.0"
let minimumWatchOS = "26.0"

let watchPlist: [String: Plist.Value] = [
    "CFBundleDisplayName": "$(INFOPLIST_KEY_CFBundleDisplayName)",
    "CFBundleDevelopmentRegion": "ru",
    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
    "MalyshAppGroup": "$(MALYSH_APP_GROUP)",
    "MalyshWidgetURLScheme": "$(MALYSH_WIDGET_URL_SCHEME)",
]
let watchResources: ResourceFileElements = [
    "Resources/Assets.xcassets", "Resources/PrivacyInfo.xcprivacy",
    "Resources/Localizable.xcstrings", "Resources/WatchWidgetInfoPlist/InfoPlist.xcstrings",
]

let devDisplayNameScript = """
set -euo pipefail
if [ "${CONFIGURATION}" = "Dev" ]; then
    root="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}"
    count=0
    for strings in "$root"/*.lproj/InfoPlist.strings; do
        [ -f "$strings" ] || continue
        tmp="$(mktemp)"
        if ! plutil -convert xml1 -o "$tmp" "$strings"; then
            rm -f "$tmp"
            echo "error: Could not decode $strings" >&2
            exit 1
        fi
        value="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayNameDev' "$tmp" 2>/dev/null || true)"
        if [ -z "$value" ]; then
            rm -f "$tmp"
            echo "error: Missing CFBundleDisplayNameDev in $strings" >&2
            exit 1
        fi
        if ! /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $value" "$tmp"; then
            rm -f "$tmp"
            echo "error: Could not set CFBundleDisplayName in $strings" >&2
            exit 1
        fi
        if ! plutil -convert binary1 -o "$strings" "$tmp"; then
            rm -f "$tmp"
            echo "error: Could not write $strings" >&2
            exit 1
        fi
        rm -f "$tmp"
        count=$((count + 1))
    done
    if [ "$count" -eq 0 ]; then
        echo "error: No localized InfoPlist.strings found in $root" >&2
        exit 1
    fi
fi
"""

let settings: Settings = .settings(base: [
    "SWIFT_VERSION": "6.0", "SWIFT_STRICT_CONCURRENCY": "complete",
    "DEVELOPMENT_TEAM": "YBBAN7R28K", "CODE_SIGN_STYLE": "Automatic",
    "DEVELOPMENT_LANGUAGE": "ru",
    "SWIFT_EMIT_LOC_STRINGS": "YES",
    "LOCALIZATION_PREFERS_STRING_CATALOGS": "YES",
    "APS_ENVIRONMENT": "development",
    "IPHONEOS_DEPLOYMENT_TARGET": .string(minimumIOS),
    "MARKETING_VERSION": "1.0.0", "CURRENT_PROJECT_VERSION": "1",
    "MALYSH_APP_GROUP": "group.dev.dimensi.malysh",
    "MALYSH_CLOUDKIT_CONTAINER": "iCloud.dev.dimensi.malysh",
    "MALYSH_WIDGET_URL_SCHEME": "malysh",
    "MALYSH_PARTNER_RELAY_URL": "",
    "MALYSH_PARTNER_RELAY_ENVIRONMENT": "",
    "MALYSH_HEALTH_SYNC_ENVIRONMENT": "",
    "MALYSH_HEALTH_SYNC_URL": "",
], configurations: [
    .debug(name: "Debug", settings: ["CLOUDKIT_ENVIRONMENT": "Development"]),
    .debug(name: "Dev", settings: [
        "CLOUDKIT_ENVIRONMENT": "Development",
        "MALYSH_PARTNER_RELAY_ENVIRONMENT": "sandbox",
        "MALYSH_HEALTH_SYNC_ENVIRONMENT": "sandbox",
        "MALYSH_HEALTH_SYNC_URL": "https://functions.yandexcloud.net/d4e4pesmaf6ma8kh1oct",
        "MALYSH_APP_GROUP": "group.dev.dimensi.malysh.dev",
        "MALYSH_CLOUDKIT_CONTAINER": "iCloud.dev.dimensi.malysh.dev",
        "MALYSH_WIDGET_URL_SCHEME": "malysh-dev",
    ]),
    .release(name: "Release", settings: [
        "CLOUDKIT_ENVIRONMENT": "Production",
        "MALYSH_PARTNER_RELAY_ENVIRONMENT": "production",
        "MALYSH_HEALTH_SYNC_ENVIRONMENT": "production",
    ]),
])
let packages: [Package] = [.local(path: "Packages/MilestoneCelebration")]
let project = Project(
    name: "Malysh",
    options: .options(defaultKnownRegions: ["ru", "kk-Cyrl", "en-US"], developmentRegion: "ru"),
    packages: packages, settings: settings, targets: [
        .target(name: "Malysh", destinations: [.iPhone], product: .app,
                bundleId: "dev.dimensi.malysh", deploymentTargets: .iOS(minimumIOS),
                infoPlist: .extendingDefault(with: [
                    "NSCameraUsageDescription": "Сканировать медицинские документы и фотографировать малыша для дневника.",
                    "NSCalendarsFullAccessUsageDescription": "Выбрать существующее событие календаря для связи с визитом в разделе «Здоровье».",
                    "NSPhotoLibraryAddUsageDescription": "Сохранять фото и видео в «Фото» на этом iPhone.",
                    "CFBundleDisplayName": "$(INFOPLIST_KEY_CFBundleDisplayName)", "CFBundleDevelopmentRegion": "ru",
                    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                    "UILaunchScreen": [:], "UIBackgroundModes": ["remote-notification"],
                    "CKSharingSupported": true,
                    "NSSupportsLiveActivities": true,
                    "MalyshPartnerRelayURL": "$(MALYSH_PARTNER_RELAY_URL)",
                    "MalyshPartnerRelayEnvironment": "$(MALYSH_PARTNER_RELAY_ENVIRONMENT)",
                    "MalyshHealthSyncEnvironment": "$(MALYSH_HEALTH_SYNC_ENVIRONMENT)",
                    "MalyshHealthSyncURL": "$(MALYSH_HEALTH_SYNC_URL)",
                    "MalyshAppGroup": "$(MALYSH_APP_GROUP)",
                    "MalyshCloudKitContainer": "$(MALYSH_CLOUDKIT_CONTAINER)",
                    "MalyshCloudKitEnvironment": "$(CLOUDKIT_ENVIRONMENT)",
                    "MalyshWidgetURLScheme": "$(MALYSH_WIDGET_URL_SCHEME)",
                    "CFBundleURLTypes": [["CFBundleURLName": "$(PRODUCT_BUNDLE_IDENTIFIER).widgets",
                                          "CFBundleURLSchemes": ["$(MALYSH_WIDGET_URL_SCHEME)"]]],
                    "ITSAppUsesNonExemptEncryption": false,
                    "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait"],
                    "UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": false],
                ]), sources: ["Sources/**", "WatchShared/**"], resources: [
                    "Resources/Assets.xcassets",
                    "Resources/HoldingGuide.xcassets",
                    "Resources/ru.lproj/poses.json",
                    "Resources/en-US.lproj/poses.json",
                    "Resources/kk.lproj/poses.json",
                    "Resources/Health/*.json",
                    "Resources/Localizable.xcstrings",
                    "Resources/InfoPlist.xcstrings",
                    .folderReference(path: "Resources/Milestones"),
                    .folderReference(path: "Resources/MilestoneAnimation"),
                    .folderReference(path: "Examples/MilestoneDemo/MilestoneAudio"),
                    "Resources/PrivacyInfo.xcprivacy",
                ],
                entitlements: .file(path: "Resources/Malysh.entitlements"),
                scripts: [.post(
                    script: devDisplayNameScript,
                    name: "Localize Dev display name",
                    basedOnDependencyAnalysis: false,
                    shellPath: "/bin/bash"
                )],
                dependencies: [.target(name: "MalyshWidgets"), .target(name: "MalyshWatch"),
                               .target(name: "MalyshPartnerNotifications"), .package(product: "MilestoneCelebration")],
                settings: .settings(base: [
                    "INFOPLIST_KEY_CFBundleDisplayName": "Малыш",
                    "PROVISIONING_PROFILE_SPECIFIER": "$(MALYSH_PROFILE_UUID)",
                ], configurations: [
                    .debug(name: "Dev", settings: [
                        "PRODUCT_BUNDLE_IDENTIFIER": "dev.dimensi.malysh.dev",
                        "INFOPLIST_KEY_CFBundleDisplayName": "Малыш Dev",
                        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIconDev",
                        "PROVISIONING_PROFILE_SPECIFIER": "",
                        "REGISTER_APP_GROUPS": "YES",
                    ]),
                ]),
                coreDataModels: [.coreDataModel("Resources/Malysh.xcdatamodeld")]),
        .target(name: "MalyshWidgets", destinations: [.iPhone], product: .appExtension,
                bundleId: "dev.dimensi.malysh.widgets", deploymentTargets: .iOS(minimumIOS),
                infoPlist: .extendingDefault(with: [
                    "CFBundleDisplayName": "$(INFOPLIST_KEY_CFBundleDisplayName)", "CFBundleDevelopmentRegion": "ru",
                    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                    "MalyshAppGroup": "$(MALYSH_APP_GROUP)",
                    "MalyshWidgetURLScheme": "$(MALYSH_WIDGET_URL_SCHEME)",
                    "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
                ]), sources: ["WidgetExtension/**", "Sources/AppConfiguration.swift",
                              "Sources/Domain.swift", "Sources/DesignSystem.swift",
                              "Sources/Widgets/**",
                              "Sources/LiveActivities/CareActivityAttributes.swift",
                              "Sources/LiveActivities/CareActivityIntents.swift",
                              "Sources/LiveActivities/FeedingReminderActivityAttributes.swift",
                              "Sources/LiveActivities/FeedingReminderActivityIntents.swift"],
                resources: ["Resources/Assets.xcassets", "Resources/MalyshScenes.xcassets",
                            "Resources/Localizable.xcstrings",
                            "Resources/WidgetInfoPlist/InfoPlist.xcstrings",
                            "Resources/PrivacyInfo.xcprivacy"],
                entitlements: .file(path: "Resources/MalyshWidgets.entitlements"),
                scripts: [.post(
                    script: devDisplayNameScript,
                    name: "Localize Dev display name",
                    basedOnDependencyAnalysis: false,
                    shellPath: "/bin/bash"
                )],
                settings: .settings(base: [
                    "APPLICATION_EXTENSION_API_ONLY": "YES", "SKIP_INSTALL": "YES",
                    "INFOPLIST_KEY_CFBundleDisplayName": "Малыш · виджеты",
                    "PROVISIONING_PROFILE_SPECIFIER": "$(MALYSH_WIDGET_PROFILE_UUID)",
                    "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) MALYSH_WIDGET_EXTENSION",
                ], configurations: [
                    .debug(name: "Dev", settings: [
                        "PRODUCT_BUNDLE_IDENTIFIER": "dev.dimensi.malysh.dev.widgets",
                        "INFOPLIST_KEY_CFBundleDisplayName": "Малыш Dev · виджеты",
                        "PROVISIONING_PROFILE_SPECIFIER": "",
                        "REGISTER_APP_GROUPS": "YES",
                    ]),
                ])),
        .target(name: "MalyshPartnerNotifications", destinations: [.iPhone], product: .appExtension,
                bundleId: "dev.dimensi.malysh.partner-notifications", deploymentTargets: .iOS(minimumIOS),
                infoPlist: .extendingDefault(with: [
                    "CFBundleDisplayName": "Малыш · уведомления",
                    "CFBundleDevelopmentRegion": "ru",
                    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                    "MalyshAppGroup": "$(MALYSH_APP_GROUP)",
                    "NSExtension": [
                        "NSExtensionPointIdentifier": "com.apple.usernotifications.service",
                        "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).NotificationService",
                    ],
                ]), sources: ["PartnerNotificationExtension/**", "Sources/AppConfiguration.swift",
                              "Sources/PartnerPush/PartnerPushDelivery.swift",
                              "Sources/PartnerPush/PartnerPushAckQueue.swift",
                              "Sources/PartnerPush/PartnerPendingEvents.swift"],
                resources: [
                    "Resources/Localizable.xcstrings",
                    "Resources/PartnerNotificationInfoPlist/InfoPlist.xcstrings",
                    "Resources/PrivacyInfo.xcprivacy",
                ],
                entitlements: .file(path: "Resources/MalyshWidgets.entitlements"),
                scripts: [.post(
                    script: devDisplayNameScript,
                    name: "Localize Dev display name",
                    basedOnDependencyAnalysis: false,
                    shellPath: "/bin/bash"
                )],
                settings: .settings(base: [
                    "APPLICATION_EXTENSION_API_ONLY": "YES", "SKIP_INSTALL": "YES",
                    "PROVISIONING_PROFILE_SPECIFIER": "$(MALYSH_PARTNER_NOTIFICATION_PROFILE_UUID)",
                ], configurations: [
                    .debug(name: "Dev", settings: [
                        "PRODUCT_BUNDLE_IDENTIFIER": "dev.dimensi.malysh.dev.partner-notifications",
                        "PROVISIONING_PROFILE_SPECIFIER": "",
                        "REGISTER_APP_GROUPS": "YES",
                    ]),
                ])),
        .target(name: "MalyshWatch", destinations: [.appleWatch], product: .app,
                bundleId: "dev.dimensi.malysh.watchkitapp", deploymentTargets: .watchOS(minimumWatchOS),
                infoPlist: .extendingDefault(with: watchPlist.merging([
                    "WKApplication": true,
                    "WKRunsIndependentlyOfCompanionApp": true,
                    "WKCompanionAppBundleIdentifier": "$(MALYSH_WATCH_COMPANION)",
                    "WKSupportsLiveActivityLaunchAttributeTypes": [
                        "CareActivityAttributes", "FeedingReminderActivityAttributes",
                    ],
                    "CFBundleURLTypes": [["CFBundleURLName": "$(PRODUCT_BUNDLE_IDENTIFIER).widgets",
                                          "CFBundleURLSchemes": ["$(MALYSH_WIDGET_URL_SCHEME)"]]],
                    "ITSAppUsesNonExemptEncryption": false,
                ]) { _, value in value }),
                sources: ["WatchApp/**", "WatchShared/**", "Sources/AppConfiguration.swift",
                          "Sources/Domain.swift", "Sources/DesignSystem.swift", "Sources/StoolObservationEngine.swift",
                          "Sources/Widgets/WidgetRoute.swift"],
                resources: [
                    "Resources/Assets.xcassets", "Resources/PrivacyInfo.xcprivacy",
                    "Resources/Localizable.xcstrings", "Resources/WatchInfoPlist/InfoPlist.xcstrings",
                ],
                entitlements: .file(path: "Resources/MalyshWidgets.entitlements"),
                scripts: [.post(
                    script: devDisplayNameScript,
                    name: "Localize Dev display name",
                    basedOnDependencyAnalysis: false,
                    shellPath: "/bin/bash"
                )],
                dependencies: [.target(name: "MalyshWatchWidgets")],
                settings: .settings(base: [
                    "SKIP_INSTALL": "YES",
                    "MALYSH_WATCH_COMPANION": "dev.dimensi.malysh",
                    "INFOPLIST_KEY_CFBundleDisplayName": "Малыш",
                    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
                    "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
                    "PROVISIONING_PROFILE_SPECIFIER": "$(MALYSH_WATCH_PROFILE_UUID)",
                ], configurations: [
                    .debug(name: "Dev", settings: [
                        "PRODUCT_BUNDLE_IDENTIFIER": "dev.dimensi.malysh.dev.watchkitapp",
                        "MALYSH_WATCH_COMPANION": "dev.dimensi.malysh.dev",
                        "INFOPLIST_KEY_CFBundleDisplayName": "Малыш Dev",
                        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIconDev",
                        "PROVISIONING_PROFILE_SPECIFIER": "",
                        "REGISTER_APP_GROUPS": "YES",
                    ]),
                ])),
        .target(name: "MalyshWatchWidgets", destinations: [.appleWatch], product: .appExtension,
                bundleId: "dev.dimensi.malysh.watchkitapp.widgets", deploymentTargets: .watchOS(minimumWatchOS),
                infoPlist: .extendingDefault(with: watchPlist.merging([
                    "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
                ]) { _, value in value }),
                sources: ["WatchWidgets/**", "WatchShared/**", "Sources/AppConfiguration.swift",
                          "Sources/Domain.swift", "Sources/DesignSystem.swift", "Sources/Widgets/WidgetRoute.swift",
                          "Sources/Widgets/WidgetCalendarAge.swift", "Sources/Widgets/WidgetLocalizedPhrase.swift"],
                resources: watchResources, entitlements: .file(path: "Resources/MalyshWidgets.entitlements"),
                scripts: [.post(
                    script: devDisplayNameScript,
                    name: "Localize Dev display name",
                    basedOnDependencyAnalysis: false,
                    shellPath: "/bin/bash"
                )],
                settings: .settings(base: [
                    "APPLICATION_EXTENSION_API_ONLY": "YES", "SKIP_INSTALL": "YES",
                    "INFOPLIST_KEY_CFBundleDisplayName": "Малыш · виджеты",
                    "PROVISIONING_PROFILE_SPECIFIER": "$(MALYSH_WATCH_WIDGET_PROFILE_UUID)",
                ], configurations: [
                    .debug(name: "Dev", settings: [
                        "PRODUCT_BUNDLE_IDENTIFIER": "dev.dimensi.malysh.dev.watchkitapp.widgets",
                        "INFOPLIST_KEY_CFBundleDisplayName": "Малыш Dev · виджеты",
                        "PROVISIONING_PROFILE_SPECIFIER": "",
                        "REGISTER_APP_GROUPS": "YES",
                    ]),
                ])),
        .target(name: "MalyshTests", destinations: [.iPhone], product: .unitTests,
                bundleId: "dev.dimensi.malysh.tests", deploymentTargets: .iOS(minimumIOS),
                infoPlist: .default, sources: ["Tests/**"],
                resources: ["Resources/Malysh.storekit"],
                dependencies: [.target(name: "Malysh")]),
        .target(name: "MalyshUITests", destinations: [.iPhone], product: .uiTests,
                bundleId: "dev.dimensi.malysh.uitests", deploymentTargets: .iOS(minimumIOS),
                infoPlist: .default, sources: ["UITests/**"], dependencies: [.target(name: "Malysh")]),
    ], schemes: [.scheme(name: "Malysh", shared: true, buildAction: .buildAction(targets: ["Malysh"]),
                         testAction: .targets(
                             ["MalyshTests", "MalyshUITests"], configuration: .debug,
                             options: .options(language: "ru", region: "RU")
                         ),
                         runAction: .runAction(configuration: "Dev")),
                 .scheme(name: "MalyshWatch", shared: true, buildAction: .buildAction(targets: ["MalyshWatch"]),
                         runAction: .runAction(configuration: "Dev")),
                 .scheme(name: "MalyshStoreKit", shared: true, buildAction: .buildAction(targets: ["Malysh"]),
                         testAction: .targets(
                             [.testableTarget(target: "MalyshTests", parallelization: .disabled)],
                             arguments: .arguments(environmentVariables: ["MALYSH_STOREKIT_TESTS": "1"]),
                             configuration: .debug,
                             options: .options(language: "ru", region: "RU")
                         ),
                         runAction: .runAction(
                             configuration: .debug,
                             executable: .executable("Malysh"),
                             options: .options(storeKitConfigurationPath: "Resources/Malysh.storekit")
                         ))]
)

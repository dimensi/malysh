
/// Injected into both the disposable app and its XCTest target by capture-iphone.sh.
enum StorefrontLocale {
    static let language = "__STOREFRONT_LANGUAGE__"
    static let locale = "__STOREFRONT_LOCALE__"
    static let launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
    static func label(_ russian: String, _ english: String, _ kazakh: String) -> String {
        switch language {
        case "en-US": english
        case "kk-Cyrl": kazakh
        default: russian
        }
    }

    static let child = label("Ванечка", "Oliver", "Әли")
    static let mother = label("Лена", "Emma", "Айгерім")
    static let father = label("Миша", "Noah", "Әлихан")
    static let allow = ["Always Allow", "Allow", "Разрешать всегда", "Всегда разрешать", "Разрешить",
                         "Әрқашан рұқсат ету", "Рұқсат ету"]
    static let activityAllow = allow + ["Рұқсат беру", "Әрдайым рұқсат ету"]
}

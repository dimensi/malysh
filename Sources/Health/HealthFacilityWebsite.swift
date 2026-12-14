import Foundation

enum HealthFacilityWebsite {
    static func url(for website: String?) -> URL? {
        guard let address = website?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty, !address.contains("\\")
        else { return nil }

        let authority = address.prefix { !"/?#".contains($0) }
        let scheme = URLComponents(string: address)?.scheme?.lowercased()
        let hasExplicitScheme = address.dropFirst(authority.count).hasPrefix("//") && authority.hasSuffix(":")
        if hasExplicitScheme {
            guard scheme == "http" || scheme == "https" else { return nil }
        } else if let scheme {
            // Foundation also sees a scheme in a bare host:port, including single-label hosts.
            let port = authority.dropFirst(scheme.count + 1)
            guard !["javascript", "data", "file", "vbscript", "blob", "about", "mailto", "tel"].contains(scheme),
                  !port.isEmpty, port.utf8.allSatisfy({ (48 ... 57).contains($0) })
            else { return nil }
        }

        guard let components = URLComponents(string: hasExplicitScheme ? address : "https://\(address)"),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.port.map({ (1 ... 65535).contains($0) }) ?? true
        else { return nil }

        return components.url
    }
}

import Foundation

enum FreeJumpResources {
    private static let bundleName = "FreeJump_FreeJumpApp.bundle"

    /// Resolves the SwiftPM resource bundle safely across:
    /// 1. Standard macOS `.app` bundle layout (`Contents/Resources/FreeJump_FreeJumpApp.bundle`)
    /// 2. App/executable root layout (`FreeJump.app/FreeJump_FreeJumpApp.bundle` or `swift run` build dir)
    /// 3. Fallback to `Bundle.main` without triggering SwiftPM's fatal `Bundle.module` trap.
    static let bundle: Bundle = {
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(bundleName),
            Bundle.main.bundleURL.appendingPathComponent(bundleName),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(bundleName)
        ]
        for case let url? in candidates {
            if let loaded = Bundle(url: url) {
                return loaded
            }
        }
        return Bundle.main
    }()
}

enum Localizer {
    private static let missingSentinel = "__FREEJUMP_MISSING_LOCALIZATION_KEY__"

    private struct StringCatalog: Decodable {
        let sourceLanguage: String?
        let strings: [String: Entry]

        struct Entry: Decodable {
            let localizations: [String: Localization]?
        }

        struct Localization: Decodable {
            let stringUnit: StringUnit?
        }

        struct StringUnit: Decodable {
            let value: String?
        }
    }

    private static let catalog: StringCatalog? = {
        guard let url = FreeJumpResources.bundle.url(forResource: "Localizable", withExtension: "xcstrings")
            ?? Bundle.main.url(forResource: "Localizable", withExtension: "xcstrings"),
            let data = try? Data(contentsOf: url)
        else {
            return nil
        }
        return try? JSONDecoder().decode(StringCatalog.self, from: data)
    }()

    static func string(_ key: String) -> String {
        let resolved = NSLocalizedString(
            key,
            tableName: "Localizable",
            bundle: FreeJumpResources.bundle,
            value: missingSentinel,
            comment: ""
        )
        if resolved != missingSentinel {
            return resolved
        }

        // SwiftPM CLI builds copy `Localizable.xcstrings` raw into the resource bundle
        // without compiling `.lproj/Localizable.strings`, so read it directly as fallback.
        if let catalog, let localizations = catalog.strings[key]?.localizations {
            var candidates: [String] = []
            for preferred in Locale.preferredLanguages {
                let lower = preferred.lowercased()
                candidates.append(lower)
                if let base = lower.split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
                    let baseStr = String(base)
                    if baseStr != lower {
                        candidates.append(baseStr)
                    }
                }
            }
            if let source = catalog.sourceLanguage?.lowercased(), !candidates.contains(source) {
                candidates.append(source)
            }
            if !candidates.contains("en") {
                candidates.append("en")
            }

            for lang in candidates {
                if let value = localizations[lang]?.stringUnit?.value {
                    return value
                }
            }
            if let match = localizations.first(where: { keyLang, _ in
                let lower = keyLang.lowercased()
                return candidates.contains(lower)
            })?.value.stringUnit?.value {
                return match
            }
        }
        return key
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: Locale.current, arguments: arguments)
    }
}

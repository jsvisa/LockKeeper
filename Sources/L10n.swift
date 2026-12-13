// L10n.swift — bilingual UI strings (zh / en), following the system language.
// `overrideLanguage` lets the preview renderer force one language so both
// zh and en snapshots can be produced in a single offscreen run.

import Foundation

enum L10n {
    // nil = follow the system language; true = zh, false = en.
    static var overrideLanguage: Bool?

    static var isZh: Bool {
        if let overrideLanguage { return overrideLanguage }
        for lang in Locale.preferredLanguages {
            if lang.hasPrefix("zh") { return true }
            if lang.hasPrefix("en") { return false }
        }
        return false
    }

    static func t(_ zh: String, _ en: String) -> String {
        isZh ? zh : en
    }
}

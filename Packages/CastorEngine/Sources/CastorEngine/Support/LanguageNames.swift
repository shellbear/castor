import Foundation

/// Turns the language codes found in media files ("fre", "en", "pt-BR")
/// into names a person recognises ("French", "English").
public enum LanguageNames {
    /// ISO 639-2 has two codes for some languages; files mostly carry the
    /// bibliographic one, Foundation only knows the terminologic one.
    private static let bibliographicCodes: [String: String] = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho",
        "cze": "ces", "dut": "nld", "fre": "fra", "geo": "kat", "ger": "deu",
        "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa",
        "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]

    /// The code as players expect it in a playlist: two letters when the
    /// language has such a code ("fre" → "fr"), else the three-letter one.
    public static func bcp47(forCode code: String?) -> String? {
        guard let code = code?.lowercased(), !code.isEmpty, code != "und" else { return nil }
        let language = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code
        let normalized = bibliographicCodes[language] ?? language
        guard normalized.allSatisfy({ $0.isLetter && $0.isASCII }), (2...3).contains(normalized.count) else {
            return nil
        }
        return Locale.LanguageCode(normalized).identifier(.alpha2) ?? normalized
    }

    /// The language's name in `locale`, or nil for a missing, undetermined or
    /// unknown code.
    public static func name(forCode code: String?, locale: Locale = .current) -> String? {
        guard let code = code?.lowercased(), !code.isEmpty, code != "und" else { return nil }
        let language = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code
        let normalized = bibliographicCodes[language] ?? language
        guard let name = locale.localizedString(forLanguageCode: normalized),
              name.lowercased() != normalized
        else { return nil }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension AudioStream {
    /// "Stereo", "5.1", "7.1"… for the channel counts films actually use.
    public var channelLayoutName: String {
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels) ch"
        }
    }

    /// What to call this track in a picker: "French · 5.1 · AC3".
    public func displayLabel(locale: Locale = .current) -> String {
        var parts: [String] = []
        if let name = LanguageNames.name(forCode: language, locale: locale) {
            parts.append(name)
        } else if let title, !title.isEmpty {
            parts.append(title)
        } else {
            parts.append("Track \(index)")
        }
        parts.append(channelLayoutName)
        parts.append(codec.uppercased())
        return parts.joined(separator: " · ")
    }
}

import Foundation

enum LocaleTag {
    static func normalize(language: String?, script: String?, region: String?) -> String? {
        guard let language,
              (2...3).contains(language.utf8.count),
              language.utf8.allSatisfy(isASCIILetter)
        else { return nil }

        var tag = language.lowercased()
        if let script,
           script.utf8.count == 4,
           script.utf8.allSatisfy(isASCIILetter)
        {
            let normalized = script.lowercased()
            tag += "-" + normalized.prefix(1).uppercased() + normalized.dropFirst()
        }

        if let region {
            let normalized = region.uppercased()
            if normalized.utf8.count == 2,
               normalized.utf8.allSatisfy(isASCIIUppercaseLetter),
               Locale.Region.isoRegions.contains(Locale.Region(normalized))
            {
                tag += "-" + normalized
            }
        }
        return tag
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isASCIIUppercaseLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte)
    }
}

import Foundation
import Testing
@testable import PeriscopIQ

@Suite
struct LocaleTagTests {
    @Test func normalizesLanguageScriptAndISORegion() {
        #expect(LocaleTag.normalize(language: "ZH", script: "hANT", region: "tw") == "zh-Hant-TW")
        #expect(LocaleTag.normalize(language: "EN", script: nil, region: "us") == "en-US")
        #expect(LocaleTag.normalize(language: "sr", script: "Latn", region: "RS") == "sr-Latn-RS")
    }

    @Test func omitsMissingOrNonISOAlpha2Region() {
        #expect(LocaleTag.normalize(language: "en", script: nil, region: nil) == "en")
        #expect(LocaleTag.normalize(language: "en", script: nil, region: "419") == "en")
        #expect(LocaleTag.normalize(language: "en", script: nil, region: "ZZ") == "en")
        #expect(LocaleTag.normalize(language: "en", script: nil, region: "USA") == "en")
    }

    @Test func rejectsInvalidLanguageAndOmitsInvalidScript() {
        #expect(LocaleTag.normalize(language: "e", script: nil, region: "US") == nil)
        #expect(LocaleTag.normalize(language: "en", script: "Latn3", region: "US") == "en-US")
    }
}

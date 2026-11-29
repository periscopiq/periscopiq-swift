import Foundation

/// Client-side port of the ingest identifier-pattern checks that can apply to bounded
/// diagnostic tokens (`packages/privacy/src/identifiers.ts`). Email, IPv6 and URL query
/// shapes cannot occur in the token alphabet and are not repeated here.
enum IdentifierHeuristics {
    private static let longDigitRun = try! NSRegularExpression(pattern: #"\d{9,}"#)
    private static let ipv4 = try! NSRegularExpression(
        pattern: #"(?<![0-9])(\d{1,3}(?:\.\d{1,3}){3})(?![0-9])"#
    )
    private static let uuid = try! NSRegularExpression(
        pattern: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
    )
    private static let longHex = try! NSRegularExpression(
        pattern: #"(?<![0-9a-fA-F])[0-9a-fA-F]{32,}(?![0-9a-fA-F])"#
    )
    private static let longBase64 = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9+/=])[A-Za-z0-9+/=]{24,}={0,2}(?![A-Za-z0-9+/=])"#
    )
    private static let jwt = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#
    )
    private static let phoneCandidate = try! NSRegularExpression(pattern: #"\+?[0-9][0-9().\-\s]*[0-9]"#)
    private static let cardCandidate = try! NSRegularExpression(pattern: #"(?<!\d)\d(?:[\s-]?\d){12,18}(?!\d)"#)

    static func looksIdentifierLike(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        for regex in [longDigitRun, uuid, longHex, jwt] where regex.firstMatch(in: text, range: range) != nil {
            return true
        }
        for match in ipv4.matches(in: text, range: range) {
            let quad = (text as NSString).substring(with: match.range(at: 1))
            if quad.split(separator: ".").allSatisfy({ (Int($0) ?? 256) <= 255 }) { return true }
        }
        for match in longBase64.matches(in: text, range: range) {
            let token = (text as NSString).substring(with: match.range)
            let hasLetter = token.contains { $0.isLetter }
            let hasDigit = token.contains { $0.isNumber }
            if (hasLetter && hasDigit) || token.contains(where: { "+/=".contains($0) }) { return true }
        }
        for match in phoneCandidate.matches(in: text, range: range) {
            let candidate = (text as NSString).substring(with: match.range)
            let digits = candidate.filter(\.isNumber).count
            if (7...15).contains(digits), candidate.contains(where: { "+().-".contains($0) || $0.isWhitespace }) {
                return true
            }
        }
        for match in cardCandidate.matches(in: text, range: range) {
            let candidate = (text as NSString).substring(with: match.range)
            let digits = candidate.filter(\.isNumber).count
            if (13...19).contains(digits), candidate.contains(where: { $0 == "-" || $0.isWhitespace }) {
                return true
            }
        }
        return false
    }
}

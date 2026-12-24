import Foundation
import TDClient

/// Phone numbers as the Mac writes them (`formatPhoneNumber`): "+888 0869 4151", "+7 900 123-45-67".
enum PhoneNumbers {
    private static var known: [String: String] = [:]

    static func formatted(_ number: String) -> String {
        let digits = number.filter { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return "" }
        if let text = known[digits] { return text }
        let text = grouped(digits)
        known[digits] = text
        return text
    }

    private static func grouped(_ digits: String) -> String {
        let d = Array(digits)
        func part(_ range: Range<Int>) -> String { String(d[range]) }
        // libphonenumber writes these two with dashes; TDLib knows only the groups.
        if d.count == 11, d[0] == "7" { return "+7 \(part(1..<4)) \(part(4..<7))-\(part(7..<9))-\(part(9..<11))" }
        if d.count == 11, d[0] == "1" { return "+1 \(part(1..<4))-\(part(4..<7))-\(part(7..<11))" }
        let info = TDClient.execute(TDObject("getPhoneNumberInfoSync", ["language_code": "en", "phone_number_prefix": digits]))
        let words = [info?.string("country_calling_code") ?? "", info?.string("formatted_phone_number") ?? ""].filter { !$0.isEmpty }
        let text = "+" + words.joined(separator: " ")
        // TDLib leaves dashes for the digits still to come.
        return text.filter(\.isNumber) == digits && !text.contains("-") ? text : "+" + digits
    }
}

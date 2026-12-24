import Foundation
import TDClient

extension DemoServer {
    public static func birthdays(_ kind: String, now: Date = Date()) -> [TDObject] {
        if kind == "own" { return [TDObject("updateSuggestedActions", ["added_actions": [["@type": "suggestedActionSetBirthdate"]], "removed_actions": [Any]()])] }
        func person(_ id: Int, _ days: Int) -> [String: Any] {
            let date = Calendar(identifier: .gregorian).dateComponents([.day, .month], from: now.addingTimeInterval(Double(days) * 86_400))
            return ["@type": "closeBirthdayUser", "user_id": id, "birthdate": ["@type": "birthdate", "day": date.day!, "month": date.month!, "year": 0]]
        }
        return [TDObject("updateContactCloseBirthdays", ["close_birthday_users": [person(2001, 0), person(2002, 1)] + (kind == "two" ? [person(2003, 0)] : [])])]
    }
}

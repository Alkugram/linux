import LoomPlatform
import LoomUICore

public enum TypingKeys {
    /// A key press that puts text somewhere: a character, or Paste. With no field focused it belongs to the open chat's
    /// composer, as on the Mac, where a message is typed without clicking the field first.
    public static func startsTyping(_ event: LoomInputEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let held = event.modifierFlags.intersection([.control, .command, .option])
        if !held.isEmpty { return held.isDisjoint(with: .option) && event.charactersIgnoringModifiers?.lowercased() == "v" }
        guard let first = event.characters?.unicodeScalars.first else { return false }
        // Control characters are Return, Tab, Escape and Delete; from F700 to F8FF are the arrows and function keys.
        return first.value >= 0x20 && first.value != 0x7F && !(0xF700 ... 0xF8FF).contains(first.value)
    }
}

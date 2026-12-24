import Foundation

/// A press on something that AlkuGram for Linux does not do is answered with a toast, never with silence.
public enum NotHere {
    /// Shows the text; the host sets it.
    public static var show: ((String) -> Void)?
    public static var text = "This is not in AlkuGram for Linux yet."

    /// `what` goes to the log only.
    public static func tell(_ what: String) {
        FileHandle.standardError.write(Data("alkugram: \(what): not available yet\n".utf8))
        show?(text)
    }
}

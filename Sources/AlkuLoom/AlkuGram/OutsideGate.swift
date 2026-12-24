/// Whether this run of the program may ask anyone but Telegram: AlkuGram's own servers (`AlkuGramService`) and the markets and
/// explorers (`MarketService`). Shut until the program itself says that this is the user's own run: shots, demo mode, the test
/// servers and the scripted sign-in never open it, and the tests never call `decide`, so nothing they do can leave.
public enum OutsideGate {
    public private(set) nonisolated(unsafe) static var isOpen = false

    static func opens(shot: Bool, demo: Bool, test: Bool) -> Bool { !shot && !demo && !test }

    /// Once, from main.swift, before anything is installed.
    public static func decide(shot: Bool, demo: Bool, test: Bool) { isOpen = opens(shot: shot, demo: demo, test: test) }
}

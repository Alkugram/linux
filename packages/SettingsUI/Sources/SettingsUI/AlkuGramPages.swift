import InputDataUI
import LoomCore

public final class AlkuGramPages: LoomBoundLibrary {
    public static var make: ((LoomScreenArguments) -> LoomLibraries)?
    private let libraries: LoomLibraries

    public init?(_ arguments: LoomScreenArguments) {
        guard let make = Self.make else { return nil }
        libraries = make(arguments)
    }

    public func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = libraries }
}

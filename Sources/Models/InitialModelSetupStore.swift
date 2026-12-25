import Foundation

public struct InitialModelSetupStore {
    public static let defaultKey = "VTranslator.HasSeenInitialModelSetup.v1"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = Self.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public var hasSeenInitialModelSetup: Bool {
        defaults.bool(forKey: key)
    }

    public func markSeenInitialModelSetup() {
        defaults.set(true, forKey: key)
    }
}

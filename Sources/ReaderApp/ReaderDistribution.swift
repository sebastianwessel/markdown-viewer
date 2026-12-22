/// Package capabilities are fixed at build time. User defaults and environment
/// variables must never make an external tool available to the sandboxed app.
enum ReaderDistribution {
    case direct
    case appStore

    #if APP_STORE
        static let current = Self.appStore
    #else
        static let current = Self.direct
    #endif

    var supportsExternalTools: Bool { self == .direct }
}

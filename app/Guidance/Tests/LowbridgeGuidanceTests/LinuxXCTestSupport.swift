import XCTest

extension XCTestCase {
    /// A throwaway instance for reusing another test class's fixture helpers. swift-corelibs-xctest (Linux) has no plain `init()`.
    static func helper() -> Self {
        #if canImport(ObjectiveC)
        return Self()
        #else
        return Self(name: "helper", testClosure: { _ in })
        #endif
    }
}

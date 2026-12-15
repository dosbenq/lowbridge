import XCTest

#if !canImport(ObjectiveC)
// swift-corelibs-xctest has no plain `init()`; some tests build a sibling test class to reuse its fixture helpers.
extension XCTestCase {
    convenience init() { self.init(name: "helper", testClosure: { _ in }) }
}
#endif

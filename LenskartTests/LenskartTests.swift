import Foundation
import Testing
@testable import Lenskart

@Test func appBundleLoads() {
    #expect(Bundle.main.bundleIdentifier != nil)
}

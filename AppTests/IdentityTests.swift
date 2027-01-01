import Foundation
import Testing

@testable import Musix

struct IdentityTests {
  /// 0.19.x is `com.imanmontajabi.Musix` and stays installed beside this app: with the same identifier macOS would
  /// take the two for one.
  @Test func itIsNotTakenFor019() throws {
    let identifier = try #require(Bundle.main.bundleIdentifier)
    #expect(identifier.lowercased() != "com.imanmontajabi.musix")
    #expect(identifier.hasPrefix("com.imanmontajabi.MusixPlayer"))
  }
}

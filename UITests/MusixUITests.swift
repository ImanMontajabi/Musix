import XCTest

final class MusixUITests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  /// The app on the scratch profile scripts/test-ui.sh made. Without one the app refuses to start.
  @MainActor
  private func launchApp() throws -> XCUIApplication {
    let profile = try XCTUnwrap(
      ProcessInfo.processInfo.environment["MUSIX_PROFILE"], "run these through scripts/test-ui.sh")
    let app = XCUIApplication()
    app.launchEnvironment["MUSIX_PROFILE"] = profile
    app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
    app.launch()
    return app
  }

  @MainActor
  func testTheSidebarOpensEveryPage() throws {
    let app = try launchApp()
    for page in ["home", "search", "songs", "albums", "artists", "playlists"] {
      let row = app.descendants(matching: .any)["sidebar.\(page)"].firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 10), "no sidebar row for \(page)")
      row.click()
      XCTAssertTrue(
        app.descendants(matching: .any)["destination.\(page)"].firstMatch.waitForExistence(timeout: 5),
        "\(page) did not open")
    }
  }

  /// This build carries no helpers, so the search is answered without the network: by saying so.
  @MainActor
  func testSearchingWithoutTheHelpersSaysSo() throws {
    let app = try launchApp()
    let row = app.descendants(matching: .any)["sidebar.search"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.click()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5), "no search field")
    field.click()
    field.typeText("feather\r")
    XCTAssertTrue(app.staticTexts["This build of Musix has no YouTube support."].waitForExistence(timeout: 10))
  }
}

import AppKit
import MusixKit

/// `--smoke-test`: goes through the running app the way a person would, and exits with 0 only if it all worked.
struct SmokeTest {
  let model: AppModel

  func run() async {
    // Whatever hangs, this ends. Not a task on the main actor, which may be what hangs.
    DispatchQueue.global().asyncAfter(deadline: .now() + 90) {
      print("smoke test FAILED: it took longer than 90 seconds")
      exit(1)
    }
    guard let window = await window() else { finish("no window appeared") }
    for destination in Destination.allCases {
      model.navigation.selection = destination
      let title = String(localized: destination.title)
      // The title is set by the page itself, so it changes only once that page is on screen.
      guard await eventually({ window.title == title }) else {
        finish("\(destination.rawValue) did not open: the window says \(window.title)")
      }
    }
    await model.library.open()
    guard model.library.state == .open else { finish("the library did not open: \(model.library.state)") }
    do {
      // Once on the runtime in the bundle, as on a first launch, and once on the copy made from it.
      try await model.catalogue.checkHelper()
      await model.helpers.prepare(updatingResolver: false)
      let copy = model.launch.profile.data.appending(path: "runtime/bin/python3").path(percentEncoded: false)
      guard FileManager.default.isExecutableFile(atPath: copy) else { finish("the runtime was not copied") }
      try await model.catalogue.checkHelper()
    } catch {
      finish("the helper does not work: \(error)")
    }
    var passed = "window shown, every page opened, library opened, helper answered"
    if let report = model.library.imported { passed += ", imported \(report)" }
    if let words = model.launch.smokeSearch {
      model.navigation.selection = .search
      model.search.query = words
      model.search.search()
      await model.search.finish()
      guard case .found(let items) = model.search.state, let first = items.first else {
        finish("searching for \(words) gave \(model.search.state)")
      }
      passed += ", \(items.count) songs found, first \(first.title) by \(first.artist)"
    }
    finish(nil, passed)
  }

  private func window() async -> NSWindow? {
    var found: NSWindow?
    _ = await eventually {
      found = NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
      return found != nil
    }
    return found
  }

  private func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
      if ContinuousClock.now > deadline { return false }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return true
  }

  private func finish(_ failure: String?, _ passed: String = "") -> Never {
    print(failure.map { "smoke test FAILED: \($0)" } ?? "smoke test passed: \(passed)")
    model.helpers.stopAll()
    exit(failure == nil ? 0 : 1)
  }
}

import AppKit

/// `--smoke-test`: goes through the running app the way a person would, and exits with 0 only if it all worked.
struct SmokeTest {
  let navigation: Navigation

  func run() async {
    guard let window = await window() else { finish("no window appeared") }
    for destination in Destination.allCases {
      navigation.selection = destination
      let title = String(localized: destination.title)
      // The title is set by the page itself, so it changes only once that page is on screen.
      guard await eventually({ window.title == title }) else {
        finish("\(destination.rawValue) did not open: the window says \(window.title)")
      }
    }
    finish(nil)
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

  private func finish(_ failure: String?) -> Never {
    let line = failure.map { "smoke test FAILED: \($0)" } ?? "smoke test passed: window shown, every page opened"
    print(line)
    exit(failure == nil ? 0 : 1)
  }
}

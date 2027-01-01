import AppKit
import MusixKit
import SwiftUI
import Testing

@testable import Musix

/// The bar leaves out the volume where it is narrow. It must not ask for another width then: the page and the queue
/// beside it are laid out anew for that, which can change the bar again, and AppKit ends an app whose window never
/// settles. It did on a screen 1024 points wide.
@MainActor
struct PlayerBarTests {
  @Test func asksForTheSameWidthWhateverItShows() async throws {
    let setup = await PlayerSetup()
    let host = NSHostingView(
      rootView: PlayerBar(track: setup.tracks("a")[0], showsQueue: .constant(false))
        .environment(setup.player).environment(setup.library).environment(setup.telegram).environment(setup.servers))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1200, height: 200), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSView()
    window.contentView?.addSubview(host)
    window.orderFront(nil)
    defer { window.close() }

    var asked: [Double: CGFloat] = [:], views: [Double: Int] = [:]
    for width in [1200.0, 600, 1200] {
      host.frame = NSRect(x: 0, y: 0, width: width, height: 100)
      try await Task.sleep(for: .milliseconds(200))
      asked[width] = host.fittingSize.width
      views[width] = host.descendantCount
    }
    #expect(views[1200]! > views[600]!, "the volume goes when it is narrow: \(views)")
    #expect(asked[1200] == asked[600], "\(asked)")
  }
}

extension NSView {
  fileprivate var descendantCount: Int { subviews.reduce(0) { $0 + 1 + $1.descendantCount } }
}

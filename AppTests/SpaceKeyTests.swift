import AppKit
import MusixKit
import SwiftUI
import Testing

@testable import Musix

/// The space bar plays and pauses, also while a list has the keyboard, which would otherwise keep it for itself.
@MainActor
struct SpaceKeyTests {
  @Test func spacePlaysWhileAListHasTheKeyboard() async throws {
    let setup = await PlayerSetup(), player = setup.player
    player.play(setup.tracks("abc"))
    #expect(await setup.plays("a"))

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: TrackList(setup.tracks("abc")).environment(player).environment(setup.library).environment(setup.telegram).environment(setup.servers))
    window.orderFront(nil)
    defer { window.close() }
    var list: NSView?
    #expect(
      await setup.eventually {
        list = window.contentView?.firstDescendant { $0 is NSTableView }
        return list != nil
      })
    #expect(window.makeFirstResponder(list))

    window.sendEvent(try space(in: window))
    #expect(await setup.eventually { player.phase == .paused })
    window.sendEvent(try space(in: window))
    #expect(await setup.eventually { player.phase == .playing })
  }

  private func space(in window: NSWindow) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
  }
}

extension NSView {
  fileprivate func firstDescendant(where matches: (NSView) -> Bool) -> NSView? {
    for view in subviews {
      if matches(view) { return view }
      if let found = view.firstDescendant(where: matches) { return found }
    }
    return nil
  }
}

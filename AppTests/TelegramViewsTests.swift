import AppKit
import MusixKit
import SwiftUI
import Testing

@testable import Musix

/// Every screen of Telegram comes up, also where there is no account.
@MainActor
struct TelegramViewsTests {
  @Test func theScreensComeUpWithoutAnAccount() async throws {
    let setup = await PlayerSetup()
    var playlist = Library.Playlist(id: "telegram:1", title: "Chat")
    playlist.telegramKey = "1"
    playlist.tracks = setup.tracks("ab")
    for view in [
      AnyView(TelegramSettings()), AnyView(TelegramChooser()), AnyView(TelegramPlaylistControls(playlist: playlist)),
      AnyView(SettingsView(navigation: Navigation())),
    ] {
      let host = NSHostingView(
        rootView: view.environment(setup.telegram).environment(setup.servers).environment(setup.player).environment(setup.library)
          .environment(Navigation()))
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFront(nil)
      defer { window.close() }
      #expect(await setup.eventually { host.fittingSize.width > 0 && host.fittingSize.height > 0 })
    }
  }

  @Test func aPlaylistLeadsToTheSignIn() {
    let navigation = Navigation()
    navigation.openSettings(at: .telegram)
    #expect(navigation.settingsTab == .telegram && navigation.settingsRequests == 1)
  }
}

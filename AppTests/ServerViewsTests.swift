import AppKit
import MusixKit
import SwiftUI
import Testing

@testable import Musix

@MainActor
struct ServerViewsTests {
  @Test func theScreensComeUpWithoutAnAccount() async {
    let setup = await PlayerSetup(), navigation = Navigation()
    navigation.settingsTab = .servers
    for view in [AnyView(ServersPage()), AnyView(ServerSettings()), AnyView(SettingsView(navigation: navigation))] {
      let host = NSHostingView(
        rootView: view.environment(setup.servers).environment(setup.telegram).environment(setup.player)
          .environment(setup.library).environment(navigation))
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

  @Test func aHeartIsKeptHereForASongWhoseServerIsNotSignedIn() async {
    let setup = await PlayerSetup(), likes = Likes(library: setup.library, servers: setup.servers)
    let track = Track(id: "sub_x", origin: .server(kind: "subsonic", account: "nobody", item: "1"), title: "x")
    likes.set(true, [track])
    #expect(likes.contains(track) && setup.library.library.favourites == [track])
  }

  @Test func aListGrowsAndIsNotAskedForTwice() async {
    var asked: [Int] = []
    let model = ServerListModel { offset in
      asked.append(offset)
      return ServerPage(items: [], hasMore: offset == 0)
    }
    await model.load(0)
    #expect(model.state == .shown && asked == [0])
    await model.load(0)
    #expect(asked == [0], "coming back finds it as it was")
    await model.loadMore()
    #expect(asked.count == 2 && !model.page.hasMore)
    await model.loadMore()
    #expect(asked.count == 2)
    await model.load(1)
    #expect(asked.count == 3)
  }

  @Test func whatWentWrongIsShownAndTriedAgain() async {
    var works = false
    let model = ServerListModel { _ in
      guard works else { throw ServerError.unreachable }
      return ServerPage(items: [])
    }
    await model.load(0)
    #expect(model.state == .failed(ServerError.unreachable.text))
    works = true
    await model.load(1)
    #expect(model.state == .shown)
  }
}

import MusixKit
import SwiftUI

struct MainView: View {
  @Bindable var navigation: Navigation
  let search: SearchModel
  let catalogue: Catalogue

  @Environment(Telegram.self) private var telegram
  @Environment(Servers.self) private var servers
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    NavigationSplitView {
      Sidebar(navigation: navigation)
    } detail: {
      NavigationStack(path: $navigation.path) {
        DestinationView(destination: navigation.destination, search: search)
          .modifier(WithPlayerBar(navigation: navigation))
          .navigationDestination(for: Route.self) {
            RoutePage(route: $0, catalogue: catalogue).modifier(WithPlayerBar(navigation: navigation))
          }
      }
      .environment(\.openRoute, OpenRoute(navigation: navigation))
      .inspector(isPresented: $navigation.showsQueue) {
        QueueView().inspectorColumnWidth(min: 220, ideal: 230, max: 400)
      }
    }
    // With less, the queue pushes the sidebar out of the window.
    .frame(minWidth: navigation.showsQueue ? 1020 : 820, minHeight: 480)
    .telegramNotice(telegram)
    .serverNotice(servers)
    .environment(navigation)
    .onChange(of: navigation.settingsRequests) { openSettings() }
  }
}

/// On every page and not once around them: a page that is opened from another covers what is around the stack.
private struct WithPlayerBar: ViewModifier {
  @Bindable var navigation: Navigation

  @Environment(Player.self) private var player

  func body(content: Content) -> some View {
    content.safeAreaBar(edge: .bottom) {
      if let track = player.current { PlayerBar(track: track, showsQueue: $navigation.showsQueue) }
    }
  }
}

private struct Sidebar: View {
  @Bindable var navigation: Navigation

  @Environment(Servers.self) private var servers

  var body: some View {
    List(selection: $navigation.selection) {
      ForEach(Destination.browse) { SidebarRow(destination: $0) }
      Section("Library") {
        ForEach(Destination.library) { SidebarRow(destination: $0) }
      }
      if !servers.accounts.isEmpty {
        Section("Elsewhere") {
          ForEach(Destination.elsewhere) { SidebarRow(destination: $0) }
        }
      }
    }
    .spacePlays()
    .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
  }
}

private struct SidebarRow: View {
  let destination: Destination

  var body: some View {
    Label {
      Text(destination.title)
    } icon: {
      Image(systemName: destination.symbol)
    }
    .accessibilityIdentifier("sidebar.\(destination.rawValue)")
  }
}

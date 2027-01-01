import SwiftUI

struct MainView: View {
  let navigation: Navigation
  let search: SearchModel

  var body: some View {
    NavigationSplitView {
      Sidebar(navigation: navigation)
    } detail: {
      DestinationView(destination: navigation.destination, search: search)
    }
    .frame(minWidth: 720, minHeight: 480)
  }
}

private struct Sidebar: View {
  @Bindable var navigation: Navigation

  var body: some View {
    List(selection: $navigation.selection) {
      ForEach(Destination.browse) { SidebarRow(destination: $0) }
      Section("Library") {
        ForEach(Destination.library) { SidebarRow(destination: $0) }
      }
    }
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

#Preview {
  MainView(navigation: Navigation(), search: SearchModel { _, _ in [] })
}

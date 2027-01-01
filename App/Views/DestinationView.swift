import SwiftUI

/// The detail side of the window.
struct DestinationView: View {
  let destination: Destination
  let search: SearchModel

  var body: some View {
    Group {
      switch destination {
      case .search: SearchView(model: search)
      case .home: HomePage()
      case .songs: SongsPage()
      case .albums: AlbumsPage()
      case .artists: ArtistsPage()
      case .playlists: PlaylistsPage()
      case .servers: ServersPage()
      }
    }
    .accessibilityIdentifier("destination.\(destination.rawValue)")
    .navigationTitle(Text(destination.title))
  }
}

/// A place with nothing in it yet.
struct EmptyPage: View {
  let destination: Destination

  var body: some View {
    ContentUnavailableView {
      Label {
        Text(destination.title)
      } icon: {
        Image(systemName: destination.symbol)
      }
    } description: {
      Text(destination.emptyMessage)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

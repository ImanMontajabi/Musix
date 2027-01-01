import MusixKit
import SwiftUI

/// A page opened from another one.
struct RoutePage: View {
  let route: Route
  let catalogue: Catalogue

  @Environment(LibraryModel.self) private var library

  var body: some View {
    switch route {
    case .album(let id):
      if let album = library.shelves.albums.first(where: { $0.id == id }) {
        collection(album.title, album.artist, album.artwork, album.tracks)
      } else {
        Gone()
      }
    case .artist(let id):
      if let artist = library.shelves.artists.first(where: { $0.id == id }) {
        collection(artist.name, "", artist.artwork, artist.tracks)
      } else {
        Gone()
      }
    case .playlist(let id):
      if let playlist = library.library.playlists.first(where: { $0.id == id }) {
        TrackList(playlist.tracks) {
          CollectionHeader(title: playlist.title, artwork: playlist.cover, tracks: playlist.tracks) {
            if playlist.telegramKey != nil { TelegramPlaylistControls(playlist: playlist) }
          }
        }
        .navigationTitle(playlist.title)
      } else {
        Gone()
      }
    case .favourites:
      let tracks = library.library.favourites
      collection(String(localized: "Favourites"), "", tracks.first?.artwork, tracks)
    case .catalogue(let item): CataloguePage(item: item, catalogue: catalogue)
    case .server(let item): ServerItemPage(item: item)
    }
  }

  private func collection(_ title: String, _ subtitle: String, _ artwork: URL?, _ tracks: [Track]) -> some View {
    TrackList(tracks) { CollectionHeader(title: title, subtitle: subtitle, artwork: artwork, tracks: tracks) }
      .navigationTitle(title)
  }
}

/// It was open when it left the library.
private struct Gone: View {
  var body: some View { ContentUnavailableView("No longer in your library", systemImage: "questionmark.folder") }
}

/// An album, artist or playlist of YouTube Music.
private struct CataloguePage: View {
  let item: CatalogueItem
  @State private var model: PageModel

  init(item: CatalogueItem, catalogue: Catalogue) {
    self.item = item
    _model = State(initialValue: PageModel(item: item) { try await catalogue.page(of: $0) })
  }

  var body: some View {
    Group {
      switch model.state {
      case .loading: ProgressView()
      case .failed(let message): FailureView(title: "Couldn’t open this page", message: message) { Task { await model.load() } }
      case .shown(let page): CataloguePageContent(page: page)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .navigationTitle(item.title)
    .task { await model.load() }
  }
}

private struct CataloguePageContent: View {
  let page: Catalogue.Page

  var body: some View {
    let songs = page.sections.first.map { $0.items.compactMap { Track($0) } } ?? []
    let subtitle = [page.artist, page.year].filter { !$0.isEmpty }.joined(separator: " · ")
    if page.sections.count == 1, page.sections[0].title.isEmpty {
      TrackList(songs) {
        CollectionHeader(title: page.title, subtitle: subtitle, artwork: page.artwork, tracks: songs)
      }
    } else {
      CatalogueList(sections: page.sections) {
        CollectionHeader(title: page.title, subtitle: subtitle, artwork: page.artwork, tracks: songs)
      }
    }
  }
}

struct FailureView: View {
  let title: LocalizedStringKey
  let message: String
  let retry: () -> Void

  var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: "exclamationmark.triangle")
    } description: {
      Text(message)
    } actions: {
      Button("Try Again", action: retry)
    }
  }
}

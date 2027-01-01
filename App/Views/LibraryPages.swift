import MusixKit
import SwiftUI

struct SongsPage: View {
  @Environment(LibraryModel.self) private var library
  @State private var filter = ""

  var body: some View {
    let songs = library.library.songs
    if songs.isEmpty {
      EmptyPage(destination: .songs)
    } else {
      let shown = songs.matching(filter)
      TrackList(shown)
        .overlay { if shown.isEmpty { ContentUnavailableView.search(text: filter) } }
        .searchable(text: $filter, prompt: "Find in Songs")
    }
  }
}

struct AlbumsPage: View {
  @Environment(LibraryModel.self) private var library

  var body: some View {
    if library.shelves.albums.isEmpty {
      EmptyPage(destination: .albums)
    } else {
      CoverGrid {
        ForEach(library.shelves.albums) { album in
          NavigationLink(value: Route.album(album.id)) {
            CoverCard(title: album.title, subtitle: album.artist, artwork: album.artwork)
          }
        }
      }
    }
  }
}

struct ArtistsPage: View {
  @Environment(LibraryModel.self) private var library

  var body: some View {
    if library.shelves.artists.isEmpty {
      EmptyPage(destination: .artists)
    } else {
      List(library.shelves.artists) { artist in
        NavigationLink(value: Route.artist(artist.id)) {
          HStack(spacing: 12) {
            Artwork(url: artist.artwork, cornerRadius: 20).frame(width: 40)
            Text(artist.name).lineLimit(1)
            Spacer()
            Text("\(artist.tracks.count) songs").foregroundStyle(.secondary)
          }
          .padding(.vertical, 2)
        }
      }
      .spacePlays()
    }
  }
}

struct PlaylistsPage: View {
  @Environment(LibraryModel.self) private var library

  var body: some View {
    let favourites = library.library.favourites, playlists = library.library.playlists
    if favourites.isEmpty && playlists.isEmpty {
      EmptyPage(destination: .playlists)
    } else {
      CoverGrid {
        if !favourites.isEmpty {
          NavigationLink(value: Route.favourites) {
            CoverCard(
              title: String(localized: "Favourites"), subtitle: String(localized: "\(favourites.count) songs"),
              artwork: favourites.first?.artwork)
          }
        }
        ForEach(playlists) { playlist in
          NavigationLink(value: Route.playlist(playlist.id)) {
            CoverCard(
              title: playlist.title, subtitle: String(localized: "\(playlist.tracks.count) songs"),
              artwork: playlist.cover)
          }
        }
      }
    }
  }
}

struct HomePage: View {
  @Environment(LibraryModel.self) private var library
  @Environment(Player.self) private var player

  var body: some View {
    let recent = Array(library.library.history.prefix(20)), playlists = library.library.playlists.prefix(12)
    if recent.isEmpty && playlists.isEmpty {
      EmptyPage(destination: .home)
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 28) {
          if !recent.isEmpty {
            Shelf("Recently Played") {
              ForEach(Array(recent.enumerated()), id: \.element.id) { index, track in
                Button {
                  player.play(recent, at: index)
                } label: {
                  CoverCard(title: track.title, subtitle: track.artist, artwork: track.artwork)
                }
                .contextMenu { TrackMenu(tracks: [track]) }
              }
            }
          }
          if !playlists.isEmpty {
            Shelf("Playlists") {
              ForEach(playlists) { playlist in
                NavigationLink(value: Route.playlist(playlist.id)) {
                  CoverCard(
                    title: playlist.title, subtitle: String(localized: "\(playlist.tracks.count) songs"),
                    artwork: playlist.cover)
                }
              }
            }
          }
        }
        .padding(.vertical, 20)
      }
    }
  }
}

/// A row of covers that scrolls sideways.
struct Shelf<Content: View>: View {
  let title: LocalizedStringKey
  let content: Content

  init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(.title2.bold()).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: 16) { content.buttonStyle(.plain).frame(width: 150) }
          .padding(.horizontal, 20)
      }
      .scrollIndicators(.never)
    }
  }
}

struct CoverGrid<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 20)], spacing: 24) {
        content.buttonStyle(.plain)
      }
      .padding(20)
    }
  }
}

struct CoverCard: View {
  let title: String
  let subtitle: String
  let artwork: URL?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Artwork(url: artwork, cornerRadius: 10).padding(.bottom, 4)
      Text(title).fontWeight(.medium).lineLimit(1)
      Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
    }
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
  }
}

extension Library.Playlist {
  var cover: URL? { artwork ?? tracks.lazy.compactMap(\.artwork).first }
}

extension [Track] {
  /// Every word somewhere in the title, artist or album.
  func matching(_ text: String) -> [Track] {
    let words = text.split(separator: " ")
    guard !words.isEmpty else { return self }
    return filter { track in
      words.allSatisfy { word in
        [track.title, track.artist, track.album].contains { $0.localizedStandardContains(word) }
      }
    }
  }
}

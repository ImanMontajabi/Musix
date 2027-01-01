import MusixKit
import SwiftUI

/// What YouTube Music found: songs, which play, and albums, artists and playlists, which open.
struct CatalogueList<Header: View>: View {
  let sections: [Catalogue.Page.Section]
  let header: Header

  @Environment(Player.self) private var player
  @Environment(\.openRoute) private var open
  @State private var selection: Set<CatalogueItem.ID> = []

  init(sections: [Catalogue.Page.Section], @ViewBuilder header: () -> Header) {
    self.sections = sections
    self.header = header()
  }

  var body: some View {
    List(selection: $selection) {
      header
      ForEach(sections) { section in
        if section.title.isEmpty {
          ForEach(section.items) { CatalogueRow(item: $0) }
        } else {
          Section(section.title) { ForEach(section.items) { CatalogueRow(item: $0) } }
        }
      }
    }
    .contextMenu(forSelectionType: CatalogueItem.ID.self) { ids in
      TrackMenu(tracks: items(ids).compactMap { Track($0) })
    } primaryAction: { ids in
      if let item = items(ids).first { activate(item) }
    }
    .spacePlays()
  }

  private func items(_ ids: Set<CatalogueItem.ID>) -> [CatalogueItem] {
    sections.flatMap(\.items).filter { ids.contains($0.id) }
  }

  private func activate(_ item: CatalogueItem) {
    guard let track = Track(item) else {
      if item.browseID != nil { open(.catalogue(item)) }
      return
    }
    // The songs around it follow, as in any list.
    let songs = sections.first { $0.items.contains(item) }?.items.compactMap { Track($0) } ?? [track]
    player.play(songs, at: songs.firstIndex(of: track) ?? 0)
  }
}

private struct CatalogueRow: View {
  let item: CatalogueItem

  @Environment(\.openRoute) private var open

  var body: some View {
    if let track = Track(item) {
      TrackRow(track: track)
    } else {
      HStack(spacing: 12) {
        Artwork(url: item.artwork, cornerRadius: item.kind == .artist ? 20 : 6).frame(width: 40)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title).lineLimit(1)
          if !item.artist.isEmpty {
            Text(item.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Spacer(minLength: 12)
        Button("Open", systemImage: "chevron.forward") { open(.catalogue(item)) }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
      }
      .padding(.vertical, 2)
      .accessibilityElement(children: .combine)
    }
  }
}

/// Opens a page on top of the current one.
struct OpenRoute {
  weak var navigation: Navigation?
  func callAsFunction(_ route: Route) { navigation?.path.append(route) }
}

extension EnvironmentValues {
  @Entry var openRoute = OpenRoute()
}

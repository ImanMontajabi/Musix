import MusixKit
import SwiftUI

/// A song's place in a list. The same song can be in a playlist twice, so its id alone is not enough.
struct TrackEntry: Identifiable, Equatable {
  struct ID: Hashable {
    let track: Track.ID
    let occurrence: Int
  }

  let id: ID
  let index: Int
  let track: Track

  static func entries(of tracks: [Track]) -> [TrackEntry] {
    var seen: [Track.ID: Int] = [:]
    return tracks.enumerated().map { index, track in
      let occurrence = seen[track.id, default: 0]
      seen[track.id] = occurrence + 1
      return TrackEntry(id: ID(track: track.id, occurrence: occurrence), index: index, track: track)
    }
  }
}

/// What can be done to a list of songs that is the person's to change.
struct TrackEdits {
  let remove: (IndexSet) -> Void
  let move: (IndexSet, Int) -> Void
}

/// Songs in a list: double-click or Return plays from there on.
struct TrackList<Header: View>: View {
  let entries: [TrackEntry]
  let edits: TrackEdits?
  /// Called when the last song comes into sight, for a list that has more.
  let whenAtEnd: (() -> Void)?
  let header: Header

  @Environment(Player.self) private var player
  @State private var selection: Set<TrackEntry.ID> = []

  init(
    _ tracks: [Track], edits: TrackEdits? = nil, whenAtEnd: (() -> Void)? = nil, @ViewBuilder header: () -> Header
  ) {
    entries = TrackEntry.entries(of: tracks)
    self.edits = edits
    self.whenAtEnd = whenAtEnd
    self.header = header()
  }

  var body: some View {
    List(selection: $selection) {
      header
      ForEach(entries) { entry in
        TrackRow(track: entry.track).onAppear { if entry.index == entries.count - 1 { whenAtEnd?() } }
      }
      .onMove(perform: edits?.move)
    }
    .onDeleteCommand(perform: edits.map { edits in { edits.remove(places(selection)) } })
    .contextMenu(forSelectionType: TrackEntry.ID.self) { ids in
      TrackMenu(tracks: tracks(ids))
      if let edits, !ids.isEmpty {
        Divider()
        Button("Remove from Playlist", role: .destructive) { edits.remove(places(ids)) }
      }
    } primaryAction: { ids in
      if let first = entries.first(where: { ids.contains($0.id) }) {
        player.play(entries.map(\.track), at: first.index)
      }
    }
    .spacePlays()
    .accessibilityIdentifier("tracks")
  }

  private func places(_ ids: Set<TrackEntry.ID>) -> IndexSet {
    IndexSet(entries.filter { ids.contains($0.id) }.map(\.index))
  }

  private func tracks(_ ids: Set<TrackEntry.ID>) -> [Track] {
    entries.filter { ids.contains($0.id) }.map(\.track)
  }
}

extension View {
  /// A list keeps the space bar for itself, and the menu that has it as its shortcut never hears of it.
  func spacePlays() -> some View { modifier(SpacePlays()) }
}

private struct SpacePlays: ViewModifier {
  @Environment(Player.self) private var player

  func body(content: Content) -> some View {
    content.onKeyPress(.space) {
      guard player.current != nil else { return .ignored }
      player.toggle()
      return .handled
    }
  }
}

extension TrackList where Header == EmptyView {
  init(_ tracks: [Track], whenAtEnd: (() -> Void)? = nil) { self.init(tracks, whenAtEnd: whenAtEnd) { EmptyView() } }
}

struct TrackRow: View {
  let track: Track

  @Environment(Player.self) private var player
  @Environment(Telegram.self) private var telegram

  var body: some View {
    let isCurrent = player.current?.id == track.id
    HStack(spacing: 12) {
      Artwork(url: track.artwork)
        .frame(width: 40)
        .overlay { if isCurrent { PlayingBadge(isPlaying: player.isPlaying) } }
      VStack(alignment: .leading, spacing: 2) {
        Text(track.title)
          .lineLimit(1)
          .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        if !track.artist.isEmpty {
          Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if !track.album.isEmpty {
        Text(track.album).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
      }
      if let state = telegram.offline[track.id] { OfflineBadge(state: state) }
      Text(track.length.map { Duration.seconds($0).trackLength } ?? "")
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(minWidth: 44, alignment: .trailing)
    }
    .padding(.vertical, 2)
    .findsCover(of: track)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
  }
}

/// On the cover of the song that plays.
private struct PlayingBadge: View {
  let isPlaying: Bool

  var body: some View {
    Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
      .foregroundStyle(.white)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.black.opacity(0.55), in: .rect(cornerRadius: 6))
      .accessibilityHidden(true)
  }
}

struct TrackMenu: View {
  let tracks: [Track]

  @Environment(Player.self) private var player
  @Environment(LibraryModel.self) private var library
  @Environment(Telegram.self) private var telegram
  @Environment(Servers.self) private var servers

  var body: some View {
    if !tracks.isEmpty {
      let likes = Likes(library: library, servers: servers)
      Button("Play") { player.play(tracks) }
      Button("Play Next") { player.playNext(tracks) }
      Button("Add to Queue") { player.addToQueue(tracks) }
      Divider()
      if tracks.allSatisfy(likes.contains) {
        Button("Remove from Favourites") { likes.set(false, tracks) }
      } else {
        Button("Add to Favourites") { likes.set(true, tracks) }
      }
      ServerTrackMenu(tracks: servers.reachable(tracks))
      let chatted = tracks.filter { if case .telegram = $0.origin { true } else { false } }
      if !chatted.isEmpty {
        Divider()
        if chatted.contains(where: { telegram.offline[$0.id] == nil || telegram.offline[$0.id] == .failed }) {
          Button("Keep Offline") { Task { await telegram.keepOffline(chatted) } }
        }
        if chatted.contains(where: { telegram.offline[$0.id] != nil }) {
          Button("Stop Keeping Offline") { Task { await telegram.stopKeeping(chatted) } }
        }
      }
      let paths = tracks.compactMap(\.path)
      if !paths.isEmpty {
        Divider()
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(filePath: $0) })
        }
      }
    }
  }
}

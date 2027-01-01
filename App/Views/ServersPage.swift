import MusixKit
import SwiftUI

/// What the person's music servers have.
struct ServersPage: View {
  @Environment(Servers.self) private var servers
  @Environment(Navigation.self) private var navigation

  var body: some View {
    if let account = servers.accounts.first(where: { $0.id == navigation.serverAccount }) ?? servers.accounts.first {
      ServerHome(account: account).id(account.id)
    } else {
      ContentUnavailableView {
        Label("Music Server", systemImage: Destination.servers.symbol)
      } description: {
        Text(Destination.servers.emptyMessage)
      } actions: {
        Button("Add a Server…") { navigation.openSettings(at: .servers) }
      }
    }
  }
}

/// A part of a server's music.
enum ServerSection: String, CaseIterable, Identifiable {
  case albums, artists, playlists, genres, favourites, random

  var id: Self { self }
  var title: LocalizedStringResource {
    switch self {
    case .albums: "Albums"
    case .artists: "Artists"
    case .playlists: "Playlists"
    case .genres: "Genres"
    case .favourites: "Favourites"
    case .random: "Random"
    }
  }
}

private struct ServerHome: View {
  let account: ServerAccount

  @Environment(Servers.self) private var servers
  @Environment(Navigation.self) private var navigation
  @State private var order = ServerBrowse.AlbumOrder.newest
  @State private var typed = ""
  @State private var query = ""
  @State private var scope = ServerItem.Kind.song

  private var what: ServerBrowse {
    if !query.isEmpty { return .search(query, scope) }
    return switch navigation.serverSection {
    case .albums: .albums(order)
    case .artists: .artists
    case .playlists: .playlists
    case .genres: .genres
    case .favourites: .favourites
    case .random: .random
    }
  }

  var body: some View {
    @Bindable var navigation = navigation
    ServerList(account: account.id, what: what)
      .id(what)
      .searchable(text: $typed, prompt: "Find on \(account.host)")
      .searchScopes($scope, activation: .onSearchPresentation) {
        Text("Songs").tag(ServerItem.Kind.song)
        Text("Albums").tag(ServerItem.Kind.album)
        Text("Artists").tag(ServerItem.Kind.artist)
      }
      // Once the person stops typing.
      .task(id: typed) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
        if !Task.isCancelled { query = text }
      }
      .toolbar {
        ToolbarItem(placement: .principal) {
          Picker("Show", selection: $navigation.serverSection) {
            ForEach(ServerSection.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .disabled(!query.isEmpty)
        }
        ToolbarItem { ServerMenu(account: account, order: $order) }
      }
  }
}

/// What can be done with a server as a whole.
private struct ServerMenu: View {
  let account: ServerAccount
  @Binding var order: ServerBrowse.AlbumOrder

  @Environment(Servers.self) private var servers
  @Environment(Navigation.self) private var navigation
  @Environment(Player.self) private var player
  @State private var isNaming = false
  @State private var name = ""
  @State private var note: LocalizedStringKey?

  var body: some View {
    Menu("Server", systemImage: "ellipsis") {
      if servers.accounts.count > 1 {
        Picker("Server", selection: Binding { account.id } set: { navigation.serverAccount = $0 }) {
          ForEach(servers.accounts) { Text("\($0.username) on \($0.host)").tag($0.id) }
        }
        .pickerStyle(.inline)
      }
      if navigation.serverSection == .albums {
        Picker("Sort Albums By", selection: $order) {
          ForEach(ServerBrowse.AlbumOrder.all(for: account.kind), id: \.self) { Text($0.title).tag($0) }
        }
      }
      Button("New Playlist…") {
        name = ""
        isNaming = true
      }
      if Servers.keepsQueues(account.kind) {
        Divider()
        Button("Save Queue to Server", action: saveQueue).disabled(servers.reachable(player.queue.tracks).isEmpty)
        Button("Get Queue from Server", action: takeQueue)
      }
      Divider()
      Button("Reload") { servers.reload() }
    }
    .menuIndicator(.hidden)
    .alert("New Playlist", isPresented: $isNaming) {
      TextField("Name", text: $name)
      Button("Create") { Task { await servers.createPlaylist(named: name, on: account.id) } }
      Button("Cancel", role: .cancel) {}
    }
    .alert(note ?? "", isPresented: Binding { note != nil } set: { if !$0 { note = nil } }) {}
  }

  private func saveQueue() {
    let queue = player.queue
    Task {
      if await servers.save(queue.tracks, current: queue.current, position: player.position, to: account.id) {
        note = "The queue is on the server."
      }
    }
  }

  private func takeQueue() {
    Task {
      guard let queue = await servers.queue(of: account.id) else { return }
      if queue.tracks.isEmpty {
        note = "There is no queue on the server."
      } else {
        player.takeUp(queue.tracks, at: queue.index, position: queue.position)
      }
    }
  }
}

extension ServerBrowse.AlbumOrder {
  fileprivate var title: LocalizedStringResource {
    switch self {
    case .newest: "Recently Added"
    case .recent: "Recently Played"
    case .frequent: "Most Played"
    case .byName: "Name"
    case .byArtist: "Artist"
    }
  }
}

/// One list of a server, loaded as far as it is looked at.
private struct ServerList: View {
  let what: ServerBrowse

  @Environment(Servers.self) private var servers
  @State private var model: ServerListModel?
  private let account: ServerAccount.ID

  init(account: ServerAccount.ID, what: ServerBrowse) {
    self.account = account
    self.what = what
  }

  var body: some View {
    ServerListState(model: model) { page in
      if page.items.isEmpty {
        if case .search(let query, _) = what {
          ContentUnavailableView.search(text: query)
        } else {
          ContentUnavailableView("Nothing here yet", systemImage: Destination.servers.symbol)
        }
      } else if page.items[0].kind == .song {
        // A star taken away is gone at once.
        let songs = page.items.compactMap(\.track)
        TrackList(what == .favourites ? songs.filter { servers.starred.contains($0.id) } : songs, whenAtEnd: more)
      } else {
        ServerItems(items: page.items, whenAtEnd: more)
      }
    }
    .loads($model, servers: servers, account: account, what: what)
  }

  private func more() { Task { await model?.loadMore() } }
}

/// The parts every page of a server has: waiting for it, and what went wrong.
private struct ServerListState<Content: View>: View {
  let model: ServerListModel?
  @ViewBuilder let content: (ServerPage) -> Content

  @Environment(Servers.self) private var servers

  var body: some View {
    Group {
      switch model?.state {
      case nil, .loading: ProgressView()
      case .failed(let message): FailureView(title: "Couldn’t load this", message: message) { servers.reload() }
      case .shown: if let model { content(model.page) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

extension View {
  fileprivate func loads(
    _ model: Binding<ServerListModel?>, servers: Servers, account: ServerAccount.ID, what: ServerBrowse
  ) -> some View {
    task(id: servers.changes) {
      let list = model.wrappedValue ?? ServerListModel { try await servers.browse(what, on: account, from: $0) }
      model.wrappedValue = list
      await list.load(servers.changes)
    }
  }
}

/// Albums and playlists as covers, artists and genres as rows.
private struct ServerItems: View {
  let items: [ServerItem]
  var whenAtEnd: () -> Void = {}

  var body: some View {
    if items[0].kind == .album || items[0].kind == .playlist {
      CoverGrid {
        ForEach(items) { item in
          NavigationLink(value: Route.server(item)) {
            CoverCard(title: item.title, subtitle: item.subtitle, artwork: item.artwork)
          }
          .onAppear { if item.id == items.last?.id { whenAtEnd() } }
        }
      }
    } else {
      List(items) { item in
        NavigationLink(value: Route.server(item)) {
          HStack(spacing: 12) {
            if item.kind == .artist { Artwork(url: item.artwork, cornerRadius: 20).frame(width: 40) }
            Text(item.title).lineLimit(1)
            Spacer()
            Text(item.subtitle).foregroundStyle(.secondary)
          }
          .padding(.vertical, 2)
        }
        .onAppear { if item.id == items.last?.id { whenAtEnd() } }
      }
      .spacePlays()
    }
  }
}

extension ServerItem {
  fileprivate var subtitle: String {
    if !artist.isEmpty { return artist }
    guard let count else { return "" }
    return kind == .artist ? String(localized: "\(count) albums") : String(localized: "\(count) songs")
  }
}

/// An album, artist, playlist or genre on a server.
struct ServerItemPage: View {
  let item: ServerItem

  @Environment(Servers.self) private var servers
  @State private var model: ServerListModel?

  private var what: ServerBrowse {
    switch item.kind {
    case .album, .song: .album(item.remote)
    case .artist: .artist(item.remote)
    case .playlist: .playlist(item.remote)
    case .genre: .genre(remote: item.remote, name: item.title)
    }
  }

  var body: some View {
    ServerListState(model: model) { page in
      if item.kind == .artist, !page.items.isEmpty {
        ServerItems(items: page.items)
      } else {
        songs(page)
      }
    }
    .navigationTitle(model?.page.title ?? item.title)
    .loads($model, servers: servers, account: item.account, what: what)
  }

  private func songs(_ page: ServerPage) -> some View {
    let tracks = page.items.compactMap(\.track)
    let subtitle = [page.artist ?? item.artist, page.year ?? item.year ?? ""].filter { !$0.isEmpty }
    return TrackList(
      tracks, edits: page.isEditable ? edits(page.items) : nil, whenAtEnd: { Task { await model?.loadMore() } }
    ) {
      CollectionHeader(
        title: page.title ?? item.title, subtitle: subtitle.joined(separator: " · "),
        artwork: item.artwork ?? tracks.first?.artwork, tracks: tracks
      ) {
        if page.isEditable { ServerPlaylistControls(playlist: item, title: page.title ?? item.title) }
      }
    }
  }

  private func edits(_ shown: [ServerItem]) -> TrackEdits {
    TrackEdits { places in
      var left = shown
      left.remove(atOffsets: places)
      model?.show(left)
      Task { await servers.remove(places, of: shown, from: item) }
    } move: { places, destination in
      var moved = shown
      moved.move(fromOffsets: places, toOffset: destination)
      guard moved != shown else { return }
      model?.show(moved)
      Task { await servers.setOrder(moved, of: item, shown: shown) }
    }
  }
}

private struct ServerPlaylistControls: View {
  let playlist: ServerItem
  let title: String

  @Environment(Servers.self) private var servers
  @Environment(\.dismiss) private var dismiss
  @State private var isNaming = false
  @State private var isAsking = false
  @State private var name = ""

  var body: some View {
    HStack(spacing: 12) {
      Button("Rename…") {
        name = title
        isNaming = true
      }
      Button("Delete…") { isAsking = true }
    }
    .buttonStyle(.bordered)
    .alert("Rename Playlist", isPresented: $isNaming) {
      TextField("Name", text: $name)
      Button("Rename") { Task { await servers.rename(playlist, to: name) } }
      Button("Cancel", role: .cancel) {}
    }
    .confirmationDialog("Delete “\(title)” from the server?", isPresented: $isAsking) {
      Button("Delete", role: .destructive) { Task { if await servers.delete(playlist) { dismiss() } } }
    } message: {
      Text("It is gone on all your devices. The songs stay.")
    }
  }
}

/// The part of a song's menu that only songs on a server have.
struct ServerTrackMenu: View {
  let tracks: [Track]

  @Environment(Servers.self) private var servers

  var body: some View {
    if let first = tracks.first {
      if tracks.allSatisfy(servers.canRate) {
        Picker("Rating", selection: Binding { servers.ratings[first.id] ?? 0 } set: { rate($0) }) {
          Text("None").tag(0)
          ForEach(1...5, id: \.self) { Text(verbatim: String(repeating: "★", count: $0)).tag($0) }
        }
        .pickerStyle(.menu)
      }
      let accounts = servers.accounts.filter { servers.playlists[$0.id]?.isEmpty == false }
      if !accounts.isEmpty {
        Menu("Add to Server Playlist") {
          ForEach(accounts) { account in
            Section(account.host) {
              ForEach(servers.playlists[account.id] ?? []) { playlist in
                Button(playlist.title) { Task { await servers.add(tracks, to: playlist) } }
              }
            }
          }
        }
      }
    }
  }

  private func rate(_ rating: Int) { Task { await servers.rate(tracks, rating) } }
}

extension View {
  /// Tells what could not be done on a server.
  func serverNotice(_ servers: Servers) -> some View {
    alert(
      "Music Server", isPresented: Binding { servers.notice != nil } set: { if !$0 { servers.notice = nil } }
    ) {
    } message: {
      Text(servers.notice?.text ?? "")
    }
  }
}

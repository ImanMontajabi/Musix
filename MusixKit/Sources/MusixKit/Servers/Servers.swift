import Foundation
import Observation

/// The accounts on music servers, and what the person does there.
@MainActor @Observable
public final class Servers {
  public private(set) var accounts: [ServerAccount] = []
  public private(set) var starred: Set<Track.ID> = []
  /// From 1 to 5, of the songs that have been seen.
  public private(set) var ratings: [Track.ID: Int] = [:]
  /// The playlists songs can be added to.
  public private(set) var playlists: [ServerAccount.ID: [ServerItem]] = [:]
  /// Raised when something on a server has been changed from here, so that what shows it asks again.
  public private(set) var changes = 0
  /// What the person should know about, until it is dismissed.
  public var notice: ServerError?

  @ObservationIgnored public nonisolated let songs: ServerSongs
  @ObservationIgnored private nonisolated let covers: ServerCovers
  private let directory = ServerDirectory()
  private let connection: ServerConnection
  private let version: String
  private let folder: URL
  private let importedSettings: URL
  private var file: URL { folder.appending(path: "accounts.json") }
  /// The reports of each account, one after another: they count only in order.
  @ObservationIgnored private var reports: [ServerAccount.ID: Task<Void, Never>] = [:]

  public init(profile: Profile, version: String, network: NetworkSettings = .system) {
    self.version = version
    folder = profile.data.appending(path: "servers", directoryHint: .isDirectory)
    importedSettings = profile.data.appending(path: "imported/settings.plist")
    connection = ServerConnection(network: network)
    songs = ServerSongs(
      directory: directory, connection: connection,
      folder: profile.cache.appending(path: "server-audio", directoryHint: .isDirectory))
    covers = ServerCovers(
      directory: directory, connection: connection,
      folder: profile.cache.appending(path: "server-covers", directoryHint: .isDirectory))
  }

  /// Takes up the accounts from last time. Whether they still work shows when they are used.
  public func start() async {
    guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([ServerAccount].self, from: data)
    else { return }
    accounts = saved
    connect()
    for account in saved { Task { await refresh(account.id) } }
  }

  // MARK: Accounts

  /// The server 0.19.x was signed in to, unless this Musix is too.
  public func remembered(_ kind: ServerKind) -> (address: String, username: String)? {
    guard let data = try? Data(contentsOf: importedSettings),
      let old = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let address = old["\(kind.rawValue)/address"] as? String, !address.isEmpty,
      !accounts.contains(where: { $0.kind == kind && $0.address == address })
    else { return nil }
    return (address, old["\(kind.rawValue)/username"] as? String ?? "")
  }

  public func signIn(to kind: ServerKind, address: String, username: String, password: String) async throws {
    let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
    var account =
      switch kind {
      case .subsonic:
        try await Subsonic.signIn(address: address, username: username, password: password, connection: connection)
      case .jellyfin:
        try await Jellyfin.signIn(
          address: address, username: username, password: password,
          device: accounts.first { $0.kind == .jellyfin }?.device, connection: connection, version: version)
      }
    // Signing in again keeps what was chosen for it.
    if let index = accounts.firstIndex(where: { $0.id == account.id }) {
      (account.folder, account.bitrate, account.reportsPlays) =
        (accounts[index].folder, accounts[index].bitrate, accounts[index].reportsPlays)
      accounts[index] = account
    } else {
      accounts.append(account)
    }
    connect()
    save()
    await refresh(account.id)
  }

  /// The songs stay where they are in playlists and the history, and play again once somebody signs in.
  public func signOut(_ id: ServerAccount.ID) async {
    guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
    let server = directory[id]
    accounts.remove(at: index)
    connect()
    save()
    playlists[id] = nil
    await reports.removeValue(forKey: id)?.value
    await songs.store.clear()
    await covers.clear()
    changes += 1
    try? await (server as? Jellyfin)?.signOut()
  }

  public func setFolder(_ folder: String?, of id: ServerAccount.ID) { change(id) { $0.folder = folder } }
  public func setBitrate(_ bitrate: Int, of id: ServerAccount.ID) { change(id) { $0.bitrate = bitrate } }
  public func setReportsPlays(_ reports: Bool, of id: ServerAccount.ID) { change(id) { $0.reportsPlays = reports } }

  public func folders(of id: ServerAccount.ID) async throws -> [ServerFolder] { try await server(id).folders() }

  private func change(_ id: ServerAccount.ID, _ body: (inout ServerAccount) -> Void) {
    guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
    body(&accounts[index])
    connect()
    save()
    changes += 1
  }

  private func connect() {
    directory.set(
      accounts.map { account -> any MusicServer in
        switch account.kind {
        case .subsonic: Subsonic(account: account, connection: connection)
        case .jellyfin: Jellyfin(account: account, connection: connection, version: version)
        }
      })
  }

  private func save() {
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try PrivateFile.write(try JSONEncoder().encode(accounts), to: file)
    } catch { notice = .failed(error.localizedDescription) }
  }

  private func server(_ id: ServerAccount.ID) throws -> any MusicServer {
    guard let server = directory[id] else { throw ServerError.noAccount }
    return server
  }

  /// The stars and playlists, which the menus need before anybody looks at the server.
  private func refresh(_ id: ServerAccount.ID) async {
    guard let server = directory[id] else { return }
    if let all = try? await server.starred() { starred.formUnion(all) }
    await refreshPlaylists(id)
  }

  private func refreshPlaylists(_ id: ServerAccount.ID) async {
    guard let server = directory[id], let page = try? await server.browse(.playlists, from: 0) else { return }
    playlists[id] = page.items.filter(\.isEditable)
  }

  // MARK: Looking around

  /// Has what is on the screen asked for again.
  public func reload() { changes += 1 }

  public func browse(_ what: ServerBrowse, on id: ServerAccount.ID, from offset: Int = 0) async throws -> ServerPage {
    let page = try await server(id).browse(what, from: offset)
    for item in page.items where item.kind == .song {
      if item.isStarred { starred.insert(item.id) } else { starred.remove(item.id) }
      ratings[item.id] = item.rating == 0 ? nil : item.rating
    }
    if what == .playlists { playlists[id] = page.items.filter(\.isEditable) }
    return page
  }

  /// Nil when it has to be fetched first.
  public nonisolated func cachedCover(_ reference: URL) -> URL? { covers.cached(reference) }
  public nonisolated func cover(_ reference: URL) async -> URL? { await covers.cover(reference) }
  /// Whether `url` is a picture on a server, which only `cover` can fetch.
  public nonisolated static func isReference(_ url: URL) -> Bool { url.scheme == "sungcover" }

  // MARK: Songs

  /// The songs that are on a server this Mac is signed in to.
  public func reachable(_ tracks: [Track]) -> [Track] {
    accounts.isEmpty ? [] : tracks.filter { directory.find($0) != nil }
  }
  /// Jellyfin knows only stars.
  public func canRate(_ track: Track) -> Bool { directory.find(track)?.0.account.kind == .subsonic }

  public func star(_ tracks: [Track], _ isStarred: Bool) async {
    await attempt {
      for track in tracks {
        guard let (server, item) = directory.find(track) else { throw ServerError.noAccount }
        try await server.star(item, isStarred)
        if isStarred { starred.insert(track.id) } else { starred.remove(track.id) }
      }
    }
  }

  /// For the tests: what comes next is what the server says.
  func forgetRatings() { ratings = [:] }

  public func rate(_ tracks: [Track], _ rating: Int) async {
    await attempt {
      for track in tracks {
        guard let (server, item) = directory.find(track) else { throw ServerError.noAccount }
        try await server.rate(item, rating)
        ratings[track.id] = rating == 0 ? nil : rating
      }
    }
  }

  // MARK: Playlists

  public func createPlaylist(named name: String, on id: ServerAccount.ID) async {
    guard let name = Self.name(name) else { return }
    await changePlaylists(of: id) { try await $0.createPlaylist(named: name) }
  }
  public func rename(_ playlist: ServerItem, to name: String) async {
    guard let name = Self.name(name) else { return }
    await changePlaylists(of: playlist.account) { try await $0.rename(playlist.remote, to: name) }
  }
  @discardableResult
  public func delete(_ playlist: ServerItem) async -> Bool {
    await changePlaylists(of: playlist.account) { try await $0.delete(playlist.remote) }
  }

  /// Only songs of that account: a server has no place for any others.
  public func add(_ tracks: [Track], to playlist: ServerItem) async {
    let songs = tracks.compactMap { directory.find($0) }.filter { $0.0.account.id == playlist.account }.map(\.1)
    guard !songs.isEmpty else { return }
    await changePlaylists(of: playlist.account) { try await $0.add(songs, to: playlist.remote) }
  }

  /// - Parameter shown: what was on the screen. If the playlist is another one by now, nothing is changed.
  public func remove(_ places: IndexSet, of shown: [ServerItem], from playlist: ServerItem) async {
    await changePlaylists(of: playlist.account) { server in
      let now = try await Self.unchanged(shown, playlist, server)
      try await server.remove(places.map { ($0, now[$0]) }, from: playlist.remote)
    }
  }

  public func setOrder(_ songs: [ServerItem], of playlist: ServerItem, shown: [ServerItem]) async {
    await changePlaylists(of: playlist.account) { server in
      _ = try await Self.unchanged(shown, playlist, server)
      try await server.setSongs(songs.map(\.remote), of: playlist.remote)
    }
  }

  private static func unchanged(
    _ shown: [ServerItem], _ playlist: ServerItem, _ server: any MusicServer
  ) async throws -> [ServerItem] {
    let now = try await server.browse(.playlist(playlist.remote), from: 0).items
    guard now.map(\.remote) == shown.map(\.remote) else { throw ServerError.playlistChanged }
    return now
  }

  private static func name(_ text: String) -> String? {
    let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
    return name.isEmpty ? nil : name
  }

  @discardableResult
  private func changePlaylists(
    of id: ServerAccount.ID, _ body: (any MusicServer) async throws -> Void
  ) async -> Bool {
    let worked = await attempt { try await body(try server(id)) }
    await refreshPlaylists(id)
    // Also when it failed: then what is on the screen may be out of date.
    changes += 1
    return worked
  }

  @discardableResult
  private func attempt(_ body: () async throws -> Void) async -> Bool {
    do {
      try await body()
      return true
    } catch {
      if !(error is CancellationError) { notice = error as? ServerError ?? .failed(error.localizedDescription) }
      return false
    }
  }

  // MARK: The queue

  public static func keepsQueues(_ kind: ServerKind) -> Bool { kind == .subsonic }

  public func queue(of id: ServerAccount.ID) async -> ServerQueue? {
    var queue: ServerQueue?
    await attempt { queue = try await server(id).queue() }
    return queue
  }

  /// Without the songs that are not on that server.
  public func save(_ tracks: [Track], current: Track?, position: Double, to id: ServerAccount.ID) async -> Bool {
    func item(_ track: Track) -> String? { directory.find(track).flatMap { $0.0.account.id == id ? $0.1 : nil } }
    let current = current.flatMap(item)
    return await attempt {
      try await server(id).save(tracks.compactMap(item), current: current, position: current == nil ? 0 : position)
    }
  }

  // MARK: What is played

  /// A report that does not get through is left out: the next one says where things stand.
  public func report(_ report: PlaybackReport, of track: Track) {
    guard let (server, item) = directory.find(track), server.account.reportsPlays else { return }
    let before = reports[server.account.id]
    reports[server.account.id] = Task {
      // Stopping the last one stops them all.
      await withTaskCancellationHandler { await before?.value } onCancel: { before?.cancel() }
      try? await server.report(report, of: item)
    }
  }

  /// For when the app quits. Not for long: a server that has gone must not keep it open.
  public func finishReports() async {
    let running = Array(reports.values)
    let limit = Task {
      try await Task.sleep(for: .seconds(2))
      for report in running { report.cancel() }
    }
    for report in running { await report.value }
    limit.cancel()
  }
}

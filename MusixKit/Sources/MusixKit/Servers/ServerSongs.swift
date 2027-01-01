import Foundation
import Synchronization

/// The servers of the accounts that are signed in, for whoever has a song and looks for its server.
final class ServerDirectory: Sendable {
  private let servers = Mutex<[ServerAccount.ID: any MusicServer]>([:])

  subscript(account: ServerAccount.ID) -> (any MusicServer)? { servers.withLock { $0[account] } }
  func set(_ all: [any MusicServer]) {
    servers.withLock { $0 = Dictionary(all.map { ($0.account.id, $0) }) { $1 } }
  }

  /// The server of a song and the song's id there.
  func find(_ track: Track) -> (any MusicServer, String)? {
    guard case .server(_, let account, let item) = track.origin, let server = self[account] else { return nil }
    return (server, item)
  }
}

/// The sound of songs on music servers.
public struct ServerSongs: Sendable {
  /// What a server makes of a song that macOS cannot read, at the best quality all of them know.
  private static let fallback = 320

  let directory: ServerDirectory
  let connection: ServerConnection
  let store: SongStore

  init(directory: ServerDirectory, connection: ServerConnection, folder: URL) {
    self.directory = directory
    self.connection = connection
    store = SongStore(folder: folder, session: connection.session) { _, _ in throw StreamError.notStreamable }
  }

  /// Nil when it has to be fetched first.
  public func cached(_ track: Track) -> URL? {
    guard let (server, _) = directory.find(track) else { return nil }
    return store.cached(Self.name(track, server.account.bitrate))
  }

  public func song(_ track: Track) async throws -> SongStore.Source {
    guard let (server, item) = directory.find(track) else { throw ServerError.noAccount }
    let bitrate = server.account.bitrate
    let source = SongSource(
      length: track.length,
      address: { refusals in
        // Asking again gives the same address, and the answer is the same too.
        guard refusals == 0 else { throw StreamError.refused }
        return try server.address(of: item, bitrate: bitrate)
      },
      fetch: { folder, isReadable in
        let address = try server.address(of: item, bitrate: isReadable ? bitrate : Self.fallback)
        return try await connection.file(at: address, into: folder)
      })
    return try await store.song(Self.name(track, bitrate), from: source)
  }

  /// Another quality is another file.
  private static func name(_ track: Track, _ bitrate: Int) -> String { bitrate == 0 ? track.id : "\(track.id)-\(bitrate)" }
}

/// The covers of songs, albums and playlists on music servers, as files: what fetches one holds a secret, and the
/// system's own cache would write that down.
actor ServerCovers {
  private static let most = 4 << 20

  private let directory: ServerDirectory
  private let connection: ServerConnection
  private nonisolated let folder: URL
  private var running: [URL: Task<URL?, Never>] = [:]
  /// Not worth another try in this run.
  private var without: Set<URL> = []
  private var fetched = 0

  init(directory: ServerDirectory, connection: ServerConnection, folder: URL) {
    self.directory = directory
    self.connection = connection
    self.folder = folder
  }

  nonisolated func cached(_ reference: URL) -> URL? {
    let file = file(of: reference)
    return FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
  }

  func cover(_ reference: URL) async -> URL? {
    if let file = cached(reference) { return file }
    guard !without.contains(reference) else { return nil }
    if let task = running[reference] { return await task.value }
    let task = Task { await fetch(reference) }
    running[reference] = task
    defer { running[reference] = nil }
    return await task.value
  }

  private func fetch(_ reference: URL) async -> URL? {
    // "/account/picture", where the picture's id may have slashes of its own.
    let parts = reference.path(percentEncoded: false).split(separator: "/", maxSplits: 1)
    guard parts.count == 2, let server = directory[String(parts[0])], let request = try? server.cover(String(parts[1]))
    else { return nil }
    do {
      let (data, response) = try await connection.data(for: request, atMost: Self.most)
      guard response.mimeType?.hasPrefix("image/") == true else {
        without.insert(reference)
        return nil
      }
      let file = file(of: reference)
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try PrivateFile.write(data, to: file)
      fetched += 1
      if fetched.isMultiple(of: 50) { SongStore.trim(folder, mostSongs: 3000, mostBytes: 200 << 20) }
      return file
    } catch ServerError.gone, ServerError.tooLarge {
      without.insert(reference)
      return nil
    } catch { return nil }
  }

  func clear() {
    without = []
    try? FileManager.default.removeItem(at: folder)
  }

  private nonisolated func file(of reference: URL) -> URL {
    folder.appending(path: ServerAccount.hash(reference.absoluteString))
  }
}

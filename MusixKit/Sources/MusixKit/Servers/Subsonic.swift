import CryptoKit
import Foundation

/// A server that speaks the Subsonic API, version 1.16.1: Navidrome, Gonic, Airsonic and others.
struct Subsonic: MusicServer {
  let account: ServerAccount
  let connection: ServerConnection
  private static let perPage = 100

  static func signIn(
    address: String, username: String, password: String, connection: ServerConnection
  ) async throws -> ServerAccount {
    let salt = UUID().uuidString.replacing("-", with: "").lowercased()
    let token = Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
    var account = ServerAccount(
      kind: .subsonic, address: try ServerAccount.normalised(address, for: .subsonic), username: username, user: "",
      token: token, salt: salt)
    let server = Subsonic(account: account, connection: connection)
    do { _ = try await server.ask("ping") } catch ServerError.gone { throw ServerError.notThisKind }
    // An older server does not know this question.
    let extensions = try? await server.ask("getOpenSubsonicExtensions")["openSubsonicExtensions"]?.array
    account.takesForms = extensions?.contains { $0["name"]?.string == "formPost" } ?? false
    return account
  }

  // MARK: Requests

  private func address(_ method: String, _ parameters: [(String, String)]) throws -> (URL, String) {
    guard let url = URL(string: account.address + "/rest/" + method + ".view") else { throw ServerError.badAddress }
    let all =
      [
        ("u", account.username), ("t", account.token.value), ("s", account.salt), ("v", "1.16.1"), ("c", "Musix"),
        ("f", "json"),
      ] + parameters
    return (url, URLComponents.form(all))
  }

  private func whole(_ method: String, _ parameters: [(String, String)]) throws -> URL {
    let (url, query) = try address(method, parameters)
    guard let whole = URL(string: url.absoluteString + "?" + query) else { throw ServerError.badAddress }
    return whole
  }

  @discardableResult
  private func ask(_ method: String, _ parameters: [(String, String)] = []) async throws -> JSONValue {
    let (url, query) = try address(method, parameters)
    var request: URLRequest
    if account.takesForms {
      request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      request.httpBody = Data(query.utf8)
    } else {
      // Longer ones are cut off or refused, by the server or by what is in front of it.
      guard query.utf8.count <= 7500 else { throw ServerError.tooLarge }
      request = URLRequest(url: try whole(method, parameters))
    }
    let (data, _) = try await connection.data(for: request)
    guard let reply = (try? JSONDecoder().decode(JSONValue.self, from: data))?["subsonic-response"] else {
      throw ServerError.notThisKind
    }
    guard reply["status"]?.string == "ok" else {
      switch reply["error"]?["code"]?.count {
      case 40, 41, 42, 43, 44: throw ServerError.wrongPassword
      case 50: throw ServerError.notAllowed
      case 70: throw ServerError.gone
      default: throw ServerError.failed(reply["error"]?["message"]?.string ?? "")
      }
    }
    return reply
  }

  // MARK: Looking around

  func folders() async throws -> [ServerFolder] {
    (try await ask("getMusicFolders")["musicFolders"]?["musicFolder"]?.array ?? []).compactMap { row in
      row["id"]?.text.map { ServerFolder(id: $0, name: row["name"]?.string ?? $0) }
    }
  }

  func browse(_ what: ServerBrowse, from offset: Int) async throws -> ServerPage {
    let folder = account.folder.map { [("musicFolderId", $0)] } ?? []
    let window = [("size", "\(Self.perPage)"), ("offset", "\(offset)")]
    func paged(_ items: [ServerItem]) -> ServerPage { ServerPage(items: items, hasMore: items.count == Self.perPage) }
    switch what {
    case .albums(let order):
      let type =
        switch order {
        case .newest: "newest"
        case .recent: "recent"
        case .frequent: "frequent"
        case .byName: "alphabeticalByName"
        case .byArtist: "alphabeticalByArtist"
        }
      return paged(items(try await ask("getAlbumList2", folder + [("type", type)] + window)["albumList2"]?["album"], .album))
    case .artists:
      let letters = try await ask("getArtists", folder)["artists"]?["index"]?.array ?? []
      return ServerPage(items: letters.flatMap { items($0["artist"], .artist) })
    case .genres: return ServerPage(items: items(try await ask("getGenres")["genres"]?["genre"], .genre))
    case .genre(_, let name):
      let asked = folder + [("genre", name), ("count", "\(Self.perPage)"), ("offset", "\(offset)")]
      return paged(items(try await ask("getSongsByGenre", asked)["songsByGenre"]?["song"], .song))
    case .favourites: return ServerPage(items: items(try await ask("getStarred2", folder)["starred2"]?["song"], .song))
    case .random:
      let asked = folder + [("size", "\(Self.perPage)")]
      return ServerPage(items: items(try await ask("getRandomSongs", asked)["randomSongs"]?["song"], .song))
    case .playlists:
      return ServerPage(items: items(try await ask("getPlaylists")["playlists"]?["playlist"], .playlist))
    case .album(let id): return page(try await ask("getAlbum", [("id", id)])["album"], "song", .song)
    case .artist(let id): return page(try await ask("getArtist", [("id", id)])["artist"], "album", .album)
    case .playlist(let id): return page(try await ask("getPlaylist", [("id", id)])["playlist"], "entry", .song)
    case .search(let words, let kind):
      var asked = folder + [("query", words)]
      for other in [ServerItem.Kind.song, .album, .artist] {
        asked += [("\(other.rawValue)Count", other == kind ? "\(Self.perPage)" : "0"), ("\(other.rawValue)Offset", "\(offset)")]
      }
      return paged(items(try await ask("search3", asked)["searchResult3"]?[kind.rawValue], kind))
    }
  }

  private func page(_ found: JSONValue?, _ key: String, _ kind: ServerItem.Kind) -> ServerPage {
    var page = ServerPage(items: items(found?[key], kind))
    page.title = found?["name"]?.string
    page.artist = found?["artist"]?.string
    page.year = found?["year"]?.text
    page.isEditable = isMine(found)
    return page
  }

  private func isMine(_ playlist: JSONValue?) -> Bool {
    playlist?["owner"]?.string.map { $0.lowercased() == account.username.lowercased() } ?? false
  }

  private func items(_ rows: JSONValue?, _ kind: ServerItem.Kind) -> [ServerItem] {
    (rows?.array ?? []).compactMap { item($0, kind) }
  }

  private func item(_ row: JSONValue, _ kind: ServerItem.Kind) -> ServerItem? {
    // A genre is its name.
    guard let remote = (kind == .genre ? row["value"] : row["id"])?.text else { return nil }
    var item = ServerItem(
      account: account, remote: remote, kind: kind,
      title: row["title"]?.text ?? row["name"]?.text ?? (kind == .genre ? remote : ""))
    item.artist = row["artist"]?.string ?? row["owner"]?.string ?? ""
    item.artwork = row["coverArt"]?.text.flatMap { ServerItem.artwork(account, $0) }
    item.count = row["songCount"]?.count ?? row["albumCount"]?.count
    item.year = row["year"]?.text
    item.isStarred = row["starred"] != nil
    item.rating = row["userRating"]?.count ?? 0
    item.isEditable = kind == .playlist && isMine(row)
    guard kind == .song else { return item }
    var track = Track(
      id: item.id, origin: .server(kind: account.kind.rawValue, account: account.id, item: remote), title: item.title)
    track.artist = item.artist
    track.artistID = row["artistId"]?.text
    track.album = row["album"]?.string ?? ""
    track.albumID = row["albumId"]?.text
    track.genre = row["genre"]?.string
    track.year = item.year
    track.trackNumber = row["track"]?.count
    track.discNumber = row["discNumber"]?.count
    track.length = row["duration"]?.length
    track.artwork = item.artwork
    item.track = track
    return item
  }

  // MARK: Stars and playlists

  func starred() async throws -> Set<Track.ID> {
    Set(items(try await ask("getStarred2")["starred2"]?["song"], .song).map(\.id))
  }
  func star(_ song: String, _ isStarred: Bool) async throws { try await ask(isStarred ? "star" : "unstar", [("id", song)]) }
  func rate(_ song: String, _ rating: Int) async throws { try await ask("setRating", [("id", song), ("rating", "\(rating)")]) }

  func createPlaylist(named name: String) async throws { try await ask("createPlaylist", [("name", name)]) }
  func rename(_ playlist: String, to name: String) async throws {
    try await ask("updatePlaylist", [("playlistId", playlist), ("name", name)])
  }
  func delete(_ playlist: String) async throws { try await ask("deletePlaylist", [("id", playlist)]) }
  func add(_ songs: [String], to playlist: String) async throws {
    try await ask("updatePlaylist", [("playlistId", playlist)] + songs.map { ("songIdToAdd", $0) })
  }
  func remove(_ rows: [(index: Int, item: ServerItem)], from playlist: String) async throws {
    // From the end, for a server that takes them out one after another.
    let places = rows.map(\.index).sorted(by: >).map { ("songIndexToRemove", "\($0)") }
    try await ask("updatePlaylist", [("playlistId", playlist)] + places)
  }
  func setSongs(_ songs: [String], of playlist: String) async throws {
    try await ask("createPlaylist", [("playlistId", playlist)] + songs.map { ("songId", $0) })
  }

  // MARK: Songs

  func address(of song: String, bitrate: Int) throws -> StreamAddress {
    let quality = bitrate == 0 ? [("format", "raw")] : [("format", "mp3"), ("maxBitRate", "\(bitrate)")]
    return StreamAddress(url: try whole("stream", [("id", song)] + quality))
  }

  func cover(_ image: String) throws -> URLRequest {
    URLRequest(url: try whole("getCoverArt", [("id", image), ("size", "600")]))
  }

  func report(_ report: PlaybackReport, of song: String) async throws {
    switch report {
    case .started: try await ask("scrobble", [("id", song), ("submission", "false")])
    case .listened(let since):
      let time = Int(since.timeIntervalSince1970 * 1000)
      try await ask("scrobble", [("id", song), ("submission", "true"), ("time", "\(time)")])
    case .at, .stopped: break
    }
  }

  func queue() async throws -> ServerQueue? {
    let found = try await ask("getPlayQueue")["playQueue"]
    let tracks = items(found?["entry"], .song).compactMap(\.track)
    let current = found?["current"]?.text
    let index = tracks.firstIndex { $0.origin == .server(kind: account.kind.rawValue, account: account.id, item: current ?? "") }
    return ServerQueue(tracks: tracks, index: index ?? 0, position: index == nil ? 0 : (found?["position"]?.double ?? 0) / 1000)
  }

  func save(_ queue: [String], current: String?, position: Double) async throws {
    let place = current.map { [("current", $0), ("position", "\(Int(position * 1000))")] } ?? []
    try await ask("savePlayQueue", queue.map { ("id", $0) } + place)
  }
}

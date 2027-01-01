import Foundation

struct Jellyfin: MusicServer {
  let account: ServerAccount
  let connection: ServerConnection
  let version: String
  private static let perPage = 100
  /// Of one album or playlist.
  private static let mostAtOnce = 20_000

  /// - Parameter device: the id this Mac signed in with before, so that the server does not count it twice.
  static func signIn(
    address: String, username: String, password: String, device: String?, connection: ServerConnection, version: String
  ) async throws -> ServerAccount {
    let address = try ServerAccount.normalised(address, for: .jellyfin), device = device ?? UUID().uuidString.lowercased()
    let stranger = Jellyfin(
      account: ServerAccount(kind: .jellyfin, address: address, username: username, user: "", token: "", device: device),
      connection: connection, version: version)
    let reply: JSONValue
    do {
      reply = try await stranger.ask(
        "Users/AuthenticateByName", method: "POST", body: ["Username": .string(username), "Pw": .string(password)])
    } catch ServerError.signedOut {
      throw ServerError.wrongPassword
    } catch ServerError.gone {
      throw ServerError.notThisKind
    }
    guard let user = reply["User"]?["Id"]?.string, let token = reply["AccessToken"]?.string,
      // It goes into a header, between quotes.
      token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
    else { throw ServerError.notThisKind }
    return ServerAccount(
      kind: .jellyfin, address: address, username: reply["User"]?["Name"]?.string ?? username, user: user, token: token,
      device: device)
  }

  /// Ends the session on the server, so that the token is worth nothing any more.
  func signOut() async throws { try await ask("Sessions/Logout", method: "POST") }

  // MARK: Requests

  private var authorization: String {
    var parts = [
      "Client=\"Musix\"", "Device=\"Musix (macOS)\"", "DeviceId=\"\(account.device)\"", "Version=\"\(version)\"",
    ]
    if !account.token.value.isEmpty { parts.append("Token=\"\(account.token.value)\"") }
    return "MediaBrowser " + parts.joined(separator: ", ")
  }

  private func url(_ path: String, _ parameters: [(String, String)] = []) throws -> URL {
    let query = parameters.isEmpty ? "" : "?" + URLComponents.form(parameters)
    guard let url = URL(string: account.address + "/" + path + query) else { throw ServerError.badAddress }
    return url
  }

  @discardableResult
  private func ask(
    _ path: String, _ parameters: [(String, String)] = [], method: String = "GET", body: [String: JSONValue]? = nil
  ) async throws -> JSONValue {
    var request = URLRequest(url: try url(path, parameters))
    request.httpMethod = method
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(body)
    }
    let (data, _) = try await connection.data(for: request)
    if data.isEmpty { return .null }
    guard let reply = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw ServerError.notThisKind }
    return reply
  }

  /// An id as a part of an address.
  private func part(_ id: String) -> String { id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }

  // MARK: Looking around

  func folders() async throws -> [ServerFolder] {
    (try await ask("UserViews", [("userId", account.user)])["Items"]?.array ?? []).compactMap { row in
      guard row["CollectionType"]?.string == "music", let id = row["Id"]?.string else { return nil }
      return ServerFolder(id: id, name: row["Name"]?.string ?? id)
    }
  }

  func browse(_ what: ServerBrowse, from offset: Int) async throws -> ServerPage {
    var asked = ["SortBy": "SortName", "SortOrder": "Ascending"]
    if let folder = account.folder { asked["ParentId"] = folder }
    func rows(_ kind: ServerItem.Kind, _ more: [String: String], in path: String = "Items") async throws -> ServerPage {
      let (found, hasMore) = try await list(path, asked.merging(more) { $1 }, from: offset)
      return ServerPage(items: found.compactMap { item($0, kind) }, hasMore: hasMore)
    }
    switch what {
    case .albums(let order):
      let (by, direction) =
        switch order {
        case .newest, .recent, .frequent: ("DateCreated,SortName", "Descending")
        case .byName: ("SortName", "Ascending")
        case .byArtist: ("AlbumArtist,SortName", "Ascending")
        }
      return try await rows(.album, ["IncludeItemTypes": "MusicAlbum", "SortBy": by, "SortOrder": direction])
    case .artists: return try await rows(.artist, [:], in: "Artists/AlbumArtists")
    case .genres: return try await rows(.genre, ["IncludeItemTypes": "Audio"], in: "MusicGenres")
    case .genre(let id, _): return try await rows(.song, ["GenreIds": id, "IncludeItemTypes": "Audio"])
    case .favourites: return try await rows(.song, ["Filters": "IsFavorite", "IncludeItemTypes": "Audio"])
    case .random:
      var page = try await rows(.song, ["SortBy": "Random", "IncludeItemTypes": "Audio"])
      // The next hundred would be drawn anew, with songs that are here already.
      page.hasMore = false
      return page
    case .playlists:
      asked["ParentId"] = nil
      var page = try await rows(.playlist, ["IncludeItemTypes": "Playlist", "MediaTypes": "Audio"])
      for index in page.items.indices where !page.items[index].isEditable {
        page.items[index].isEditable = await mayEdit(page.items[index].remote)
      }
      return page
    case .search(let words, let kind):
      switch kind {
      case .artist: return try await rows(.artist, ["SearchTerm": words], in: "Artists")
      case .album: return try await rows(.album, ["SearchTerm": words, "IncludeItemTypes": "MusicAlbum"])
      default: return try await rows(.song, ["SearchTerm": words, "IncludeItemTypes": "Audio"])
      }
    case .artist(let id):
      asked["ParentId"] = nil
      var page = try await rows(
        .album, ["AlbumArtistIds": id, "IncludeItemTypes": "MusicAlbum", "SortBy": "ProductionYear,SortName"])
      page.title = try await about(id)["Name"]?.string
      return page
    case .album(let id):
      let songs = try await whole(
        "Items", ["ParentId": id, "IncludeItemTypes": "Audio", "SortBy": "ParentIndexNumber,IndexNumber,SortName"])
      let album = try await about(id)
      var page = ServerPage(items: songs.compactMap { item($0, .song) })
      page.title = album["Name"]?.string
      page.artist = album["AlbumArtist"]?.string
      page.year = album["ProductionYear"]?.text
      return page
    case .playlist(let id):
      let songs = try await whole("Playlists/\(part(id))/Items", [:])
      var page = ServerPage(items: songs.compactMap { item($0, .song) })
      page.title = try await about(id)["Name"]?.string
      page.isEditable = await mayEdit(id)
      return page
    }
  }

  private func about(_ id: String) async throws -> JSONValue {
    try await ask("Items/\(part(id))", [("userId", account.user)])
  }

  /// A playlist of somebody else's can be shared for changing it too.
  private func mayEdit(_ playlist: String) async -> Bool {
    (try? await ask("Playlists/\(part(playlist))/Users/\(part(account.user))")["CanEdit"]?.bool) ?? false
  }

  private func list(
    _ path: String, _ parameters: [String: String], from offset: Int
  ) async throws -> ([JSONValue], Bool) {
    var all = [
      "UserId": account.user, "Recursive": "true", "EnableUserData": "true", "Fields": "Genres,CanDelete,ChildCount",
      "StartIndex": "\(offset)", "Limit": "\(Self.perPage)",
    ]
    all.merge(parameters) { $1 }
    let reply = try await ask(path, all.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
    let rows = reply["Items"]?.array ?? [], end = offset + rows.count
    return (rows, !rows.isEmpty && end < Int(reply["TotalRecordCount"]?.double ?? Double(end)))
  }

  private func whole(_ path: String, _ parameters: [String: String]) async throws -> [JSONValue] {
    var rows: [JSONValue] = [], hasMore = true
    while hasMore {
      let (next, more) = try await list(path, parameters, from: rows.count)
      rows += next
      hasMore = more
      guard rows.count <= Self.mostAtOnce else { throw ServerError.tooLarge }
    }
    return rows
  }

  private func item(_ row: JSONValue, _ kind: ServerItem.Kind) -> ServerItem? {
    guard let remote = row["Id"]?.string else { return nil }
    var item = ServerItem(account: account, remote: remote, kind: kind, title: row["Name"]?.string ?? "")
    let artists = row["Artists"]?.array.compactMap(\.string) ?? []
    item.artist = artists.isEmpty ? row["AlbumArtist"]?.string ?? "" : artists.joined(separator: ", ")
    if row["ImageTags"]?["Primary"] != nil {
      item.artwork = ServerItem.artwork(account, remote)
    } else if row["AlbumPrimaryImageTag"]?.string != nil, let album = row["AlbumId"]?.string {
      item.artwork = ServerItem.artwork(account, album)
    }
    item.count = row["ChildCount"]?.count ?? row["SongCount"]?.count
    item.year = row["ProductionYear"]?.text
    item.isStarred = row["UserData"]?["IsFavorite"]?.bool ?? false
    item.isEditable = kind == .playlist && row["CanDelete"]?.bool ?? false
    item.entry = row["PlaylistItemId"]?.string
    guard kind == .song else { return item }
    var track = Track(
      id: item.id, origin: .server(kind: account.kind.rawValue, account: account.id, item: remote), title: item.title)
    track.artist = item.artist
    track.artistID = row["ArtistItems"]?.array.first?["Id"]?.string
    track.album = row["Album"]?.string ?? ""
    track.albumID = row["AlbumId"]?.string
    track.albumArtist = row["AlbumArtist"]?.string
    track.genre = row["Genres"]?.array.first?.string
    track.year = item.year
    track.trackNumber = row["IndexNumber"]?.count
    track.discNumber = row["ParentIndexNumber"]?.count
    // In ticks of 100 nanoseconds.
    track.length = row["RunTimeTicks"]?.length.map { $0 / 10_000_000 }
    track.artwork = item.artwork
    item.track = track
    return item
  }

  // MARK: Stars and playlists

  func starred() async throws -> Set<Track.ID> {
    Set(
      try await whole("Items", ["Filters": "IsFavorite", "IncludeItemTypes": "Audio"]).compactMap { item($0, .song)?.id })
  }
  func star(_ song: String, _ isStarred: Bool) async throws {
    try await ask(
      "UserFavoriteItems/\(part(song))", [("userId", account.user)], method: isStarred ? "POST" : "DELETE")
  }
  /// It only knows liked and not liked, which is its star.
  func rate(_ song: String, _ rating: Int) async throws { throw ServerError.notAllowed }

  func createPlaylist(named name: String) async throws {
    try await ask(
      "Playlists", method: "POST",
      body: [
        "Name": .string(name), "UserId": .string(account.user), "MediaType": .string("Audio"), "IsPublic": .bool(false),
      ])
  }
  func rename(_ playlist: String, to name: String) async throws {
    try await ask("Playlists/\(part(playlist))", method: "POST", body: ["Name": .string(name)])
  }
  func delete(_ playlist: String) async throws { try await ask("Items/\(part(playlist))", method: "DELETE") }
  func add(_ songs: [String], to playlist: String) async throws {
    // In the address, so not too many at once.
    for start in stride(from: 0, to: songs.count, by: 100) {
      let some = songs[start..<min(start + 100, songs.count)]
      try await ask(
        "Playlists/\(part(playlist))/Items", [("ids", some.joined(separator: ",")), ("userId", account.user)],
        method: "POST")
    }
  }
  func remove(_ rows: [(index: Int, item: ServerItem)], from playlist: String) async throws {
    let entries = rows.compactMap(\.item.entry)
    guard entries.count == rows.count else { throw ServerError.playlistChanged }
    for start in stride(from: 0, to: entries.count, by: 100) {
      let some = entries[start..<min(start + 100, entries.count)]
      try await ask(
        "Playlists/\(part(playlist))/Items", [("entryIds", some.joined(separator: ","))], method: "DELETE")
    }
  }
  func setSongs(_ songs: [String], of playlist: String) async throws {
    try await ask("Playlists/\(part(playlist))", method: "POST", body: ["Ids": .array(songs.map { .string($0) })])
  }

  // MARK: Songs

  func address(of song: String, bitrate: Int) throws -> StreamAddress {
    var asked = [("userId", account.user), ("deviceId", account.device)]
    asked +=
      bitrate == 0
      ? [("static", "true")] : [("audioCodec", "mp3"), ("container", "mp3"), ("audioBitRate", "\(bitrate * 1000)")]
    let name = bitrate == 0 ? "stream" : "stream.mp3"
    return StreamAddress(url: try url("Audio/\(part(song))/\(name)", asked), headers: ["Authorization": authorization])
  }

  func cover(_ image: String) throws -> URLRequest {
    var request = URLRequest(url: try url("Items/\(part(image))/Images/Primary", [("maxWidth", "600"), ("quality", "90")]))
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    return request
  }

  /// Its play counts come from these too, so there is nothing to say about a song that has been listened to.
  func report(_ report: PlaybackReport, of song: String) async throws {
    func tell(_ path: String, _ position: Double, _ isPaused: Bool) async throws {
      try await ask(
        path, method: "POST",
        body: [
          "ItemId": .string(song), "PositionTicks": .number((max(0, position) * 10_000_000).rounded()),
          "IsPaused": .bool(isPaused), "CanSeek": .bool(true),
          "PlayMethod": .string(account.bitrate == 0 ? "DirectPlay" : "Transcode"),
        ])
    }
    switch report {
    case .started: try await tell("Sessions/Playing", 0, false)
    case .at(let position, let isPaused): try await tell("Sessions/Playing/Progress", position, isPaused)
    case .stopped(let position): try await tell("Sessions/Playing/Stopped", position, false)
    case .listened: break
    }
  }

  func queue() async throws -> ServerQueue? { nil }
  func save(_ queue: [String], current: String?, position: Double) async throws { throw ServerError.notAllowed }
}

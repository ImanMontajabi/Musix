import Foundation

/// Where Musix 0.19.x keeps its library. Everything here is only ever read.
public struct LegacyFolders: Sendable, Equatable {
  public let data: URL
  public let cache: URL
  public let settings: URL

  /// A copy of the three, side by side, as the tests and a try-out on a scratch profile use.
  public init(copyAt root: URL) {
    data = root.appending(path: "data", directoryHint: .isDirectory)
    cache = root.appending(path: "cache", directoryHint: .isDirectory)
    settings = root.appending(path: "settings.plist")
  }

  public init(in folders: UserFolders) {
    data = folders.applicationSupport.appending(path: "Sung/sung", directoryHint: .isDirectory)
    cache = folders.caches.appending(path: "Sung/sung", directoryHint: .isDirectory)
    settings = folders.preferences.appending(path: "com.sung.sung.plist")
  }

  var library: URL { data.appending(path: "library.json") }
}

/// Makes this version's library out of a copy of 0.19.x's, which stays as it was: both can be used side by side.
///
/// What is copied is named here, item by item, because the folder also holds secrets: the Telegram session (two apps
/// on one session can get both signed out) and the ListenBrainz token. Those are asked for again instead.
public struct LegacyImport: Sendable {
  public struct Report: Codable, Sendable, Equatable {
    public var songs = 0
    public var favourites = 0
    public var playlists = 0
    public var plays = 0
    public var following = 0
    /// Rows nothing could be made of.
    public var skipped = 0
    /// Folders that could not be copied. The library itself is complete without them.
    public var notCopied: [String] = []
  }

  public enum Problem: Error, Equatable { case unreadable }

  static let folders = ["local-art", "playlist-art", "lyrics", "telegram-offline"]
  static let telegramFiles = ["sources.json", "tags.json", "offline.json", "noart.json"]

  let source: LegacyFolders
  let profile: Profile

  public init(from source: LegacyFolders, into profile: Profile) {
    self.source = source
    self.profile = profile
  }

  /// Nil when there is no old library. Run once, before this version has written a library of its own; the caller
  /// saves the result, and until it has, this can be run again.
  public func run() throws -> (Library, Report)? {
    let files = FileManager.default
    let original: Data
    do {
      // 0.19.x replaces the file whole, so this is complete even while it is running.
      original = try Data(contentsOf: source.library)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      throw Problem.unreadable
    }
    guard let value = try? JSONDecoder().decode(JSONValue.self, from: original), case .object = value else {
      throw Problem.unreadable
    }

    // Kept as it was: later versions find in it what this one has no place for yet, such as playlist versions.
    let kept = profile.data.appending(path: "imported", directoryHint: .isDirectory)
    try files.createDirectory(
      at: kept, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try PrivateFile.write(original, to: kept.appending(path: "library.json"))
    if let settings = settings() { try PrivateFile.write(settings, to: kept.appending(path: "settings.plist")) }

    var report = Report()
    for name in Self.folders where !copyFolder(name) { report.notCopied.append(name) }
    copyTelegramFiles()

    let library = library(from: value, report: &report)
    try PrivateFile.write(try JSONEncoder().encode(report), to: kept.appending(path: "report.json"))
    return (library, report)
  }

  // MARK: Files

  private func copyFolder(_ name: String) -> Bool {
    let files = FileManager.default
    let from = source.data.appending(path: name, directoryHint: .isDirectory)
    let to = profile.data.appending(path: name, directoryHint: .isDirectory)
    guard files.fileExists(atPath: from.path(percentEncoded: false)) else { return true }
    do {
      // Left by an import that did not get to its end.
      if files.fileExists(atPath: to.path(percentEncoded: false)) { try files.removeItem(at: to) }
      guard hasRoom(for: from) else { return false }
      // On one volume these are clones: gigabytes of kept songs take no time and no space.
      try files.copyItem(at: from, to: to)
      return true
    } catch {
      try? files.removeItem(at: to)
      return false
    }
  }

  private func hasRoom(for folder: URL) -> Bool {
    let keys: Set<URLResourceKey> = [.volumeIdentifierKey, .volumeAvailableCapacityForImportantUsageKey]
    guard let there = try? folder.resourceValues(forKeys: keys),
      let here = try? profile.data.resourceValues(forKeys: keys)
    else { return false }
    if let a = there.volumeIdentifier, let b = here.volumeIdentifier, a.isEqual(b) { return true }
    var size: Int64 = 0
    let contents = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
    while let file = contents?.nextObject() as? URL {
      size += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return (here.volumeAvailableCapacityForImportantUsage ?? 0) > size + 500_000_000
  }

  private func copyTelegramFiles() {
    let from = source.data.appending(path: "telegram", directoryHint: .isDirectory)
    let to = profile.data.appending(path: "telegram", directoryHint: .isDirectory)
    for name in Self.telegramFiles {
      guard let data = try? Data(contentsOf: from.appending(path: name)) else { continue }
      try? FileManager.default.createDirectory(
        at: to, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try? PrivateFile.write(data, to: to.appending(path: name))
    }
  }

  /// Without anything that sounds like a secret. 0.19.x keeps none there, and this makes sure.
  private func settings() -> Data? {
    guard let data = try? Data(contentsOf: source.settings),
      let all = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return nil }
    let kept = all.filter { key, _ in
      !["password", "token", "secret", "apikey", "session"].contains { key.lowercased().contains($0) }
    }
    return try? PropertyListSerialization.data(fromPropertyList: kept, format: .binary, options: 0)
  }

  /// 0.19.x wrote whole paths into its own folders. This is the same file in ours, if it came along.
  func localCopy(of url: URL) -> URL? {
    let parts = url.pathComponents
    guard let end = parts.indices.dropLast().last(where: { parts[$0] == "Sung" && parts[$0 + 1] == "sung" }),
      end + 2 < parts.count, !parts[(end + 2)...].contains("..")
    else { return existing(url) }
    let rest = parts[(end + 2)...].joined(separator: "/")
    if Self.folders.contains(parts[end + 2]) { return existing(profile.data.appending(path: rest)) }
    let old = source.cache.appending(path: rest)
    guard existing(old) != nil else { return nil }
    let new = profile.cache.appending(path: rest)
    if existing(new) != nil { return new }
    do {
      try FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: old, to: new)
      return new
    } catch { return nil }
  }

  private func existing(_ url: URL) -> URL? {
    // Without the "?v=…" that told 0.19.x's image cache a file had changed.
    let plain = URL(filePath: url.path(percentEncoded: false))
    return FileManager.default.fileExists(atPath: plain.path(percentEncoded: false)) ? plain : nil
  }

  // MARK: Rows

  private func library(from value: JSONValue, report: inout Report) -> Library {
    var library = Library()
    func tracks(_ rows: JSONValue?) -> [Track] {
      (rows?.array ?? []).compactMap { row in
        let track = track(row)
        if track == nil { report.skipped += 1 }
        return track
      }
    }
    library.folders = value["musicFolders"]?.array.compactMap(\.string) ?? []
    library.songs = tracks(value["localTracks"])
    library.favourites = tracks(value["favorites"])
    library.history = tracks(value["history"])
    library.lastPlayed = (value["lastPlayed"]?.object ?? [:]).compactMapValues(date)
    for id in library.history.map(\.id) where library.lastPlayed[id] == nil {
      library.lastPlayed[id] = Date(timeIntervalSince1970: 0)
    }
    library.lyricOffsets = (value["lyricOffsets"]?.object ?? [:]).compactMapValues { $0.double.map { $0 / 1000 } }

    for row in value["plays"]?.array ?? [] {
      guard let id = row["id"]?.string, let at = date(row["at"] ?? .null) else {
        report.skipped += 1
        continue
      }
      library.plays.append(
        .init(
          id: id, title: row["title"]?.string ?? "", artist: row["artist"]?.string ?? "",
          album: row["album"]?.string, length: length(row["seconds"]), at: at))
    }

    for row in value["playlists"]?.array ?? [] {
      guard let id = row["id"]?.string else {
        report.skipped += 1
        continue
      }
      var playlist = Library.Playlist(id: id, title: row["title"]?.string ?? "")
      playlist.tracks = tracks(row["tracks"])
      playlist.artwork = artwork(row["customCover"])
      playlist.isArtworkAutomatic = row["telegramCover"]?.bool ?? false
      playlist.telegramKey = row["telegramKey"]?.string
      playlist.rules = row["rules"]
      library.playlists.append(playlist)
    }

    for row in value["following"]?.array ?? [] {
      guard let id = row["id"]?.string else {
        report.skipped += 1
        continue
      }
      library.following.append(
        .init(
          id: id, title: row["title"]?.string ?? "", artwork: artwork(row["art"]),
          since: date(row["followedAt"] ?? .null) ?? .now, checked: date(row["checkedAt"] ?? .null),
          known: row["known"]?.array.compactMap(\.string) ?? [], isBaselined: row["baselined"]?.bool ?? false))
    }

    library.queue.tracks = tracks(value["queue"])
    // A row that was left out would move the place, so then there is none.
    if let index = value["index"]?.double.flatMap(Int.init(exactly:)), library.queue.tracks.indices.contains(index),
      library.queue.tracks.count == value["queue"]?.array.count
    {
      library.queue.index = index
      library.queue.position = max(0, (value["position"]?.double ?? 0) / 1000)
    }

    report.songs = library.songs.count
    report.favourites = library.favourites.count
    report.playlists = library.playlists.count
    report.plays = library.plays.count
    report.following = library.following.count
    return library
  }

  func track(_ row: JSONValue) -> Track? {
    guard let id = row["id"]?.string, let origin = origin(row) else { return nil }
    var track = Track(id: id, origin: origin, title: row["title"]?.string ?? "")
    track.artist = row["artist"]?.string ?? ""
    track.artistID = row["artistId"]?.string
    track.album = row["album"]?.string ?? ""
    track.albumID = row["albumId"]?.string
    track.albumArtist = row["albumArtist"]?.string
    track.composer = row["composer"]?.string
    track.genre = row["genre"]?.string
    track.year = row["year"]?.string ?? row["year"]?.count.map(String.init)
    track.trackNumber = row["trackNumber"]?.count
    track.discNumber = row["discNumber"]?.count
    track.length = length(row["seconds"])
    track.artwork = artwork(row["art"])
    track.motionArtwork = artwork(row["motionArt"])
    track.isExplicit = row["explicit"]?.bool ?? false
    track.isAvailable = row["available"]?.bool ?? true
    track.added = date(row["added"] ?? .null)
    track.isTitleFromFileName = row["titleFromName"]?.bool ?? false
    if let codec = row["codec"]?.string {
      track.format = .init(
        codec: codec, bitrate: row["bitrate"]?.count, sampleRate: row["sampleRate"]?.count,
        bitDepth: row["bitDepth"]?.count, channels: row["channels"]?.count)
    }
    return track
  }

  private func origin(_ row: JSONValue) -> Track.Origin? {
    switch row["source"]?.string {
    case "telegram":
      // "chat:message"; the chat's number can be negative, so only the last colon counts.
      guard let remote = row["remoteId"]?.string, let colon = remote.lastIndex(of: ":") else { return nil }
      return .telegram(chat: String(remote[..<colon]), message: String(remote[remote.index(after: colon)...]))
    case let kind? where kind == "subsonic" || kind == "jellyfin":
      guard let account = row["server"]?.string, let item = row["remoteId"]?.string else { return nil }
      return .server(kind: kind, account: account, item: item)
    default:
      if let path = row["localPath"]?.string { return .file(path: path, stamp: row["localStamp"]?.string ?? "") }
      return row["videoId"]?.string.map { .youtube(video: $0) }
    }
  }

  private func artwork(_ value: JSONValue?) -> URL? {
    guard let text = value?.string else { return nil }
    if text.hasPrefix("/") { return localCopy(of: URL(filePath: text)) }
    guard let url = URL(string: text) else { return nil }
    return url.isFileURL ? localCopy(of: url) : url
  }

  private func date(_ value: JSONValue) -> Date? { value.double.map(Date.init(timeIntervalSince1970:)) }
  private func length(_ value: JSONValue?) -> Double? { value?.double.flatMap { $0 > 0 ? $0 : nil } }
}

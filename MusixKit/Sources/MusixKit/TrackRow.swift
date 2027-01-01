import Foundation

extension Track {
  /// A song as 0.19.x and the helper write it. Nil for a row that does not say what to play.
  ///
  /// - Parameter artwork: finds the picture a field names, which for 0.19.x was in a folder of its own.
  init?(row: JSONValue, artwork: (JSONValue?) -> URL?) {
    guard let id = row["id"]?.string, let origin = Self.origin(row) else { return nil }
    self.init(id: id, origin: origin, title: row["title"]?.string ?? "")
    artist = row["artist"]?.string ?? ""
    artistID = row["artistId"]?.string
    album = row["album"]?.string ?? ""
    albumID = row["albumId"]?.string
    albumArtist = row["albumArtist"]?.string
    composer = row["composer"]?.string
    genre = row["genre"]?.string
    year = row["year"]?.string ?? row["year"]?.count.map(String.init)
    trackNumber = row["trackNumber"]?.count
    discNumber = row["discNumber"]?.count
    length = row["seconds"]?.length
    self.artwork = artwork(row["art"])
    motionArtwork = artwork(row["motionArt"])
    isExplicit = row["explicit"]?.bool ?? false
    isAvailable = row["available"]?.bool ?? true
    added = row["added"]?.date
    isTitleFromFileName = row["titleFromName"]?.bool ?? false
    if let codec = row["codec"]?.string {
      format = .init(
        codec: codec, bitrate: row["bitrate"]?.count, sampleRate: row["sampleRate"]?.count,
        bitDepth: row["bitDepth"]?.count, channels: row["channels"]?.count)
    }
  }

  private static func origin(_ row: JSONValue) -> Track.Origin? {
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

  /// A file the helper has just read.
  init?(local row: JSONValue) {
    self.init(row: row) { value in
      // Without the "?v=…" that told 0.19.x's image cache a file had changed.
      value?.string.flatMap { URL(string: $0) }.map { URL(filePath: $0.path(percentEncoded: false)) }
    }
  }
}

extension JSONValue {
  var date: Date? { double.map(Date.init(timeIntervalSince1970:)) }
  /// Zero was how 0.19.x said it did not know.
  var length: Double? { double.flatMap { $0 > 0 ? $0 : nil } }
}

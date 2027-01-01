import CryptoKit
import Foundation

/// A chat to choose music from.
public struct TelegramChat: Sendable, Hashable, Identifiable {
  public enum Kind: String, Codable, Sendable { case saved, channel, group, forum }

  public let id: String
  public let title: String
  public let kind: Kind
  /// Empty for one that is not public.
  public let username: String

  public init(id: String, title: String, kind: Kind, username: String) {
    self.id = id
    self.title = title
    self.kind = kind
    self.username = username
  }

  init?(_ row: JSONValue) {
    guard let id = row["chatId"]?.telegramID else { return nil }
    self.init(
      id: id, title: row["title"]?.string ?? "", kind: row["kind"]?.string.flatMap(Kind.init) ?? .group,
      username: row["username"]?.string ?? "")
  }
}

public struct TelegramTopic: Sendable, Hashable, Identifiable {
  public let id: String
  public let title: String

  public init(id: String, title: String) {
    self.id = id
    self.title = title
  }
}

/// A chat, or one topic of a forum, whose songs are a playlist. Written the way 0.19.x did, whose file this takes over.
public struct TelegramSource: Codable, Sendable, Hashable, Identifiable {
  /// Raised when songs are found or read differently: every source is then read in full once.
  static let currentSync = 2

  public let key: String
  public let chatId: String
  public let topicId: String
  public let title: String
  public let chatTitle: String
  public let kind: TelegramChat.Kind
  public let username: String
  public internal(set) var count = 0
  var syncedAt: Double = 0
  var lastMessageId: Int64 = 0
  var syncVersion = 0

  public var id: String { key }
  public var lastSync: Date? { syncedAt > 0 ? Date(timeIntervalSince1970: syncedAt) : nil }
  public var playlistID: Library.Playlist.ID { Self.playlistID(of: key) }
  public static func playlistID(of key: String) -> Library.Playlist.ID { "telegram:\(key)" }

  /// The newest message already known, when asking only for what came after it is enough.
  var mark: Int64? { lastMessageId > 0 && syncVersion == Self.currentSync ? lastMessageId : nil }

  public init(chat: TelegramChat, topic: TelegramTopic? = nil) {
    chatId = chat.id
    topicId = topic?.id ?? ""
    key = topic.map { "\(chat.id)/\($0.id)" } ?? chat.id
    title = topic.map { "\(chat.title) › \($0.title)" } ?? chat.title
    chatTitle = chat.title
    kind = chat.kind
    username = chat.username
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    func read<Value: Decodable>(_ key: CodingKeys, or other: Value) -> Value {
      (try? values.decode(Value.self, forKey: key)) ?? other
    }
    chatId = try values.decode(String.self, forKey: .chatId)
    let topic = read(.topicId, or: "")
    topicId = topic == "0" ? "" : topic
    key = topicId.isEmpty ? chatId : "\(chatId)/\(topicId)"
    title = read(.title, or: "")
    chatTitle = read(.chatTitle, or: title)
    kind = read(.kind, or: .group)
    username = read(.username, or: "")
    count = read(.count, or: 0)
    syncedAt = read(.syncedAt, or: 0)
    lastMessageId = read(.lastMessageId, or: 0)
    syncVersion = read(.syncVersion, or: 0)
  }
}

/// What a file said about itself when it was there. A refresh only knows what the message carried.
struct TelegramTags: Codable, Sendable, Equatable {
  var seconds: Double?
  var title: String?
  var artist: String?
}

extension Track {
  /// A song of a chat, as the helper lists it.
  init?(telegram row: JSONValue, in source: TelegramSource, account: String, learned: [Track.ID: TelegramTags] = [:]) {
    guard let message = row["messageId"]?.telegramID else { return nil }
    let id = Self.telegramID(account: account, chat: source.chatId, message: message)
    let said = row["title"]?.string ?? "", file = row["fileName"]?.string ?? "", tags = learned[id]
    let cleaned = TelegramText.clean(title: tags?.title ?? said, artist: tags?.artist ?? row["artist"]?.string ?? "")
    self.init(id: id, origin: .telegram(chat: source.chatId, message: message), title: cleaned.title)
    artist = cleaned.artist
    album = source.chatTitle
    length = tags?.seconds ?? row["seconds"]?.length
    added = row["date"]?.date
    isTitleFromFileName =
      tags?.title == nil && (said == "Untitled" || said == URL(filePath: "/" + file).deletingPathExtension().lastPathComponent)
  }

  /// The one 0.19.x gives it, which its playlists, favourites and history know it by.
  static func telegramID(account: String, chat: String, message: String) -> Track.ID {
    let digest = Insecure.SHA1.hash(data: Data("telegram:\(account)\n\(chat):\(message)".utf8))
    return "tg_" + digest.map { String(format: "%02x", $0) }.joined().prefix(24)
  }
}

extension JSONValue {
  /// Ids come as numbers and are kept as text.
  var telegramID: String? { string ?? double.flatMap { Int64(exactly: $0) }.map(String.init) }
}

extension Library {
  /// Brings the playlist of a source up to date with what a sync found.
  ///
  /// - Parameters:
  ///   - isAll: `songs` is everything there is, so what is not among them has gone, except what `keeping` names.
  ///   - isNewOnly: `songs` is only what came since last time.
  /// - Returns: false when only the new songs are known and there is no playlist to add them to: then all are needed.
  mutating func merge(
    _ songs: [Track], of source: TelegramSource, isAll: Bool, isNewOnly: Bool, keeping kept: Set<Track.ID> = []
  ) -> Bool {
    guard let index = playlists.firstIndex(where: { $0.id == source.playlistID }) else {
      if isNewOnly { return false }
      var playlist = Playlist(id: source.playlistID, title: source.title)
      playlist.tracks = songs
      playlist.telegramKey = source.key
      playlists.append(playlist)
      return true
    }
    let old = playlists[index].tracks
    let artwork = Dictionary(old.compactMap { track in track.artwork.map { (track.id, $0) } }, uniquingKeysWith: { first, _ in first })
    var songs = songs
    for place in songs.indices where songs[place].artwork == nil { songs[place].artwork = artwork[songs[place].id] }
    let found = Set(songs.map(\.id))
    playlists[index].tracks = songs + old.filter { !found.contains($0.id) && (!isAll || kept.contains($0.id)) }
    return true
  }

  /// The pictures were deleted: what named them forgets them.
  mutating func forgetTelegramArtwork() {
    func forget(_ tracks: inout [Track]) {
      for index in tracks.indices {
        if case .telegram = tracks[index].origin { tracks[index].artwork = nil }
      }
    }
    for index in playlists.indices {
      forget(&playlists[index].tracks)
      if playlists[index].telegramKey != nil, playlists[index].isArtworkAutomatic { playlists[index].artwork = nil }
    }
    forget(&favourites)
    forget(&history)
    forget(&queue.tracks)
  }

  /// Applies `body` to songs wherever they are.
  mutating func update(_ ids: Set<Track.ID>, _ body: (inout Track) -> Void) {
    func apply(_ tracks: inout [Track]) {
      for index in tracks.indices where ids.contains(tracks[index].id) { body(&tracks[index]) }
    }
    for index in playlists.indices { apply(&playlists[index].tracks) }
    apply(&favourites)
    apply(&history)
    apply(&queue.tracks)
  }
}

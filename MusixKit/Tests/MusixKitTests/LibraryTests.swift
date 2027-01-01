import CryptoKit
import Foundation
import Testing

@testable import MusixKit

/// A scratch folder with a library of 0.19.x in it, made the way 0.19.x writes one, and a new profile beside it.
private final class Scratch: Sendable {
  let root = URL.temporaryDirectory.appending(path: "musix-import-\(UUID().uuidString)", directoryHint: .isDirectory)
  var old: LegacyFolders { LegacyFolders(copyAt: root.appending(path: "old")) }
  var profile: Profile { Profile(isolatedAt: root.appending(path: "new", directoryHint: .isDirectory)) }
  var importer: LegacyImport { LegacyImport(from: old, into: profile) }
  /// Where 0.19.x believed its folders were when it wrote the paths.
  static let home = "file:///Users/somebody/Library"

  deinit { try? FileManager.default.removeItem(at: root) }

  func put(_ text: String, at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func fill() throws {
    let support = "\(Self.home)/Application%20Support/Sung/sung", caches = "\(Self.home)/Caches/Sung/sung"
    try put(
      """
      {"musicFolders":["/Music"],
       "localTracks":[{"id":"local_1","kind":"song","title":"Räv","artist":"A","album":"B","albumArtist":"AA","localPath":"/Music/Räv.flac","localStamp":"1-2","videoId":"","seconds":61.5,"trackNumber":3,"discNumber":0,"codec":"flac","bitrate":900000,"sampleRate":44100,"bitDepth":16,"channels":2,"art":"\(support)/local-art/local_1.jpg?v=17","motionArt":"","year":"1999","genre":"","available":true}],
       "favorites":[{"id":"yt1","videoId":"yt1","title":"Feather","artist":"Nujabes","albumId":"MPRE","seconds":176,"art":"https://example.com/a%20b.jpg","explicit":true},{"title":"no id"}],
       "history":[{"id":"tg_1","source":"telegram","remoteId":"-100123:45","title":"T","seconds":0,"added":1700000000,"titleFromName":true,"art":"\(caches)/telegram-art/c1/45.jpg"},{"id":"yt1","videoId":"yt1","title":"Feather"}],
       "lastPlayed":{"tg_1":1790000000},
       "plays":[{"id":"yt1","title":"Feather","artist":"Nujabes","album":null,"seconds":null,"at":1790000001}],
       "playlists":[{"id":"telegram:1","title":"Chat","telegramKey":"1","telegramCover":true,"customCover":"\(caches)/telegram-art/c1/gone.jpg","tracks":[{"id":"tg_1","source":"telegram","remoteId":"-100123:45","title":"T"}]},
                    {"id":"p2","title":"Smart","rules":{"match":"all","limit":25,"rules":[{"field":"artist"}]},"tracks":[]}],
       "following":[{"id":"UC1","title":"Nujabes","kind":"artist","followedAt":1780000000,"checkedAt":0,"baselined":true,"known":["a","b"],"art":""}],
       "lyricOffsets":{"yt1":-500},"playlistVersions":{"p2":[{"at":1}]},
       "queue":[{"id":"sub_1","source":"subsonic","server":"acc","remoteId":"77","title":"S","year":2001},{"id":"yt1","videoId":"yt1","title":"Feather"}],
       "index":1,"position":42500}
      """, at: old.library)
    try put("cover", at: old.data.appending(path: "local-art/local_1.jpg"))
    try put("song", at: old.data.appending(path: "telegram-offline/tg_1.mp3"))
    try put("words", at: old.data.appending(path: "lyrics/yt1.lrc"))
    try put("thumb", at: old.cache.appending(path: "telegram-art/c1/45.jpg"))
    for name in LegacyImport.telegramFiles { try put(name, at: old.data.appending(path: "telegram/\(name)")) }
    for secret in ["telegram/session.session", "telegram/account.json", "scrobbler/token", "runtime/bin/python3"] {
      try put("SECRET", at: old.data.appending(path: secret))
    }
    let settings = try PropertyListSerialization.data(
      fromPropertyList: ["volume": 0.5, "server.password": "SECRET", "scrobble.Token": "SECRET"] as [String: Any],
      format: .binary, options: 0)
    try settings.write(to: old.settings)
  }

  /// Every path under `folder` with its contents, size, permissions and times.
  func fingerprint(_ folder: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    let all = try #require(FileManager.default.enumerator(atPath: folder.path(percentEncoded: false)))
    for case let path as String in all {
      let file = folder.appending(path: path).path(percentEncoded: false)
      let facts = try FileManager.default.attributesOfItem(atPath: file)
      let contents = FileManager.default.contents(atPath: file).map { SHA256.hash(data: $0).description } ?? "folder"
      result[path] =
        "\(contents) \(facts[.size]!) \(facts[.posixPermissions]!) \((facts[.modificationDate] as! Date).timeIntervalSince1970)"
    }
    return result
  }
}

struct LegacyImportTests {
  @Test func theOldLibraryIsExactlyAsItWas() throws {
    let scratch = Scratch()
    try scratch.fill()
    let folder = scratch.root.appending(path: "old")
    let before = try scratch.fingerprint(folder)
    _ = try #require(try scratch.importer.run())
    _ = try #require(try scratch.importer.run())
    #expect(before.count > 15)
    #expect(try scratch.fingerprint(folder) == before)
  }

  @Test func everythingComesAcross() throws {
    let scratch = Scratch()
    try scratch.fill()
    let (library, report) = try #require(try scratch.importer.run())
    let data = scratch.profile.data

    let song = try #require(library.songs.first)
    #expect(song.origin == .file(path: "/Music/Räv.flac", stamp: "1-2"))
    #expect(song.title == "Räv" && song.length == 61.5 && song.trackNumber == 3 && song.discNumber == nil)
    #expect(song.genre == nil && song.year == "1999" && song.motionArtwork == nil)
    #expect(song.format == .init(codec: "flac", bitrate: 900_000, sampleRate: 44_100, bitDepth: 16, channels: 2))
    #expect(song.artwork?.path() == data.appending(path: "local-art/local_1.jpg").path())
    #expect(song.artwork?.query() == nil)

    let favourite = try #require(library.favourites.first)
    #expect(favourite.origin == .youtube(video: "yt1") && favourite.isExplicit && favourite.albumID == "MPRE")
    #expect(favourite.artwork?.absoluteString == "https://example.com/a%20b.jpg")

    let telegram = library.history[0]
    #expect(telegram.origin == .telegram(chat: "-100123", message: "45"))
    #expect(telegram.length == nil && telegram.isTitleFromFileName)
    #expect(telegram.artwork?.path() == scratch.profile.cache.appending(path: "telegram-art/c1/45.jpg").path())
    #expect(library.lastPlayed["tg_1"] == Date(timeIntervalSince1970: 1_790_000_000))
    #expect(library.lastPlayed["yt1"] == Date(timeIntervalSince1970: 0))

    #expect(library.plays.first?.at == Date(timeIntervalSince1970: 1_790_000_001))
    #expect(library.plays.first?.length == nil)
    #expect(library.playlists[0].telegramKey == "1" && library.playlists[0].isArtworkAutomatic)
    #expect(library.playlists[0].artwork == nil, "a cover that is gone is no cover")
    #expect(library.playlists[0].tracks.count == 1)
    #expect(library.playlists[1].rules?["limit"] == .number(25))
    #expect(library.following.first?.known == ["a", "b"])
    #expect(library.lyricOffsets == ["yt1": -0.5])
    #expect(library.queue.tracks[0].origin == .server(kind: "subsonic", account: "acc", item: "77"))
    #expect(library.queue.tracks[0].year == "2001")
    #expect(library.queue.index == 1 && library.queue.position == 42.5)
    #expect(library.folders == ["/Music"])
    #expect(report == .init(songs: 1, favourites: 1, playlists: 2, plays: 1, following: 1, skipped: 1))
    #expect(try String(contentsOf: data.appending(path: "telegram-offline/tg_1.mp3"), encoding: .utf8) == "song")
    #expect(try String(contentsOf: data.appending(path: "lyrics/yt1.lrc"), encoding: .utf8) == "words")
    // What has no place yet is still there for a later version.
    #expect(try Data(contentsOf: data.appending(path: "imported/library.json")) == Data(contentsOf: scratch.old.library))
  }

  @Test func noSecretIsCopied() throws {
    let scratch = Scratch()
    try scratch.fill()
    _ = try scratch.importer.run()
    let copied = try scratch.fingerprint(scratch.profile.data)
    #expect(copied.keys.contains("telegram/sources.json"))
    #expect(!copied.keys.contains { $0.contains("session") || $0.contains("account") || $0.hasPrefix("scrobbler") })
    #expect(!copied.keys.contains { $0.hasPrefix("runtime") })
    for path in copied.keys {
      let data = FileManager.default.contents(
        atPath: scratch.profile.data.appending(path: path).path(percentEncoded: false))
      #expect(data?.range(of: Data("SECRET".utf8)) == nil, "\(path)")
    }
    let settings = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: scratch.profile.data.appending(path: "imported/settings.plist")), format: nil)
    #expect((settings as? [String: Double]) == ["volume": 0.5])
  }

  @Test func withoutAnOldLibraryThereIsNothingToDo() throws {
    let scratch = Scratch()
    #expect(try scratch.importer.run() == nil)
    #expect(!FileManager.default.fileExists(atPath: scratch.profile.data.path(percentEncoded: false)))
  }

  @Test(arguments: ["", "{", "[]", "null", "{\"localTracks\":"])
  func aDamagedOldLibraryIsReportedNotReplacedByAnEmptyOne(text: String) throws {
    let scratch = Scratch()
    try scratch.put(text, at: scratch.old.library)
    #expect(throws: LegacyImport.Problem.unreadable) { try scratch.importer.run() }
  }

  /// Anything may be missing or of another type, as in a library from years ago.
  @Test func strangeRowsNeverStopIt() throws {
    let scratch = Scratch()
    try scratch.put(
      #"{"localTracks":[null,7,{"id":5},{"id":"x","videoId":"v","seconds":"long","title":3,"art":7}],"playlists":{"a":1},"queue":[{"id":"bad"},{"id":"y","videoId":"y"}],"index":1}"#,
      at: scratch.old.library)
    let (library, report) = try #require(try scratch.importer.run())
    #expect(library.songs.map(\.id) == ["x"] && library.songs[0].title == "" && library.songs[0].length == nil)
    #expect(report.skipped == 4)
    #expect(library.queue.tracks.map(\.id) == ["y"] && library.queue.index == nil, "the place would be another song's")
  }

  @Test func aPathCannotLeadOutOfTheFolders() {
    let scratch = Scratch()
    let url = URL(filePath: "/Users/x/Library/Caches/Sung/sung/../../../../etc/hosts")
    #expect(scratch.importer.localCopy(of: url)?.path().hasPrefix(scratch.root.path()) != true)
  }
}

struct LibraryFileTests {
  @Test func whatIsSavedIsReadBack() throws {
    let scratch = Scratch()
    try scratch.fill()
    let (library, _) = try #require(try scratch.importer.run())
    let file = LibraryFile(profile: scratch.profile)
    #expect(try file.load() == nil)
    try file.save(library)
    #expect(try file.load() == library)
    let permissions = try FileManager.default.attributesOfItem(atPath: file.url.path(percentEncoded: false))
    #expect(permissions[.posixPermissions] as? Int == 0o600)
    try file.save(Library())
    #expect(try file.load() == Library())
    let names = try FileManager.default.contentsOfDirectory(atPath: scratch.profile.data.path(percentEncoded: false))
    #expect(!names.contains { $0.hasPrefix(".library") }, "a temporary file was left behind")
  }

  @Test func aDamagedOrNewerFileIsAnErrorNotAnEmptyLibrary() throws {
    let scratch = Scratch()
    let file = LibraryFile(profile: scratch.profile)
    try scratch.put("{\"version\":1", at: file.url)
    #expect(throws: LibraryFile.Problem.unreadable) { try file.load() }
    try scratch.put("{\"version\":99}", at: file.url)
    #expect(throws: LibraryFile.Problem.tooNew(99)) { try file.load() }
  }
}

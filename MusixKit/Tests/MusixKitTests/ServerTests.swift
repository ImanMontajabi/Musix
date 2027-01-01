import Foundation
import Testing

@testable import MusixKit

@MainActor
private final class Setup {
  let profile = Profile(isolatedAt: .temporaryDirectory.appending(path: "musix-servers-\(UUID().uuidString)"))
  private(set) lazy var servers = Servers(profile: profile, version: "1")
  nonisolated let folder: URL

  init() { folder = profile.data.deletingLastPathComponent() }
  deinit { try? FileManager.default.removeItem(at: folder) }

  func again() async -> Servers {
    let servers = Servers(profile: profile, version: "1")
    await servers.start()
    return servers
  }
  func until(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<600 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }
  /// Everything in the profile that holds `text`.
  func files(holding text: String) -> [String] {
    let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
    return (all?.allObjects as? [URL] ?? []).filter { (try? Data(contentsOf: $0))?.range(of: Data(text.utf8)) != nil }
      .map(\.lastPathComponent)
  }
}

private enum Fake {
  static func ok(_ inside: String = "") -> ApiServer.Answer {
    .json(#"{"subsonic-response":{"status":"ok","version":"1.16.1"\#(inside.isEmpty ? "" : ",")\#(inside)}}"#)
  }
  static func song(_ id: Int, _ more: String = "") -> String {
    #"{"id":"\#(id)","title":"Song \#(id)","artist":"A","album":"B","duration":12,"coverArt":"al-1"\#(more)}"#
  }

  /// A small Subsonic server.
  static let subsonic: @Sendable (ApiServer.Request) -> ApiServer.Answer = { request in
    switch request.path.split(separator: "/").last {
    case "ping.view": return ok()
    case "getOpenSubsonicExtensions.view": return ok(#""openSubsonicExtensions":[{"name":"formPost","versions":[1]}]"#)
    case "getStarred2.view": return ok(#""starred2":{"song":[\#(song(2, #","starred":"2026-01-01""#))]}"#)
    case "getPlaylists.view":
      return ok(#""playlists":{"playlist":[{"id":"p","name":"Mine","owner":"Ada"},{"id":"q","name":"Not","owner":"bob"}]}"#)
    case "getPlaylist.view":
      return ok(#""playlist":{"id":"p","name":"Mine","owner":"ada","entry":[\#(song(1)),\#(song(2)),\#(song(1))]}"#)
    case "getAlbumList2.view":
      let from = Int(request["offset"] ?? "") ?? 0, rows = (from..<min(from + 100, 130)).map { #"{"id":"a\#($0)","name":"N"}"# }
      return ok(#""albumList2":{"album":[\#(rows.joined(separator: ","))]}"#)
    case "getCoverArt.view": return .init(type: "image/jpeg", body: Data([1, 2, 3]))
    case "stream.view": return .init(type: "audio/mpeg", body: Fixture.data("song.mp3"))
    default: return ok()
    }
  }

  static let jellyfin: @Sendable (ApiServer.Request) -> ApiServer.Answer = { request in
    guard request.path == "/Users/AuthenticateByName" || request.headers["authorization"]?.contains("Token=\"t0ken\"") == true
    else { return .status(401) }
    switch (request.method, request.path) {
    case (_, "/Users/AuthenticateByName"):
      return request.json["Pw"]?.string == "right"
        ? .json(#"{"User":{"Id":"u1","Name":"Ada"},"AccessToken":"t0ken"}"#) : .status(401)
    case ("GET", "/Playlists/p1/Items"):
      let rows = ["x", "y", "x"].enumerated().map { #"{"Id":"\#($1)","Name":"\#($1)","PlaylistItemId":"e\#($0)"}"# }
      return .json(#"{"Items":[\#(rows.joined(separator: ","))],"TotalRecordCount":3}"#)
    case ("GET", "/Items/p1"): return .json(#"{"Id":"p1","Name":"Mine"}"#)
    case ("GET", "/Playlists/p1/Users/u1"): return .json(#"{"CanEdit":true}"#)
    case ("GET", "/Items"):
      if request["IncludeItemTypes"] == "Playlist" {
        return .json(#"{"Items":[{"Id":"p1","Name":"Mine","CanDelete":false}],"TotalRecordCount":1}"#)
      }
      return .json(
        #"{"Items":[{"Id":"x","Name":"X","Artists":["A","B"],"RunTimeTicks":1234500000,"ImageTags":{},"AlbumId":"al","AlbumPrimaryImageTag":"z","UserData":{"IsFavorite":true}}],"TotalRecordCount":1}"#)
    default: return .init(status: 204)
    }
  }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct ServerTests {
  @Test(arguments: [
    ("music.example.com", "https://music.example.com"), (" HTTP://Nas.local:4533/ ", "http://nas.local:4533"),
    ("https://a.b/music/rest/", "https://a.b/music"), ("http://192.168.1.5:4533//", "http://192.168.1.5:4533"),
  ]) func anAddressIsMadeRegular(typed: String, address: String) throws {
    #expect(try ServerAccount.normalised(typed, for: .subsonic) == address)
  }

  @Test(arguments: ["", "ftp://a", "https://", "https://me:secret@a.b", "https://a.b/?x=1", "a b"])
  func whatIsNoAddressIsRefused(typed: String) {
    #expect(throws: ServerError.badAddress) { try ServerAccount.normalised(typed, for: .subsonic) }
  }

  /// An imported library refers to its songs and covers this way.
  @Test func theIDsAreThoseOfTheOldVersion() {
    let account = ServerAccount(kind: .subsonic, address: "http://127.0.0.1:4533", username: "ada", user: "", token: "t")
    #expect(account.id == ServerAccount.hash("http://127.0.0.1:4533\nada"))
    #expect(ServerAccount.hash("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let item = ServerItem(account: account, remote: "77", kind: .song, title: "")
    #expect(item.id == "sub_" + ServerAccount.hash(account.id + "\nsong\n77"))
    #expect(ServerItem.artwork(account, "al-1")?.absoluteString == "sungcover://account/\(account.id)/al-1")
  }

  @Test func subsonicSignsInWithoutEverSendingOrKeepingThePassword() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.subsonic)
    try await setup.servers.signIn(to: .subsonic, address: server.address, username: " ada ", password: "pass-word+1")
    let account = try #require(setup.servers.accounts.first)
    #expect(account.username == "ada" && account.takesForms)
    #expect(setup.servers.starred.count == 1)
    #expect(setup.servers.playlists[account.id]?.map(\.title) == ["Mine"], "the other one is somebody else's")
    for request in server.requests {
      #expect(request["u"] == "ada" && request["t"]?.count == 32 && request["p"] == nil)
      #expect(!request.query.values.joined().contains("pass-word+1"))
    }
    // With the extension, the secrets are not in the address either.
    #expect(server.requests.last?.method == "POST")
    #expect(setup.files(holding: "pass-word+1").isEmpty)
    #expect(setup.files(holding: account.token.value) == ["accounts.json"])
    let file = setup.folder.appending(path: "data/servers/accounts.json").path(percentEncoded: false)
    #expect(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)
    #expect(!"\(account)".contains(account.token.value) && !String(reflecting: account).contains(account.token.value))

    let later = await setup.again()
    #expect(later.accounts == setup.servers.accounts)
    #expect(try await later.browse(.playlists, on: account.id).items.count == 2)
  }

  @Test func whatGoesWrongSaysWhat() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.subsonic)
    func signIn(_ kind: ServerKind = .subsonic) async throws {
      try await setup.servers.signIn(to: kind, address: server.address, username: "ada", password: "wrong")
    }
    server.change { _ in .json(#"{"subsonic-response":{"status":"failed","error":{"code":40,"message":"no"}}}"#) }
    await #expect(throws: ServerError.wrongPassword) { try await signIn() }
    server.change { _ in .init(type: "text/html", body: Data("<html>".utf8)) }
    await #expect(throws: ServerError.notThisKind) { try await signIn() }
    server.change { _ in .status(404) }
    await #expect(throws: ServerError.notThisKind) { try await signIn() }
    await #expect(throws: ServerError.notThisKind) { try await signIn(.jellyfin) }
    server.change { _ in .status(502) }
    await #expect(throws: ServerError.unreachable) { try await signIn() }
    server.change(Fake.jellyfin)
    await #expect(throws: ServerError.wrongPassword) { try await signIn(.jellyfin) }
    await #expect(throws: ServerError.unreachable) {
      try await setup.servers.signIn(to: .subsonic, address: "http://127.0.0.1:9", username: "a", password: "b")
    }
    #expect(setup.servers.accounts.isEmpty && setup.files(holding: "accounts").isEmpty)
  }

  @Test(arguments: ServerKind.allCases) func secretsAreNotSentOnToAnotherServer(kind: ServerKind) async throws {
    let setup = Setup(), other = try await ApiServer(Fake.subsonic), elsewhere = other.address
    let server = try await ApiServer { _ in .init(status: 302, headers: ["Location": elsewhere + "/"]) }
    await #expect(throws: ServerError.movedElsewhere) {
      try await setup.servers.signIn(to: kind, address: server.address, username: "ada", password: "x")
    }
    #expect(other.requests.isEmpty)

    server.change(kind == .subsonic ? Fake.subsonic : Fake.jellyfin)
    try await setup.servers.signIn(to: kind, address: server.address, username: "ada", password: "right")
    let account = setup.servers.accounts[0]
    let what = kind == .subsonic ? ServerBrowse.playlist("p") : .favourites
    let track = try #require(try await setup.servers.browse(what, on: account.id).items.first?.track)
    server.change { _ in .init(status: 302, headers: ["Location": elsewhere + "/song"]) }
    await #expect(throws: (any Error).self) { try await setup.servers.songs.song(track) }
    let artwork = try #require(track.artwork)
    #expect(await setup.servers.cover(artwork) == nil)
    #expect(other.requests.isEmpty)
  }

  @Test func longListsComeInParts() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.subsonic)
    try await setup.servers.signIn(to: .subsonic, address: server.address, username: "ada", password: "x")
    let id = setup.servers.accounts[0].id
    let first = try await setup.servers.browse(.albums(.newest), on: id)
    #expect(first.items.count == 100 && first.hasMore)
    let second = try await setup.servers.browse(.albums(.newest), on: id, from: 100)
    #expect(second.items.count == 30 && !second.hasMore && second.items[0].remote == "a100")
  }

  @Test func aSongIsStreamedAndThenKept() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.subsonic)
    try await setup.servers.signIn(to: .subsonic, address: server.address, username: "ada", password: "x")
    let id = setup.servers.accounts[0].id
    let track = try #require(try await setup.servers.browse(.playlist("p"), on: id).items.first?.track)
    let songs = setup.servers.songs
    #expect(songs.cached(track) == nil)
    guard case .stream(let stream) = try await songs.song(track) else {
      Issue.record("it was not streamed")
      return
    }
    // The file cannot know, so it is what the server said.
    #expect(stream.length == 12)
    #expect(await setup.until { songs.cached(track) != nil })
    let asked = server.requests.count
    guard case .file = try await songs.song(track) else {
      Issue.record("it was not kept")
      return
    }
    #expect(server.requests.count == asked)
    // Another quality is another file, and somebody who has signed out has none.
    setup.servers.setBitrate(128, of: id)
    #expect(songs.cached(track) == nil)
    _ = try await songs.song(track)
    #expect(server.requests.last?["maxBitRate"] == "128")
    await setup.servers.signOut(id)
    await #expect(throws: ServerError.noAccount) { try await songs.song(track) }
    #expect(!FileManager.default.fileExists(atPath: setup.folder.appending(path: "cache/server-audio").path(percentEncoded: false)))
  }

  /// Ogg Vorbis, for one.
  @Test func whatMacOSCannotReadIsAskedForAsMP3() async throws {
    let setup = Setup(), server = try await ApiServer { request in
      guard request.path.hasSuffix("stream.view") else { return Fake.subsonic(request) }
      return request["format"] == "raw"
        ? .init(type: "audio/ogg", body: Data(repeating: 7, count: 50_000)) : .init(type: "audio/mpeg", body: Fixture.data("song.mp3"))
    }
    try await setup.servers.signIn(to: .subsonic, address: server.address, username: "ada", password: "x")
    let track = try #require(try await setup.servers.browse(.playlist("p"), on: setup.servers.accounts[0].id).items.first?.track)
    guard case .file(let file) = try await setup.servers.songs.song(track) else {
      Issue.record("it was streamed")
      return
    }
    #expect(try Data(contentsOf: file) == Fixture.data("song.mp3"))
    #expect(server.requests.last?["format"] == "mp3")
  }

  @Test func whatIsNoSongIsNotKept() async throws {
    let setup = Setup(), server = try await ApiServer { request in
      request.path.hasSuffix("stream.view") ? Fake.ok(#""x":"\#(String(repeating: "no", count: 900))""#) : Fake.subsonic(request)
    }
    try await setup.servers.signIn(to: .subsonic, address: server.address, username: "ada", password: "x")
    let track = try #require(try await setup.servers.browse(.playlist("p"), on: setup.servers.accounts[0].id).items.first?.track)
    await #expect(throws: StreamError.refused) { try await setup.servers.songs.song(track) }
    #expect(setup.servers.songs.cached(track) == nil)
  }

  @Test func coversAreKeptWithoutTheSecret() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.subsonic)
    try await setup.servers.signIn(to: .subsonic, address: server.address, username: "ada", password: "x")
    let artwork = try #require(try await setup.servers.browse(.playlist("p"), on: setup.servers.accounts[0].id).items[0].artwork)
    #expect(Servers.isReference(artwork) && setup.servers.cachedCover(artwork) == nil)
    async let one = setup.servers.cover(artwork)
    async let two = setup.servers.cover(artwork)
    #expect(await one == two)
    #expect(await one.flatMap { try? Data(contentsOf: $0) } == Data([1, 2, 3]))
    #expect(setup.servers.cachedCover(artwork) != nil)
    #expect(server.requests.filter { $0.path.hasSuffix("getCoverArt.view") }.count == 1)
    #expect(setup.files(holding: setup.servers.accounts[0].token.value) == ["accounts.json"])
  }

  @Test func aPlaylistThatHasChangedIsLeftAlone() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.subsonic), servers = setup.servers
    try await servers.signIn(to: .subsonic, address: server.address, username: "ada", password: "x")
    let id = servers.accounts[0].id, playlist = try #require(servers.playlists[id]?.first)
    let shown = try await servers.browse(.playlist("p"), on: id).items
    await servers.remove([0, 2], of: shown, from: playlist)
    let asked = try #require(server.requests.last { $0.path.hasSuffix("updatePlaylist.view") })
    #expect(asked.query["songIndexToRemove"] == ["2", "0"] && servers.notice == nil)
    await servers.setOrder([shown[1], shown[0], shown[2]], of: playlist, shown: shown)
    #expect(server.requests.last { $0.path.hasSuffix("createPlaylist.view") }?.query["songId"] == ["2", "1", "1"])

    let before = server.requests.filter { $0.path.hasSuffix("updatePlaylist.view") }.count
    await servers.remove([0], of: Array(shown.dropLast()), from: playlist)
    #expect(servers.notice == .playlistChanged)
    #expect(server.requests.filter { $0.path.hasSuffix("updatePlaylist.view") }.count == before)
  }

  @Test func jellyfinIsSpokenToInItsOwnWay() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.jellyfin), servers = setup.servers
    try await servers.signIn(to: .jellyfin, address: server.address, username: "ada", password: "right")
    let account = try #require(servers.accounts.first)
    #expect(account.id == ServerAccount.hash(server.address + "\nu1") && account.username == "Ada")
    #expect(setup.files(holding: "right").isEmpty)
    let song = try #require(try await servers.browse(.favourites, on: account.id).items.first)
    #expect(song.track?.artist == "A, B" && song.track?.length == 123.45)
    #expect(song.artwork?.absoluteString == "sungcover://jellyfin/\(account.id)/al")
    #expect(servers.starred == [song.id])
    let track = try #require(song.track)
    #expect(!servers.canRate(track))

    let playlist = try #require(servers.playlists[account.id]?.first, "shared for changing it")
    let shown = try await servers.browse(.playlist("p1"), on: account.id).items
    await servers.remove([2], of: shown, from: playlist)
    #expect(server.requests.last { $0.method == "DELETE" }?["entryIds"] == "e2")

    servers.report(.started, of: track)
    servers.report(.at(30, isPaused: true), of: track)
    servers.report(.stopped(at: 31.5), of: track)
    await servers.finishReports()
    let told = server.requests.filter { $0.path.hasPrefix("/Sessions/") }
    #expect(told.map(\.path) == ["/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"])
    #expect(told[1].json["IsPaused"]?.bool == true && told[2].json["PositionTicks"]?.double == 315_000_000)
    servers.setReportsPlays(false, of: account.id)
    servers.report(.started, of: track)
    await servers.finishReports()
    #expect(server.requests.filter { $0.path.hasPrefix("/Sessions/") }.count == 3)

    await servers.signOut(account.id)
    #expect(server.requests.last?.path == "/Sessions/Logout" && servers.accounts.isEmpty)
  }

  @Test func aServerThatHangsDoesNotHoldUpQuitting() async throws {
    let setup = Setup(), server = try await ApiServer(Fake.jellyfin), servers = setup.servers
    try await servers.signIn(to: .jellyfin, address: server.address, username: "ada", password: "right")
    let track = try #require(try await servers.browse(.favourites, on: servers.accounts[0].id).items.first?.track)
    server.change { _ in
      Thread.sleep(forTimeInterval: 15)
      return .status(204)
    }
    for _ in 0..<5 { servers.report(.started, of: track) }
    let began = ContinuousClock.now
    await servers.finishReports()
    #expect(ContinuousClock.now - began < .seconds(8))
  }
}

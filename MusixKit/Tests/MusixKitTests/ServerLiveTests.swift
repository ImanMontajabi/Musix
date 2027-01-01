import Foundation
import Testing

@testable import MusixKit

/// The same against the real thing, started by `tests/servers_fixture.py`:
///
///     tests/servers_fixture.py --navidrome … --jellyfin … --output … -- swift test --package-path MusixKit --filter ServerLiveTests
private struct Live: CustomTestStringConvertible {
  let kind: ServerKind
  let address, username, password: String
  var testDescription: String { kind.name }

  static let all = [(ServerKind.subsonic, "MUSIX_TEST_NAVIDROME"), (.jellyfin, "MUSIX_TEST_JELLYFIN")].compactMap { kind, name in
    ProcessInfo.processInfo.environment[name].map { value in
      let words = value.split(separator: " ").map(String.init)
      return Live(kind: kind, address: words[0], username: words[1], password: words[2])
    }
  }
}

@MainActor @Suite(.enabled(if: !Live.all.isEmpty), .serialized, .timeLimit(.minutes(2)))
struct ServerLiveTests {
  @Test(arguments: Live.all) private func everythingWorks(live: Live) async throws {
    let root = URL.temporaryDirectory.appending(path: "musix-live-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let servers = Servers(profile: Profile(isolatedAt: root), version: "1")
    await #expect(throws: ServerError.wrongPassword) {
      try await servers.signIn(to: live.kind, address: live.address, username: live.username, password: "wrong")
    }
    try await servers.signIn(to: live.kind, address: live.address, username: live.username, password: live.password)
    let id = try #require(servers.accounts.first?.id)
    #expect(try await servers.folders(of: id).count == 1)

    // Looking around.
    let albums = try await servers.browse(.albums(.byName), on: id).items
    #expect(albums.map(\.title) == ["Album 0", "Album 1", "Album 2"])
    for order in ServerBrowse.AlbumOrder.all(for: live.kind) { _ = try await servers.browse(.albums(order), on: id) }
    let album = try await servers.browse(.album(albums[0].remote), on: id)
    #expect(album.title == "Album 0" && album.artist == "Artist 0" && album.year == "2020")
    #expect(album.items.map(\.title) == (0..<4).map { "Song \($0)" })
    let first = try #require(album.items[0].track)
    #expect(first.artist == "Artist 0" && first.album == "Album 0" && first.trackNumber == 1)
    #expect(first.length.map { abs($0 - 30) < 1 } == true)
    let artists = try await servers.browse(.artists, on: id).items
    #expect(artists.map(\.title) == ["Artist 0", "Artist 1"])
    #expect(try await servers.browse(.artist(artists[0].remote), on: id).items.map(\.title).sorted() == ["Album 0", "Album 1"])
    let genres = try await servers.browse(.genres, on: id).items
    let genre = try #require(genres.first { $0.title == "Genre 1" })
    #expect(try await servers.browse(.genre(remote: genre.remote, name: genre.title), on: id).items.count == 4)
    #expect(try await servers.browse(.random, on: id).items.count == 12)
    #expect(try await servers.browse(.search("Song 7", .song), on: id).items.contains { $0.title == "Song 7" })
    #expect(try await servers.browse(.search("Album 2", .album), on: id).items.contains { $0.title == "Album 2" })
    #expect(try await servers.browse(.search("Artist 1", .artist), on: id).items.contains { $0.title == "Artist 1" })

    // Covers.
    let reference = try #require(first.artwork), cover = try #require(await servers.cover(reference))
    #expect(try Data(contentsOf: cover).count > 100)

    // Stars and ratings.
    await servers.star([first], true)
    #expect(try await servers.browse(.favourites, on: id).items.map(\.id) == [first.id])
    await servers.star([first], false)
    #expect(try await servers.browse(.favourites, on: id).items.isEmpty && servers.starred.isEmpty)
    if servers.canRate(first) {
      await servers.rate([first], 4)
      servers.forgetRatings()
      _ = try await servers.browse(.album(albums[0].remote), on: id)
      #expect(servers.ratings[first.id] == 4)
    }

    // Playlists.
    await servers.createPlaylist(named: "  Öl & Wasser + 1  ", on: id)
    var playlist = try #require(servers.playlists[id]?.first)
    #expect(playlist.title == "Öl & Wasser + 1")
    let songs = album.items.compactMap(\.track)
    await servers.add(songs + [songs[0]], to: playlist)
    func shown() async throws -> [ServerItem] { try await servers.browse(.playlist(playlist.remote), on: id).items }
    var rows = try await shown()
    #expect(servers.notice == nil)
    if rows.count == 5 { #expect(rows.map(\.title) == ["Song 0", "Song 1", "Song 2", "Song 3", "Song 0"]) }
    #expect(rows.count >= 4)
    await servers.remove([1], of: rows, from: playlist)
    #expect(try await shown().map(\.title) == (rows[..<1] + rows[2...]).map(\.title))
    rows = try await shown()
    await servers.setOrder(rows.reversed(), of: playlist, shown: rows)
    #expect(try await shown().map(\.title) == rows.reversed().map(\.title))
    await servers.rename(playlist, to: "Other")
    playlist = try #require(servers.playlists[id]?.first)
    #expect(playlist.title == "Other" && servers.notice == nil)
    #expect(await servers.delete(playlist) && servers.playlists[id] == [])

    // Every format, each to its end, and the long one before it is there.
    let all = try await servers.browse(.search("Song", .song), on: id).items.compactMap(\.track)
    #expect(all.count == 12)
    for track in all {
      let source = try await servers.songs.song(track), expected = try #require(track.length)
      switch source {
      case .stream(let stream):
        #expect(abs(stream.length - expected) < 0.2, "\(track.title)")
        if track.title == "Song 7" { #expect(stream.portion < 1, "it was whole already") }
      case .file(let file):
        #expect(track.title == "Song 4", "\(track.title) was not streamed")
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
      }
    }
    servers.setBitrate(128, of: id)
    guard case .file(let small) = try await servers.songs.song(first) else {
      Issue.record("a song the server converts has no size, so it cannot be streamed")
      return
    }
    #expect(try Data(contentsOf: small).count < 600_000)
    servers.setBitrate(0, of: id)

    // What is played.
    servers.report(.started, of: first)
    servers.report(.at(10, isPaused: false), of: first)
    servers.report(.listened(since: .now), of: first)
    servers.report(.stopped(at: 29), of: first)
    await servers.finishReports()
    if live.kind == .subsonic {
      #expect(try await servers.browse(.albums(.recent), on: id).items.first?.title == "Album 0")
    } else {
      let account = servers.accounts[0]
      let server = Jellyfin(account: account, connection: ServerConnection(network: .system), version: "1")
      let headers = try server.address(of: "", bitrate: 0).headers
      var request = URLRequest(
        url: try #require(URL(string: "\(live.address)/Items?userId=\(account.user)&recursive=true&filters=IsPlayed&includeItemTypes=Audio")))
      request.allHTTPHeaderFields = headers
      let reply = try JSONDecoder().decode(JSONValue.self, from: try await URLSession.shared.data(for: request).0)
      #expect(reply["Items"]?.array.map { $0["Name"]?.string } == ["Song 0"])
    }

    if Servers.keepsQueues(live.kind) {
      #expect(await servers.save(songs, current: songs[2], position: 12.5, to: id))
      let queue = try #require(await servers.queue(of: id))
      #expect(queue.tracks.map(\.id) == songs.map(\.id) && queue.index == 2 && queue.position == 12.5)
    }
    #expect(servers.notice == nil)

    let token = try #require(servers.accounts.first)
    await servers.signOut(id)
    if live.kind == .jellyfin {
      let old = Jellyfin(account: token, connection: ServerConnection(network: .system), version: "1")
      await #expect(throws: ServerError.signedOut) { try await old.folders() }
    }
  }
}

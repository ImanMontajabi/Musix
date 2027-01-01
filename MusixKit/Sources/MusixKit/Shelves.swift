import Foundation

/// The library's songs by album and by artist.
public struct Shelves: Sendable, Equatable {
  public struct Album: Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String
    public var year: String?
    public var artwork: URL?
    public var tracks: [Track]
  }

  public struct Artist: Sendable, Hashable, Identifiable {
    public var id: String { name.lowercased() }
    public let name: String
    public var artwork: URL?
    public var tracks: [Track]
  }

  public private(set) var albums: [Album] = []
  public private(set) var artists: [Artist] = []

  public init() {}

  public init(of tracks: [Track]) {
    var albums: [String: Album] = [:]
    var artists: [String: Artist] = [:]
    for track in tracks {
      if !track.artist.isEmpty {
        let key = track.artist.lowercased()
        artists[key, default: Artist(name: track.artist, tracks: [])].tracks.append(track)
        if artists[key]?.artwork == nil { artists[key]?.artwork = track.artwork }
      }
      guard !track.album.isEmpty else { continue }
      // Two albums can share a title. A compilation has one album artist and many artists.
      let artist = track.albumArtist ?? track.artist
      let key = "\(track.album.lowercased())\u{1f}\(artist.lowercased())"
      albums[key, default: Album(id: key, title: track.album, artist: artist, tracks: [])].tracks.append(track)
      if albums[key]?.artwork == nil { albums[key]?.artwork = track.artwork }
      if albums[key]?.year == nil { albums[key]?.year = track.year }
    }
    self.albums = albums.values.map { album in
      var album = album
      album.tracks.sort {
        ($0.discNumber ?? 1, $0.trackNumber ?? .max) < ($1.discNumber ?? 1, $1.trackNumber ?? .max)
      }
      return album
    }.sorted { Self.isOrdered($0.title, $0.artist, $1.title, $1.artist) }
    self.artists = artists.values.sorted { Self.isOrdered($0.name, "", $1.name, "") }
  }

  /// As a person would order them: "Track 2" before "Track 10", and accents where they belong.
  private static func isOrdered(_ a: String, _ thenA: String, _ b: String, _ thenB: String) -> Bool {
    let order = a.localizedStandardCompare(b)
    return order == .orderedSame ? thenA.localizedStandardCompare(thenB) == .orderedAscending : order == .orderedAscending
  }
}

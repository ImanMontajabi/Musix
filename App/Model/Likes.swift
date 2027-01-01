import MusixKit

/// The heart of a song: for one on a music server that is the server's own star, for all others this library's.
@MainActor
struct Likes {
  let library: LibraryModel
  let servers: Servers

  func contains(_ track: Track) -> Bool {
    servers.reachable([track]).isEmpty ? library.favouriteIDs.contains(track.id) : servers.starred.contains(track.id)
  }

  func set(_ isLiked: Bool, _ tracks: [Track]) {
    let there = servers.reachable(tracks), ids = Set(there.map(\.id))
    let here = tracks.filter { !ids.contains($0.id) }
    if !here.isEmpty { library.setFavourite(isLiked, here) }
    if !there.isEmpty { Task { await servers.star(there, isLiked) } }
  }
}

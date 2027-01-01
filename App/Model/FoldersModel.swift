import Foundation
import MusixKit
import Observation

/// Brings the songs in the user's own folders into the library, and keeps them in step.
@MainActor @Observable
final class FoldersModel {
  enum State: Equatable {
    case idle
    case looking
    case reading(done: Int, of: Int)
    case failed(String)
  }

  private(set) var state = State.idle
  var isBusy: Bool {
    switch state {
    case .looking, .reading: true
    case .idle, .failed: false
    }
  }

  private let library: LibraryModel
  private let folders: MusicFolders

  init(library: LibraryModel, folders: MusicFolders) {
    self.library = library
    self.folders = folders
  }

  func add(_ urls: [URL]) async {
    let paths = urls.map { $0.path(percentEncoded: false) }.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    library.change { library in
      for path in paths where !library.folders.contains(path) { library.folders.append(path) }
    }
    await rescan()
  }

  /// Its songs leave the library with it. The files stay where they are.
  func remove(_ folder: String) {
    library.change { library in
      library.folders.removeAll { $0 == folder }
      let others = library.folders
      library.songs.removeAll { track in
        guard let path = track.path, path.hasPrefix(folder + "/") else { return false }
        return !others.contains { path.hasPrefix($0 + "/") }
      }
    }
  }

  func rescan() async {
    guard !isBusy, !library.library.folders.isEmpty else { return }
    state = .looking
    do {
      var known: [String: String] = [:]
      for track in library.library.songs { if case .file(let path, let stamp) = track.origin { known[path] = stamp } }
      let changes = try await folders.changes(in: library.library.folders, known: known)
      let missing = Set(changes.missing)
      if !missing.isEmpty {
        library.change { $0.songs.removeAll { track in track.path.map(missing.contains) ?? false } }
      }
      try await read(changes.files)
      state = .idle
    } catch {
      state = .failed((error as? HelperError)?.text ?? error.localizedDescription)
    }
  }

  private func read(_ files: [String]) async throws {
    state = .reading(done: 0, of: files.count)
    let batches = stride(from: 0, to: files.count, by: MusicFolders.batch)
      .map { Array(files[$0..<min($0 + MusicFolders.batch, files.count)]) }
    var done = 0, next = 0, found: [Track] = []
    try await withThrowingTaskGroup(of: ([Track], Int).self) { [folders] group in
      // Each batch is a Python and a few ffprobes, so only so many at once.
      while next < min(3, batches.count) {
        let batch = batches[next]
        group.addTask { (try await folders.read(batch), batch.count) }
        next += 1
      }
      while let (tracks, count) = try await group.next() {
        found += tracks
        done += count
        state = .reading(done: done, of: files.count)
        // Not after every batch: each change groups the whole library again.
        if found.count >= 100 {
          merge(found)
          found = []
        }
        if next < batches.count {
          let batch = batches[next]
          group.addTask { (try await folders.read(batch), batch.count) }
          next += 1
        }
      }
    }
    merge(found)
  }

  private func merge(_ tracks: [Track]) {
    guard !tracks.isEmpty else { return }
    library.change { library in
      var places = Dictionary(library.songs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
      for var track in tracks {
        if let place = places[track.id] {
          track.added = library.songs[place].added
          library.songs[place] = track
        } else {
          track.added = .now
          places[track.id] = library.songs.count
          library.songs.append(track)
        }
      }
    }
  }
}

extension Track {
  var path: String? { if case .file(let path, _) = origin { path } else { nil } }
}

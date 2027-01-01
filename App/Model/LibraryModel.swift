import Foundation
import MusixKit
import Observation

/// The user's library, in memory and on disk.
@MainActor @Observable
final class LibraryModel {
  enum State: Equatable {
    case closed
    case opening
    case open
    /// There is a library that cannot be used. Nothing is saved, so that it is still there to be rescued.
    case failed(String)
  }

  private(set) var state = State.closed
  private(set) var library = Library() {
    didSet {
      if library.songs != oldValue.songs { shelves = Shelves(of: library.songs) }
      if library.favourites != oldValue.favourites { favouriteIDs = Set(library.favourites.map(\.id)) }
    }
  }
  private(set) var shelves = Shelves()
  private(set) var favouriteIDs: Set<Track.ID> = []
  /// Set when this run took the library over from 0.19.x.
  private(set) var imported: LegacyImport.Report?

  private(set) var saveProblem: String?

  @ObservationIgnored private var saving: Task<Void, Never>?
  private let file: LibraryFile
  private let importing: LegacyImport?

  init(profile: Profile, importSource: LegacyFolders?) {
    file = LibraryFile(profile: profile)
    importing = importSource.map { LegacyImport(from: $0, into: profile) }
  }

  func open() async {
    guard state == .closed else { return }
    state = .opening
    do {
      let (library, report) = try await Self.read(file, importing)
      self.library = library
      imported = report
      state = .open
    } catch {
      state = .failed(Self.text(for: error))
    }
  }

  /// Changes the library, and saves it a moment later, together with whatever else changes until then. Does nothing
  /// while there is no library that could be saved.
  func change(_ body: (inout Library) -> Void) {
    guard state == .open else { return }
    body(&library)
    guard saving == nil else { return }
    saving = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      await self?.flush()
    }
  }

  /// Newest first, like the history.
  func setFavourite(_ isFavourite: Bool, _ tracks: [Track]) {
    change { library in
      let ids = Set(tracks.map(\.id))
      library.favourites.removeAll { ids.contains($0.id) }
      if isFavourite { library.favourites.insert(contentsOf: tracks, at: 0) }
    }
  }

  /// Saves now what is still to be saved.
  func flush() async {
    guard saving != nil else { return }
    saving = nil
    do {
      try await Self.write(library, to: file)
      saveProblem = nil
    } catch { saveProblem = String(localized: "Couldn’t save your library: \(error.localizedDescription)") }
  }

  @concurrent
  private static func read(
    _ file: LibraryFile, _ importing: LegacyImport?
  ) async throws -> (Library, LegacyImport.Report?) {
    if let library = try file.load() { return (library, nil) }
    let (library, report) = try importing?.run().map { ($0.0, $0.1) } ?? (Library(), nil)
    // Written even when empty: its being there is what says the import is done.
    try file.save(library)
    return (library, report)
  }

  @concurrent
  private static func write(_ library: Library, to file: LibraryFile) async throws { try file.save(library) }

  private static func text(for error: any Error) -> String {
    switch error {
    case LibraryFile.Problem.tooNew:
      String(localized: "Your library was saved by a newer version of Musix. Update Musix to open it.")
    case LibraryFile.Problem.unreadable:
      String(localized: "Your library couldn’t be read. The file has been left as it is.")
    case LegacyImport.Problem.unreadable:
      String(localized: "Your library from Musix 0.19 couldn’t be read. It has been left as it is.")
    default: error.localizedDescription
    }
  }
}

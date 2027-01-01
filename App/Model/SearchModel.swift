import Foundation
import MusixKit
import Observation

/// One search at a time: a new one replaces the one still running, whose helper is stopped.
@MainActor @Observable
final class SearchModel {
  enum State: Equatable {
    case idle
    case searching
    case found([CatalogueItem])
    case nothing(query: String)
    case failed(String)
  }

  var query = ""
  var filter: Catalogue.Filter = .songs
  private(set) var state = State.idle

  @ObservationIgnored private var task: Task<Void, Never>?
  private let find: @Sendable (String, Catalogue.Filter) async throws -> [CatalogueItem]

  init(find: @escaping @Sendable (String, Catalogue.Filter) async throws -> [CatalogueItem]) { self.find = find }

  func search() {
    task?.cancel()
    let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !words.isEmpty else {
      state = .idle
      return
    }
    state = .searching
    task = Task { [find, filter] in
      let outcome: State
      do {
        let items = try await find(words, filter)
        outcome = items.isEmpty ? .nothing(query: words) : .found(items)
      } catch {
        outcome = .failed((error as? HelperError)?.text ?? error.localizedDescription)
      }
      // A search that was replaced has nothing more to say.
      if !Task.isCancelled { state = outcome }
    }
  }

  /// Waits for the search that is running, if any.
  func finish() async { await task?.value }
}

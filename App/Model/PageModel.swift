import Foundation
import MusixKit
import Observation

/// One album, artist or playlist page of YouTube Music.
@MainActor @Observable
final class PageModel {
  enum State: Equatable {
    case loading
    case shown(Catalogue.Page)
    case failed(String)
  }

  private(set) var state = State.loading
  private let item: CatalogueItem
  private let fetch: @Sendable (CatalogueItem) async throws -> Catalogue.Page?

  init(item: CatalogueItem, fetch: @escaping @Sendable (CatalogueItem) async throws -> Catalogue.Page?) {
    self.item = item
    self.fetch = fetch
  }

  func load() async {
    if case .shown = state { return }
    state = .loading
    do {
      guard let page = try await fetch(item) else {
        state = .failed(String(localized: "There is no page for this."))
        return
      }
      state = .shown(page)
    } catch {
      // Left before it was there: coming back loads it again.
      guard !Task.isCancelled else { return }
      state = .failed((error as? HelperError)?.text ?? error.localizedDescription)
    }
  }
}

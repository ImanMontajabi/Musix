import Foundation
import MusixKit
import Observation

/// One list on a music server, which comes in parts.
@MainActor @Observable
final class ServerListModel {
  enum State: Equatable {
    case loading
    case shown
    case failed(String)
  }

  private(set) var state = State.loading
  private(set) var page = ServerPage(items: [])
  private(set) var isLoadingMore = false

  @ObservationIgnored private let fetch: (Int) async throws -> ServerPage
  /// The state of the server that is shown, by the count of changes.
  @ObservationIgnored private var version: Int?
  /// How many of the server's own rows are there. Some may have come twice.
  @ObservationIgnored private var offset = 0

  init(fetch: @escaping (Int) async throws -> ServerPage) { self.fetch = fetch }

  /// Not again for what is there already, so that coming back finds the list as it was.
  func load(_ version: Int) async {
    guard self.version != version else { return }
    if state != .shown { state = .loading }
    do {
      let page = try await fetch(0)
      guard !Task.isCancelled else { return }
      self.page = page
      offset = page.items.count
      state = .shown
      self.version = version
    } catch {
      // Left before it was there: coming back loads it again.
      guard !Task.isCancelled else { return }
      state = .failed((error as? ServerError)?.text ?? error.localizedDescription)
    }
  }

  func loadMore() async {
    guard state == .shown, page.hasMore, !isLoadingMore else { return }
    isLoadingMore = true
    defer { isLoadingMore = false }
    let version = version
    // What does not come now is asked for again when the end comes into sight again.
    guard let next = try? await fetch(offset), version == self.version else { return }
    offset += next.items.count
    // Something new on the server moves everything on by one.
    var seen = Set(page.items.map(\.id))
    page.items += next.items.filter { seen.insert($0.id).inserted }
    page.hasMore = next.hasMore && !next.items.isEmpty
  }

  /// Shows a change before the server has confirmed it. It raises the count of changes either way.
  func show(_ items: [ServerItem]) { page.items = items }
}

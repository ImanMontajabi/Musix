import MusixKit
import Testing

@testable import Musix

struct SearchModelTests {
  private nonisolated static let song = CatalogueItem(id: "1", kind: .song, title: "Feather")

  @Test func lengthsShowHoursOnlyWhenThereAreAny() {
    #expect(Duration.seconds(176).trackLength == "2:56")
    #expect(Duration.seconds(3599).trackLength == "59:59")
    #expect(Duration.seconds(3723).trackLength == "1:02:03")
  }

  @Test func itShowsWhatWasFound() async {
    let model = SearchModel { query, filter in
      #expect(query == "feather" && filter == .songs)
      return [Self.song]
    }
    model.query = "  feather "
    model.search()
    #expect(model.state == .searching)
    await model.finish()
    #expect(model.state == .found([Self.song]))
  }

  @Test func anEmptyQueryAsksNothing() async {
    let model = SearchModel { _, _ in
      Issue.record("it searched")
      return []
    }
    model.query = "   "
    model.search()
    await model.finish()
    #expect(model.state == .idle)
  }

  @Test func nothingFoundAndFailureAreToldApart() async {
    let empty = SearchModel { _, _ in [] }
    empty.query = "x"
    empty.search()
    await empty.finish()
    #expect(empty.state == .nothing(query: "x"))

    let failing = SearchModel { _, _ in throw HelperError.failed("No connection") }
    failing.query = "x"
    failing.search()
    await failing.finish()
    #expect(failing.state == .failed("No connection"))
  }

  @Test func aNewSearchReplacesTheOneRunning() async {
    let model = SearchModel { query, _ in
      if query == "slow" {
        try await Task.sleep(for: .seconds(30))
        Issue.record("the replaced search went on")
      }
      return [CatalogueItem(id: query, kind: .song, title: query)]
    }
    model.query = "slow"
    model.search()
    model.query = "quick"
    model.search()
    await model.finish()
    #expect(model.state == .found([CatalogueItem(id: "quick", kind: .song, title: "quick")]))
  }
}

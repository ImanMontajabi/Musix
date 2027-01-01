import Testing

@testable import Musix

struct NavigationTests {
  @Test func itStartsAtHome() {
    let navigation = Navigation()
    #expect(navigation.selection == .home)
    #expect(navigation.destination == .home)
  }

  @Test func selectingAPlaceOpensIt() {
    let navigation = Navigation()
    navigation.selection = .albums
    #expect(navigation.destination == .albums)
  }

  @Test func losingTheSelectionKeepsThePage() {
    let navigation = Navigation()
    navigation.selection = .artists
    navigation.selection = nil
    #expect(navigation.destination == .artists)
  }

  @Test func theSidebarListsEveryPlaceOnce() {
    let listed = Destination.browse + Destination.library + Destination.elsewhere
    #expect(listed.count == Destination.allCases.count)
    #expect(Set(listed) == Set(Destination.allCases))
  }
}

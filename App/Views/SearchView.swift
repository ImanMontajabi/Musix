import MusixKit
import SwiftUI

struct SearchView: View {
  @Bindable var model: SearchModel

  var body: some View {
    SearchResults(state: model.state, retry: model.search)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .searchable(text: $model.query, prompt: "Songs, albums, artists and playlists")
      .searchScopes($model.filter, activation: .onSearchPresentation) {
        ForEach(Catalogue.Filter.allCases, id: \.self) { Text($0.title) }
      }
      .onSubmit(of: .search, model.search)
      .onChange(of: model.filter) { if model.state != .idle { model.search() } }
  }
}

private struct SearchResults: View {
  let state: SearchModel.State
  let retry: () -> Void

  var body: some View {
    switch state {
    case .idle: EmptyPage(destination: .search)
    case .searching: ProgressView()
    case .nothing(let query): ContentUnavailableView.search(text: query)
    case .failed(let message): FailureView(title: "Couldn’t search", message: message, retry: retry)
    case .found(let items):
      CatalogueList(sections: [.init(title: "", items: items)]) { EmptyView() }
        .accessibilityIdentifier("search.results")
    }
  }
}

extension Catalogue.Filter {
  fileprivate var title: LocalizedStringResource {
    switch self {
    case .songs: "Songs"
    case .videos: "Videos"
    case .albums: "Albums"
    case .artists: "Artists"
    case .playlists: "Playlists"
    }
  }
}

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
    case .failed(let message):
      ContentUnavailableView {
        Label("Couldn’t search", systemImage: "exclamationmark.triangle")
      } description: {
        Text(message)
      } actions: {
        Button("Try Again", action: retry)
      }
    case .found(let items):
      List(items) { CatalogueRow(item: $0) }
        .accessibilityIdentifier("search.results")
    }
  }
}

private struct CatalogueRow: View {
  let item: CatalogueItem

  var body: some View {
    HStack(spacing: 12) {
      Artwork(url: item.artwork)
        .frame(width: 40, height: 40)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.title).lineLimit(1)
        if !item.artist.isEmpty {
          Text(item.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer(minLength: 12)
      if let duration = item.duration {
        Text(duration.trackLength)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }
}

private struct Artwork: View {
  let url: URL?

  var body: some View {
    AsyncImage(url: url) { image in
      image.resizable().aspectRatio(contentMode: .fill)
    } placeholder: {
      Image(systemName: "music.note").foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary)
    }
    .clipShape(.rect(cornerRadius: 6))
    .accessibilityHidden(true)
  }
}

extension Duration {
  /// "2:56", and "1:02:03" from an hour on.
  var trackLength: String {
    formatted(.time(pattern: self < .seconds(3600) ? .minuteSecond : .hourMinuteSecond))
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

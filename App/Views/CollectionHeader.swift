import MusixKit
import SwiftUI

/// The top of an album, artist or playlist.
struct CollectionHeader<Extra: View>: View {
  let title: String
  var subtitle = ""
  let artwork: URL?
  let tracks: [Track]
  @ViewBuilder let extra: Extra

  @Environment(Player.self) private var player

  var body: some View {
    HStack(alignment: .bottom, spacing: 20) {
      Artwork(url: artwork, cornerRadius: 10)
        .frame(width: 168)
      VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.largeTitle.bold()).lineLimit(3).textSelection(.enabled)
        if !subtitle.isEmpty { Text(subtitle).font(.title3).foregroundStyle(.secondary).lineLimit(2) }
        if !tracks.isEmpty {
          Text(summary).foregroundStyle(.secondary)
          HStack {
            Button("Play", systemImage: "play.fill") { play(shuffled: false) }
              .buttonStyle(.borderedProminent)
            Button("Shuffle", systemImage: "shuffle") { play(shuffled: true) }
              .buttonStyle(.bordered)
          }
          .controlSize(.large)
          .padding(.top, 6)
        }
        extra.padding(.top, 4)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 12)
    .listRowSeparator(.hidden)
    .selectionDisabled()
  }

  private var summary: String {
    let songs = String(localized: "\(tracks.count) songs")
    let seconds = tracks.compactMap(\.length).reduce(0, +)
    guard seconds >= 60 else { return songs }
    let time = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    return "\(songs), \(time)"
  }

  private func play(shuffled: Bool) {
    player.setShuffled(shuffled)
    player.play(tracks, at: shuffled ? Int.random(in: tracks.indices) : 0)
  }
}

extension CollectionHeader where Extra == EmptyView {
  init(title: String, subtitle: String = "", artwork: URL?, tracks: [Track]) {
    self.init(title: title, subtitle: subtitle, artwork: artwork, tracks: tracks) { EmptyView() }
  }
}

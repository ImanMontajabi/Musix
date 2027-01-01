import MusixKit
import SwiftUI

struct QueueView: View {
  @Environment(Player.self) private var player

  var body: some View {
    let entries = TrackEntry.entries(of: player.queue.tracks)
    Group {
      if entries.isEmpty {
        ContentUnavailableView("The queue is empty", systemImage: "list.bullet")
      } else {
        ScrollViewReader { scroll in
          List(entries) { entry in
            QueueRow(entry: entry, isCurrent: entry.index == player.queue.index)
          }
          .spacePlays()
          .onAppear {
            if let index = player.queue.index { scroll.scrollTo(entries[index].id, anchor: .center) }
          }
        }
      }
    }
    .accessibilityIdentifier("queue")
  }
}

private struct QueueRow: View {
  let entry: TrackEntry
  let isCurrent: Bool

  @Environment(Player.self) private var player

  var body: some View {
    Button {
      player.select(entry.index)
    } label: {
      HStack(spacing: 10) {
        Artwork(url: entry.track.artwork, cornerRadius: 5).frame(width: 32)
        VStack(alignment: .leading, spacing: 1) {
          Text(entry.track.title)
            .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .fontWeight(isCurrent ? .semibold : .regular)
          Text(entry.track.artist).font(.subheadline).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        Spacer(minLength: 0)
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .contextMenu {
      Button("Remove from Queue") { player.removeFromQueue(entry.index) }
    }
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
  }
}

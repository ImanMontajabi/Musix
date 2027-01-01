import MusixKit
import SwiftUI

/// The floating bar at the bottom of the window.
///
/// One sheet of glass. What is on it is drawn with plain fills and text, never with glass of its own.
struct PlayerBar: View {
  let track: Track
  @Binding var showsQueue: Bool

  @Environment(Player.self) private var player
  @State private var hasRoomForVolume = true

  var body: some View {
    VStack(spacing: 8) {
      if let problem = player.problem { ProblemLine(text: problem) }
      HStack(spacing: 16) {
        TransportButtons()
        NowPlayingLine(track: track)
        if hasRoomForVolume { VolumeSlider().frame(width: 110) }
        SideButtons(track: track, showsQueue: $showsQueue)
      }
    }
    // The same whether the volume is there or not. If the bar asked for another width when it goes, the page and the
    // queue would be laid out anew, which can bring it back, and AppKit ends an app whose window never settles.
    .frame(minWidth: 512, idealWidth: 512, maxWidth: .infinity)
    // Not ViewThatFits, which would measure all of it again each time the position moves. The volume goes because it
    // also has keys, a menu and the Mac's own.
    .onGeometryChange(for: Bool.self) { $0.size.width > 700 } action: { hasRoomForVolume = $0 }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .frame(maxWidth: 960)
    .glassEffect(.regular, in: .rect(cornerRadius: 24))
    .padding(.horizontal, 16)
    .padding(.bottom, 12)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Player")
    .accessibilityIdentifier("player")
  }
}

private struct ProblemLine: View {
  let text: String

  @Environment(Player.self) private var player

  var body: some View {
    HStack {
      Label(text, systemImage: "exclamationmark.triangle.fill").lineLimit(2)
      Spacer()
      Button("Dismiss", systemImage: "xmark") { player.problem = nil }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
    .font(.callout)
  }
}

private struct TransportButtons: View {
  @Environment(Player.self) private var player

  var body: some View {
    HStack(spacing: 14) {
      Toggle("Shuffle", systemImage: "shuffle", isOn: Binding { player.queue.isShuffled } set: { player.setShuffled($0) })
        .toggleStyle(.lit)
      Button("Previous", systemImage: "backward.fill", action: player.previous)
        .font(.title3)
      Button(action: player.toggle) {
        ZStack {
          // Keeps the button the same size whatever it shows.
          Image(systemName: "pause.fill").hidden()
          if player.phase == .loading || (player.isWaiting && player.isPlaying) {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
          }
        }
        .font(.title)
      }
      .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
      .accessibilityIdentifier("player.toggle")
      Button("Next", systemImage: "forward.fill", action: player.next)
        .font(.title3)
        .disabled(!player.canGoNext)
      RepeatButton()
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.plain)
  }
}

private struct RepeatButton: View {
  @Environment(Player.self) private var player

  var body: some View {
    let repeats = player.settings.repeats
    Button {
      player.setRepeats(repeats.following)
    } label: {
      Image(systemName: repeats == .one ? "repeat.1" : "repeat")
        .foregroundStyle(repeats == .off ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
    }
    .accessibilityLabel("Repeat")
    .accessibilityValue(Text(repeats.title))
    .help(Text(repeats.title))
  }
}

extension PlayQueue.Repeats {
  var following: Self {
    switch self {
    case .off: .all
    case .all: .one
    case .one: .off
    }
  }

  var title: LocalizedStringResource {
    switch self {
    case .off: "Repeat Off"
    case .all: "Repeat All"
    case .one: "Repeat One"
    }
  }
}

private struct NowPlayingLine: View {
  let track: Track

  var body: some View {
    HStack(spacing: 12) {
      Artwork(url: track.artwork, cornerRadius: 8).frame(width: 48)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(track.title).fontWeight(.semibold).lineLimit(1).accessibilityIdentifier("player.title")
          // Glass shows through secondary text, so size tells them apart rather than colour.
          Text(track.artist).font(.callout).lineLimit(1).layoutPriority(-1)
          Spacer(minLength: 0)
        }
        Scrubber()
      }
    }
    .frame(minWidth: 220, maxWidth: .infinity)
  }
}

/// A view of its own, because it alone changes every second.
private struct Scrubber: View {
  @Environment(Player.self) private var player
  /// Where the knob is while it is being dragged.
  @State private var dragged: Double?

  var body: some View {
    let position = dragged ?? player.position
    HStack(spacing: 8) {
      Text(Duration.seconds(position).trackLength).frame(minWidth: 34, alignment: .trailing)
      Slider(
        value: Binding { min(position, player.length) } set: { dragged = $0 }, in: 0...max(player.length, 1)
      ) { isEditing in
        guard !isEditing, let to = dragged else { return }
        player.seek(to: to)
        dragged = nil
      }
      .controlSize(.mini)
      .disabled(player.length == 0)
      .accessibilityLabel("Position")
      .accessibilityValue(Duration.seconds(position).trackLength)
      .accessibilityIdentifier("player.position")
      Text(Duration.seconds(player.length).trackLength).frame(minWidth: 34, alignment: .leading)
    }
    .font(.caption)
    .monospacedDigit()
  }
}

private struct VolumeSlider: View {
  @Environment(Player.self) private var player

  var body: some View {
    Slider(value: Binding { player.settings.volume } set: { player.setVolume($0) }, in: 0...1) {
      Text("Volume")
    } minimumValueLabel: {
      Image(systemName: "speaker.fill").accessibilityHidden(true)
    } maximumValueLabel: {
      Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
    }
    .labelsHidden()
    .controlSize(.mini)
    .font(.caption)
  }
}

private struct SideButtons: View {
  let track: Track
  @Binding var showsQueue: Bool

  @Environment(LibraryModel.self) private var library
  @Environment(Servers.self) private var servers

  var body: some View {
    let likes = Likes(library: library, servers: servers)
    HStack(spacing: 12) {
      Toggle(
        "Favourite", systemImage: likes.contains(track) ? "heart.fill" : "heart",
        isOn: Binding { likes.contains(track) } set: { likes.set($0, [track]) })
      Toggle("Queue", systemImage: "list.bullet", isOn: $showsQueue)
        .accessibilityIdentifier("player.queue")
    }
    .toggleStyle(.lit)
    .font(.title3)
    .foregroundStyle(.primary)
  }
}

/// A symbol that takes the accent colour while it is on.
private struct LitToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      configuration.label
        .labelStyle(.iconOnly)
        .foregroundStyle(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
  }
}

extension ToggleStyle where Self == LitToggleStyle {
  fileprivate static var lit: LitToggleStyle { LitToggleStyle() }
}

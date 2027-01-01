import MusixKit
import SwiftUI

/// The Controls menu.
struct PlaybackCommands: Commands {
  let player: Player
  let navigation: Navigation

  var body: some Commands {
    CommandMenu("Controls") { PlaybackMenu(player: player, navigation: navigation) }
  }
}

private struct PlaybackMenu: View {
  let player: Player
  @Bindable var navigation: Navigation

  var body: some View {
    Button(player.isPlaying ? "Pause" : "Play", action: player.toggle)
      .keyboardShortcut(.space, modifiers: [])
      .disabled(player.current == nil)
    Button("Next", action: player.next)
      .keyboardShortcut(.rightArrow)
      .disabled(!player.canGoNext)
    Button("Previous", action: player.previous)
      .keyboardShortcut(.leftArrow)
      .disabled(player.current == nil)
    Divider()
    Button("Increase Volume") { player.setVolume(player.settings.volume + 0.1) }
      .keyboardShortcut(.upArrow)
    Button("Decrease Volume") { player.setVolume(player.settings.volume - 0.1) }
      .keyboardShortcut(.downArrow)
    Divider()
    Toggle("Shuffle", isOn: Binding { player.queue.isShuffled } set: { player.setShuffled($0) })
    Picker("Repeat", selection: Binding { player.settings.repeats } set: { player.setRepeats($0) }) {
      Text("Off").tag(PlayQueue.Repeats.off)
      Text("All").tag(PlayQueue.Repeats.all)
      Text("One").tag(PlayQueue.Repeats.one)
    }
    Divider()
    Toggle("Show Queue", isOn: $navigation.showsQueue)
      .keyboardShortcut("u", modifiers: [.command, .option])
  }
}

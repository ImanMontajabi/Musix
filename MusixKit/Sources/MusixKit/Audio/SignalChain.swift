import AVFAudio

/// The graph every song passes through:
///
///     deck A: player → fade ┐
///                           ├ mix → equalizer → room → crossfeed → limiter → volume → output
///     deck B: player → fade ┘
///
/// Every slot is there from the start, bypassed. Switching an effect on changes a node's settings and never the
/// wiring, because rewiring a running engine can be heard. The limiter is last, so that nothing before it can clip.
/// A song's own gain, speed and pitch are already in its buffers (`SongReader`), which keeps them exact across a change
/// without a gap, and the player's time the song's.
final class SignalChain {
  final class Deck {
    let player = AVAudioPlayerNode()
    let fade = AVAudioMixerNode()
  }

  let engine = AVAudioEngine()
  let decks = (Deck(), Deck())
  let mix = AVAudioMixerNode()
  let equalizer = AVAudioUnitEQ(numberOfBands: 10)
  let room = AVAudioUnitReverb()
  /// Passes everything through. Crossfeed needs an Audio Unit of our own, which takes this node's place.
  let crossfeed = AVAudioMixerNode()
  let limiter = AVAudioUnitEffect(
    audioComponentDescription: AudioComponentDescription(
      componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
      componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
  /// Nil until `connect` has been called.
  private(set) var format: AVAudioFormat?

  init() {
    for deck in [decks.0, decks.1] {
      engine.attach(deck.player)
      engine.attach(deck.fade)
    }
    equalizer.bypass = true
    room.bypass = true
    limiter.bypass = true
    for node in [mix, equalizer, room, crossfeed, limiter] { engine.attach(node) }
  }

  /// Wires everything for `format`. Only while the engine is stopped.
  func connect(_ format: AVAudioFormat) throws {
    for (bus, deck) in [decks.0, decks.1].enumerated() {
      try engine.connectNode(deck.player, to: deck.fade, format: format)
      try engine.connectNode(deck.fade, to: mix, fromBus: 0, toBus: bus, format: format)
    }
    let chain = [mix, equalizer, room, crossfeed, limiter, engine.mainMixerNode]
    for (node, next) in zip(chain, chain.dropFirst()) {
      try engine.connectNode(node, to: next, format: format)
    }
    self.format = format
  }

  /// Stereo, at whatever rate the output runs, so that the output converts nothing.
  static func format(for output: AVAudioFormat) -> AVAudioFormat {
    let rate = output.sampleRate > 0 ? output.sampleRate : 48_000
    return AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
  }
}

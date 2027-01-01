import AVFAudio
import Foundation
import Testing

@testable import MusixKit

/// Sound made of numbers, written to files the engine then plays into memory.
private final class Sounds: Sendable {
  let folder = URL.temporaryDirectory.appending(path: "musix-sounds-\(UUID().uuidString)", directoryHint: .isDirectory)
  static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

  init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
  deinit { try? FileManager.default.removeItem(at: folder) }

  /// A float WAV, so that what is read is exactly what was written.
  func file(_ channels: [[Float]], rate: Double = 48_000) throws -> URL {
    let url = folder.appending(path: "\(UUID().uuidString).wav")
    let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels.count),
      interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(channels[0].count))!
    buffer.frameLength = buffer.frameCapacity
    for (index, channel) in channels.enumerated() {
      for (frame, sample) in channel.enumerated() { buffer.floatChannelData![index][frame] = sample }
    }
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels.count,
      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
    ]
    let file = try AVAudioFile(
      forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
    return url
  }

  static func noise(_ seconds: Double, seed: UInt64, level: Float = 0.5) -> [Float] {
    var state = seed
    return (0..<Int(seconds * 48_000)).map { _ in
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * level
    }
  }

  static func sine(_ seconds: Double, hertz: Double = 220, rate: Double = 48_000, from start: Double = 0) -> [Float] {
    (0..<Int((seconds * rate).rounded())).map { Float(0.5 * sin(2 * .pi * hertz * (start + Double($0) / rate))) }
  }

  func song(_ channels: [[Float]], rate: Double = 48_000, gain: Float = 1) throws -> AudioEngine.Song {
    AudioEngine.Song(file: try file(channels, rate: rate), gain: gain)
  }
}

private func difference(_ a: some Collection<Float>, _ b: some Collection<Float>) -> Float {
  zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) }
}
/// Half the last bit of 24-bit sound. The mixers' arithmetic rounds, a hundred times below what can be stored.
private let exact: Float = 0.000_000_06 * 2

private func power(_ samples: some Collection<Float>) -> Float {
  samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
}
/// The largest step from one sample to the next. A click is a large one.
private func steepest(_ samples: some Collection<Float>) -> Float {
  zip(samples, samples.dropFirst()).reduce(0) { max($0, abs($1.0 - $1.1)) }
}

private func engine() throws -> (AudioEngine, () -> [AudioEngine.Event]) {
  let engine = try AudioEngine(offline: Sounds.format)
  let seen = Seen()
  let task = Task { for await event in engine.events { seen.add(event) } }
  return (engine, { _ = task; return seen.events })
}

private final class Seen: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [AudioEngine.Event] = []
  func add(_ event: AudioEngine.Event) { lock.withLock { list.append(event) } }
  var events: [AudioEngine.Event] { lock.withLock { list } }
}

/// The events arrive on another task, a moment after the rendering that caused them.
private func eventually(_ condition: () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return condition()
}

struct AudioEngineTests {
  @Test func withEverySlotBypassedNothingChanges() async throws {
    let sounds = try Sounds(), (engine, events) = try engine()
    let left = Sounds.noise(5, seed: 1), right = Sounds.noise(5, seed: 2)
    let song = try sounds.song([left, right])
    try await engine.load(song)
    let out = try await engine.render(left.count + 4800)
    #expect(difference(out[0], left) < exact)
    #expect(difference(out[1], right) < exact)
    #expect(out[0].suffix(4800).allSatisfy { $0 == 0 })
    #expect(await eventually { events() == [.ended] })
    #expect(await engine.status == AudioEngine.Status())
  }

  @Test func theNextSongFollowsWithoutAGap() async throws {
    let sounds = try Sounds(), (engine, events) = try engine()
    let whole = Sounds.noise(4, seed: 3), cut = 70_001
    let first = try sounds.song([Array(whole[..<cut]), Array(whole[..<cut])])
    let second = try sounds.song([Array(whole[cut...]), Array(whole[cut...])])
    try await engine.load(first)
    await engine.setNext(second)
    let out = try await engine.render(whole.count)
    #expect(difference(out[0], whole) < exact, "not one sample may be missing or added")
    #expect(await eventually { events() == [.advanced(to: second.id), .ended] })
  }

  /// The song is decoded to its end by then, and its deck already counting down.
  @Test func aNextSongNamedInTheLastSecondStillFollowsWithoutAGap() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let whole = Sounds.noise(4, seed: 19), cut = 100_003
    try await engine.load(try sounds.song([Array(whole[..<cut]), Array(whole[..<cut])]))
    let before = try await engine.render(cut - 12_000)
    await engine.setNext(try sounds.song([Array(whole[cut...]), Array(whole[cut...])]))
    // A player is given its buffers by way of another thread. Playing leaves it a quarter of a second here; rendering
    // offline would leave it none.
    try await Task.sleep(for: .milliseconds(200))
    let after = try await engine.render(whole.count - cut + 12_000)
    #expect(difference(before[0] + after[0], whole) < exact)
  }

  @Test func songsOfDifferentRatesFollowWithoutAClick() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let first = Sounds.sine(2, rate: 44_100), second = Sounds.sine(2, rate: 96_000, from: 2)
    try await engine.load(try sounds.song([first, first], rate: 44_100))
    await engine.setNext(try sounds.song([second, second], rate: 96_000))
    let out = try await engine.render(4 * 48_000)
    let expected = Sounds.sine(4)
    // Away from the ends and the seam, where a converter has only half of its neighbours.
    #expect(difference(out[0][1000..<95_000], expected[1000..<95_000]) < 0.001)
    #expect(difference(out[0][97_000..<191_000], expected[97_000..<191_000]) < 0.001)
    #expect(steepest(out[0][94_000..<98_000]) < 0.05)
  }

  @Test func aCrossfadeOverlapsAtConstantPower() async throws {
    let sounds = try Sounds(), (engine, events) = try engine()
    let a = Sounds.noise(8, seed: 4), b = Sounds.noise(8, seed: 5)
    let first = try sounds.song([a, a]), second = try sounds.song([b, b])
    await engine.setCrossfade(3)
    try await engine.load(first)
    await engine.setNext(second)
    let before = try await engine.render(Int(4.9 * 48_000))
    #expect(difference(before[0], a) < exact)
    #expect(await engine.status.song == first.id)
    let rest = try await engine.render(Int(8.2 * 48_000))
    let out = before[0] + rest[0]
    for start in stride(from: 5.0, to: 8.0, by: 0.25) {
      let part = out[Int(start * 48_000)..<Int((start + 0.25) * 48_000)]
      #expect(abs(power(part) / power(a) - 1) < 0.12, "at \(start) s")
    }
    // 8 + 8 seconds with 3 of them shared.
    #expect(power(out[Int(12.7 * 48_000)..<Int(12.9 * 48_000)]) > 0.01)
    #expect(power(out[Int(13.05 * 48_000)...]) == 0)
    #expect(await eventually { events() == [.advanced(to: second.id), .ended] })
  }

  @Test func aFadeHasNoSteps() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let low = Sounds.sine(6, hertz: 60), silence = [Float](repeating: 0, count: 6 * 48_000)
    await engine.setCrossfade(1)
    try await engine.load(try sounds.song([low, low]))
    await engine.setNext(try sounds.song([silence, silence]))
    let out = try await engine.render(7 * 48_000)
    #expect(steepest(out[0]) < steepest(low) * 1.5)
  }

  @Test func aSongTooShortToOverlapFollowsWithoutAGap() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let whole = Sounds.noise(6, seed: 6), cut = 2 * 48_000
    await engine.setCrossfade(3)
    try await engine.load(try sounds.song([Array(whole[..<cut]), Array(whole[..<cut])]))
    await engine.setNext(try sounds.song([Array(whole[cut...]), Array(whole[cut...])]))
    #expect(difference(try await engine.render(whole.count)[0], whole) < exact)
  }

  @Test func seekingIsExactAndTheNextSongStillFollows() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let a = Sounds.noise(6, seed: 7), b = Sounds.noise(1, seed: 8)
    try await engine.load(try sounds.song([a, a]))
    await engine.setNext(try sounds.song([b, b]))
    _ = try await engine.render(4800)
    try await engine.seek(to: 4.5)
    #expect(abs(await engine.status.position - 4.5) < 0.001)
    let out = try await engine.render(Int(2.5 * 48_000))
    #expect(difference(out[0], Array(a[216_000...]) + b) < exact)
  }

  @Test func pausingKeepsThePlace() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let a = Sounds.noise(4, seed: 9)
    try await engine.load(try sounds.song([a, a]))
    let first = try await engine.render(48_000)
    await engine.pause()
    let paused = await engine.status
    #expect(!paused.isPlaying && abs(paused.position - 1) < 0.001 && paused.length == 4)
    try await engine.play()
    let second = try await engine.render(48_000)
    #expect(difference(first[0] + second[0], a) < exact)
    #expect(abs(await engine.status.position - 2) < 0.001)
  }

  @Test func aSongLoadedPausedWaitsAtItsPlace() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let a = Sounds.noise(4, seed: 10)
    try await engine.load(try sounds.song([a, a]), at: 1.25, playing: false)
    #expect(await engine.status.position == 1.25)
    try await engine.play()
    #expect(difference(try await engine.render(48_000)[0], a[60_000...]) < exact)
  }

  /// The one after is decoded seconds ahead, so a changed mind has to take it back.
  @Test(arguments: [0.0, 1.0]) func theNextSongCanBeChangedAtTheLastMoment(crossfade: Double) async throws {
    let sounds = try Sounds(), (engine, events) = try engine()
    let a = Sounds.noise(4, seed: 11), b = Sounds.noise(3, seed: 12), c = Sounds.noise(3, seed: 13)
    let wanted = try sounds.song([c, c])
    await engine.setCrossfade(crossfade)
    try await engine.load(try sounds.song([a, a]))
    await engine.setNext(try sounds.song([b, b]))
    let before = try await engine.render(Int(2.5 * 48_000))
    await engine.setNext(wanted)
    let after = try await engine.render(Int((4.5 - crossfade) * 48_000))
    let out = before[0] + after[0], tail = Int((7 - crossfade) * 48_000) - 48_000
    #expect(difference(out[..<Int((4 - crossfade) * 48_000)], a) < exact)
    #expect(difference(out[tail..<(tail + 40_000)], c[96_000...]) < 0.000_001)
    #expect(await eventually { events().first == .advanced(to: wanted.id) })
  }

  @Test func takingTheNextSongBackEndsAfterThisOne() async throws {
    let sounds = try Sounds(), (engine, events) = try engine()
    let a = Sounds.noise(2, seed: 14)
    try await engine.load(try sounds.song([a, a]))
    await engine.setNext(try sounds.song([a, a]))
    _ = try await engine.render(48_000)
    await engine.setNext(nil)
    let out = try await engine.render(2 * 48_000)
    #expect(difference(out[0], a[48_000...]) < exact)
    #expect(power(out[0].suffix(47_000)) == 0)
    #expect(await eventually { events() == [.ended] })
  }

  @Test func aNextSongThatCannotBeReadIsReportedAndThisOneGoesOn() async throws {
    let sounds = try Sounds(), (engine, events) = try engine()
    let a = Sounds.noise(2, seed: 15)
    let broken = AudioEngine.Song(file: sounds.folder.appending(path: "missing.mp3"))
    try await engine.load(try sounds.song([a, a]))
    await engine.setNext(broken)
    #expect(difference(try await engine.render(a.count + 4800)[0], a) < exact)
    #expect(await eventually { events() == [.failed(broken.id, nil), .ended] })
  }

  @Test func aFileThatIsNotSoundIsAnError() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let file = sounds.folder.appending(path: "text.mp3")
    try Data("not a song".utf8).write(to: file)
    await #expect(throws: (any Error).self) { try await engine.load(.init(file: file)) }
    #expect(await engine.status.song == nil)
  }

  @Test func monoIsHeardOnBothSidesAtFullLevel() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let mono = Sounds.noise(1, seed: 16)
    try await engine.load(try sounds.song([mono]))
    let out = try await engine.render(mono.count)
    #expect(difference(out[0], mono) < 0.000_01 && difference(out[1], mono) < 0.000_01)
  }

  @Test func aSongsGainIsItsOwn() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let a = Sounds.noise(1, seed: 17), b = Sounds.noise(1, seed: 18)
    try await engine.load(try sounds.song([a, a], gain: 0.5))
    await engine.setNext(try sounds.song([b, b], gain: 0.25))
    #expect(difference(try await engine.render(96_000)[0], a.map { $0 * 0.5 } + b.map { $0 * 0.25 }) < 0.000_001)
  }

  @Test func anotherOutputFormatKeepsThePlace() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let a = Sounds.sine(4)
    try await engine.load(try sounds.song([a, a]))
    _ = try await engine.render(96_000)
    await engine.pause()
    let other = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    try await engine.withChain { engine, chain in
      try engine.rebuild(other)
      #expect(chain.format == other)
    }
    #expect(abs(await engine.status.position - 2) < 0.001)
  }

  /// Each effect slot is wired in and harmless until used: it changes the sound when on, and nothing once off again.
  @Test(arguments: ["equalizer", "room", "limiter"]) func everySlotIsWiredIn(slot: String) async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let a = Sounds.sine(8, hertz: 1000)
    try await engine.load(try sounds.song([a, a]))
    func set(_ on: Bool) async {
      await engine.withChain { _, chain in
        switch slot {
        case "equalizer":
          let band = chain.equalizer.bands[0]
          band.filterType = .parametric
          band.frequency = 1000
          band.gain = -12
          band.bypass = false
          chain.equalizer.bypass = !on
        case "room":
          chain.room.loadFactoryPreset(.largeHall2)
          chain.room.wetDryMix = 50
          chain.room.bypass = !on
        default:
          _ = chain.limiter.withAudioUnit {
            AudioUnitSetParameter($0, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 12, 0)
          }
          chain.limiter.bypass = !on
        }
      }
    }
    await set(true)
    let changed = try await engine.render(96_000)
    #expect(difference(changed[0][48_000...], a[48_000...]) > 0.05)
    await set(false)
    _ = try await engine.render(48_000)
    let after = try await engine.render(48_000)
    #expect(abs(power(after[0]) / power(a) - 1) < 0.01)
  }

  @Test func aFasterSongIsShorterAsHighAndKeepsItsOwnTime() async throws {
    let sounds = try Sounds(), (engine, events) = try engine()
    let a = Sounds.sine(6, hertz: 440)
    try await engine.setTempo(Tempo(speed: 1.5))
    try await engine.load(try sounds.song([a, a]))
    let out = try await engine.render(2 * 48_000)
    #expect(abs(await engine.status.position - 3) < 0.001)
    #expect(abs(crossings(out[0][24_000..<72_000]) - 440) <= 3)
    _ = try await engine.render(2 * 48_000 + 2000)
    #expect(await eventually { events() == [.ended] })
  }

  @Test func aSlowerRecordIsLowerAndChangingTheTempoKeepsThePlace() async throws {
    let sounds = try Sounds(), (engine, _) = try engine()
    let a = Sounds.sine(8, hertz: 440)
    try await engine.load(try sounds.song([a, a]))
    _ = try await engine.render(48_000)
    try await engine.setTempo(.record(speed: 0.5))
    #expect(abs(await engine.status.position - 1) < 0.001)
    let out = try await engine.render(2 * 48_000)
    #expect(abs(await engine.status.position - 2) < 0.001)
    #expect(abs(crossings(out[0][24_000..<72_000]) - 220) <= 3)
  }

  /// The song's beginning and end must not be lost in what the unit holds back.
  @Test func nothingIsCutOffAtAnotherTempo() throws {
    let sounds = try Sounds()
    var click = [Float](repeating: 0, count: 48_000)
    for frame in 4800..<5040 { click[frame] = 0.9 }
    for frame in 43_200..<43_440 { click[frame] = 0.9 }
    let reader = try SongReader(
      sounds.file([click, click]), format: Sounds.format, gain: 1, tempo: Tempo(speed: 2))
    var out: [Float] = []
    while let part = try reader.read(1000) {
      out += UnsafeBufferPointer(start: part.floatChannelData![0], count: Int(part.frameLength))
    }
    #expect(out.count == 24_000)
    let loud = out.indices.filter { abs(out[$0]) > 0.3 }
    #expect(abs((loud.first ?? 0) - 2400) < 1000 && abs((loud.last ?? 0) - 21_720) < 1000)
  }
}

/// How many times a second the wave comes up through zero, for one second of sound.
private func crossings(_ samples: some Collection<Float>) -> Int {
  zip(samples, samples.dropFirst()).count { $0 <= 0 && $1 > 0 }
}

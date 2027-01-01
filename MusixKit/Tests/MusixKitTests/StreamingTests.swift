import AVFAudio
import Foundation
import Synchronization
import Testing

@testable import MusixKit

enum Fixture {
  static func url(_ name: String) -> URL { Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)! }
  /// How many frames `fragments.m4a` has.
  static let frames = 530_224
}

extension Samples {
  /// The next `most`, left and right, or everything to the end.
  func collect(_ most: Int = .max, chunk: AVAudioFrameCount = 5000, each: () -> Void = {}) throws -> [[Float]] {
    var result: [[Float]] = [[], []]
    while result[0].count < most, let buffer = try read(min(chunk, AVAudioFrameCount(clamping: most - result[0].count))) {
      for channel in 0..<2 {
        result[channel] += UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength))
      }
      each()
    }
    return result
  }
}

/// Reads a stream on a thread of its own, as the app does. Reading waits for the server, and a test that did so on one of
/// Swift's few threads could take the last one from the download it waits for.
private final class Listener: @unchecked Sendable {
  private let samples: any Samples

  init(_ stream: SongStream) async throws {
    samples = try await Self.apart { Box(try stream.samples(stream.reading())) }.samples
  }

  func seek(to frame: AVAudioFramePosition) async throws { try await Self.apart { try self.samples.seek(to: frame) } }
  /// `each` hears about every piece of 5000.
  func collect(_ most: Int = .max, each: @escaping @Sendable () -> Void = {}) async throws -> [[Float]] {
    try await Self.apart { try self.samples.collect(most, each: each) }
  }

  private struct Box: @unchecked Sendable { let samples: any Samples; init(_ samples: any Samples) { self.samples = samples } }
  private static func apart<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      Thread.detachNewThread { continuation.resume(with: Result(catching: body)) }
    }
  }
}

private func difference(_ a: some Collection<Float>, _ b: some Collection<Float>) -> Float {
  zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) }
}
/// Two decoders of the same packets round differently in the last bit.
private let same: Float = 0.000_002

private final class Folder: Sendable {
  let url = URL.temporaryDirectory.appending(path: "musix-stream-\(UUID().uuidString)", directoryHint: .isDirectory)
  deinit { try? FileManager.default.removeItem(at: url) }
  func stream(
    _ server: SongServer, pauses: [Double] = [0.01, 0.02, 0.05], length: Double? = nil,
    whenWhole: @escaping @Sendable (URL) async -> Void = { _ in }
  ) async throws -> SongStream {
    try await stream(pauses: pauses, length: length, whenWhole: whenWhole) { _ in server.address() }
  }
  func stream(
    pauses: [Double] = [0.01, 0.02, 0.05], length: Double? = nil,
    whenWhole: @escaping @Sendable (URL) async -> Void = { _ in }, address: @escaping SongDownload.Address
  ) async throws -> SongStream {
    try await SongStream.open(
      in: url.appending(path: UUID().uuidString), session: URLSession(configuration: .ephemeral), length: length,
      pauses: pauses, address: address, whenWhole: whenWhole)
  }
}

private func until(_ seconds: Double = 10, _ condition: () async throws -> Bool) async rethrows -> Bool {
  let deadline = ContinuousClock.now + .seconds(seconds)
  while ContinuousClock.now < deadline {
    if try await condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return try await condition()
}

struct FragmentedMP4Tests {
  private func samples(_ data: Data) throws -> FragmentSamples? {
    let url = URL.temporaryDirectory.appending(path: "musix-fragments-\(UUID().uuidString)")
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let reading = Reading(try WholeFile(url))
    return try FragmentedMP4(reading).map { try FragmentSamples($0, reading) }
  }

  @Test func itSoundsExactlyAsTheSameSongInOnePiece() throws {
    let a = try #require(try samples(Fixture.data("fragments.m4a"))), b = try FileSamples(Fixture.url("whole.m4a"))
    #expect(a.frames == Fixture.frames)
    let heard = try a.collect(), expected = try b.collect()
    #expect(heard[0].count == Fixture.frames)
    #expect(difference(heard[0], expected[0]) < same && difference(heard[1], expected[1]) < same)
    #expect(heard[0].map(abs).max()! > 0.3)
  }

  @Test(arguments: [1, 1023, 1024, 88_000, 89_088, 89_089, 300_001, 530_000]) func seekingIsExact(frame: Int) throws {
    let a = try #require(try samples(Fixture.data("fragments.m4a"))), b = try FileSamples(Fixture.url("whole.m4a"))
    let all = try b.collect()
    // From somewhere else, and not only once.
    _ = try a.collect(70_000)
    for _ in 0..<2 {
      try a.seek(to: AVAudioFramePosition(frame))
      let heard = try a.collect(20_000)
      #expect(heard[0].count == min(20_000, Fixture.frames - frame))
      #expect(difference(heard[0], all[0][frame...]) < same)
    }
  }

  @Test func withoutAnIndexTheFragmentsAreCounted() throws {
    let data = Fixture.data("fragments.m4a")
    // The index is 112 bytes from 696 on.
    let a = try #require(try samples(data[..<696] + data[808...])), b = try FileSamples(Fixture.url("whole.m4a"))
    #expect(a.frames == 530_432)
    try a.seek(to: 300_001)
    #expect(difference(try a.collect(20_000)[0], try b.collect()[0][300_001...]) < same)
  }

  @Test(arguments: ["whole.m4a", "song.mp3"]) func otherFilesAreLeftToOthers(name: String) throws {
    #expect(try samples(Fixture.data(name)) == nil)
  }

  /// A file that came down broken must not take the app with it.
  @Test func nonsenseIsNoCrash() throws {
    let data = Fixture.data("fragments.m4a")
    var state: UInt64 = 7
    for length in [0, 7, 40, 700, 800, 1000, 1300, 30_000] {
      _ = try? samples(data[..<length])?.collect()
    }
    for _ in 0..<300 {
      var broken = data
      for _ in 0..<4 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        broken[Int(state >> 33) % 1300] = UInt8(truncatingIfNeeded: state >> 20)
      }
      _ = try? samples(broken)?.collect(30_000)
    }
  }
}

struct SongStreamTests {
  private let folder = Folder()

  /// Three hours, sent at four times the speed it plays at. Whole, it would take three quarters of an hour.
  @Test func aLongRecordingCanBePlayedAtOnce() async throws {
    let data = Fixture.long(times: 900), rate = 530_432.0 * 900 / 44_100
    let server = try await SongServer(data) { $0.bytesPerSecond = 400_000 }
    let start = ContinuousClock.now
    let stream = try await folder.stream(server)
    #expect(abs(stream.length - rate) < 0.01, "three hours, to the frame: \(stream.length)")
    let samples = try await Listener(stream)
    #expect(try await samples.collect(44_100)[0].count == 44_100)
    #expect(ContinuousClock.now - start < .seconds(3))
    #expect(server.bytes < data.count / 50, "\(server.bytes) of \(data.count)")
  }

  @Test func aSeekFetchesOnlyWhatItNeeds() async throws {
    let data = Fixture.long(times: 900)
    let server = try await SongServer(data) { $0.bytesPerSecond = 400_000 }
    let stream = try await folder.stream(server), samples = try await Listener(stream)
    let one = try FileSamples(Fixture.url("whole.m4a")).collect()
    for times in [600, 50, 899] {
      let before = server.requests.count, place = data.count / 900 * times
      try await samples.seek(to: AVAudioFramePosition(times * 530_432 + 200_000))
      #expect(difference(try await samples.collect(40_000)[0], one[0][200_000...]) < same)
      let asked = server.requests.dropFirst(before).map(\.from)
      #expect(asked.contains { abs($0 - place) < 100_000 }, "\(asked), for \(place)")
    }
    // Time passes while it listens, and the rest keeps coming; but what lies between was not fetched to get there.
    #expect(server.bytes < data.count / 10)
  }

  @Test func itEndsUpWholeWhateverOrderItCameIn() async throws {
    let data = Fixture.long(times: 40), server = try await SongServer(data), kept = Mutex<Data?>(nil)
    server.change { $0.heldFrom = 1_500_000 }
    let stream = try await folder.stream(server) { url in
      let all = try? Data(contentsOf: url)
      kept.withLock { $0 = all }
    }
    let samples = try await Listener(stream)
    try await samples.seek(to: 530_432 * 15)
    _ = try await samples.collect(1000)
    server.change { $0.heldFrom = .max }
    #expect(await until { kept.withLock { $0 != nil } })
    #expect(kept.withLock { $0 } == data)
    #expect(stream.portion == 1)
  }

  // MARK: Refusals

  @Test func aRefusedAddressIsAskedForInAnotherWay() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.refused = ["0": 403, "1": 403] }
    let asked = Mutex<[Int]>([])
    let stream = try await folder.stream { refusals in
      asked.withLock { $0.append(refusals) }
      return server.address("\(refusals)")
    }
    #expect(try await Listener(stream).collect()[0].count == Fixture.frames)
    #expect(asked.withLock { $0 } == [0, 1, 2])
  }

  /// What is wrong with the other way of asking is not what is wrong with the song.
  @Test func anotherWayThatFailsIsPassedOver() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.refused = ["0": 403] }
    let stream = try await folder.stream { refusals in
      if refusals == 1 { throw StreamError.notStreamable }
      return server.address("\(refusals)")
    }
    #expect(try await Listener(stream).collect(1000)[0].count == 1000)
    #expect(server.requests.map(\.path) == ["0", "2"])
  }

  @Test func whatIsWrongWithTheSongItselfIsPassedOn() async throws {
    await #expect(throws: HelperError.failed("Video unavailable")) {
      try await folder.stream { _ in throw HelperError.failed("Video unavailable") }
    }
  }

  @Test func threeRefusalsAreEnough() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.refused = ["song": 403] }
    await #expect(throws: StreamError.refused) { try await folder.stream(server) }
    #expect(server.requests.count == 3)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
  }

  /// YouTube's addresses are good for some hours, and a song can be paused for longer.
  @Test func anAddressThatRunsOutIsRenewedInTheSameWay() async throws {
    let data = Fixture.long(times: 200), server = try await SongServer(data), asked = Mutex<[Int]>([])
    server.change { $0.heldFrom = 100_000 }
    let stream = try await folder.stream { refusals in
      let count = asked.withLock {
        $0.append(refusals)
        return $0.count
      }
      return server.address("\(count)")
    }
    let samples = try await Listener(stream)
    _ = try await samples.collect(1000)
    server.change {
      $0.refused = ["1": 403]
      $0.heldFrom = .max
    }
    try await samples.seek(to: 530_432 * 150)
    #expect(try await samples.collect(50_000)[0].count == 50_000)
    #expect(asked.withLock { $0 } == [0, 0])
  }

  @Test func anotherRecordingUnderTheNewAddressIsNotMixedIn() async throws {
    let server = try await SongServer(Fixture.long(times: 200)) { $0.heldFrom = 100_000 }
    let stream = try await folder.stream(server), samples = try await Listener(stream)
    _ = try await samples.collect(1000)
    server.replace(with: Fixture.long(times: 201))
    server.change { $0.heldFrom = .max }
    await #expect(throws: StreamError.changed) {
      try await samples.seek(to: 530_432 * 150)
      _ = try await samples.collect(50_000)
    }
  }

  // MARK: Connections

  @Test func aLostConnectionIsTakenUpWhereItBroke() async throws {
    let data = Fixture.long(times: 10)
    let server = try await SongServer(data) {
      $0.hangUpAfter = 90_000
      $0.hangUps = 5
    }
    let stream = try await folder.stream(server)
    #expect(try await Listener(stream).collect()[0].count == 530_432 * 10)
    #expect(await until { stream.portion == 1 })
    #expect(server.bytes < data.count + 5 * 90_000)
  }

  @Test func whatHasComeIsPlayedEvenIfNoMoreDoes() async throws {
    let server = try await SongServer(Fixture.long(times: 10)) { $0.brokenAt = 200_000 }
    let stream = try await folder.stream(server)
    let samples = try await Listener(stream)
    let heard = Mutex(0)
    await #expect(throws: StreamError.lost) { try await samples.collect { heard.withLock { $0 += 1 } } }
    #expect(heard.withLock { $0 } * 5000 > 530_432, "more than one of the ten")
  }

  @Test func aServerWithoutRangesIsReadFromTheStart() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.knowsRanges = false }
    let stream = try await folder.stream(server)
    #expect(try await Listener(stream).collect()[0].count == Fixture.frames)
  }

  @Test func withoutASizeItCannotBeStreamed() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) {
      $0.knowsRanges = false
      $0.tellsSize = false
    }
    await #expect(throws: StreamError.notStreamable) { try await folder.stream(server) }
  }

  @Test func whoGivesUpWhileItOpensIsNotKeptWaiting() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.heldFrom = 100 }
    let opening = Task { [folder] in try await folder.stream(server) }
    #expect(await until { server.bytes > 0 })
    opening.cancel()
    await #expect(throws: (any Error).self) { try await opening.value }
  }

  @Test func whenNobodyHasItAnyMoreItStops() async throws {
    let server = try await SongServer(Fixture.long(times: 300)) { $0.bytesPerSecond = 200_000 }
    do {
      let stream = try await folder.stream(server)
      _ = try await Listener(stream).collect(1000)
    }
    #expect(await until { (try? FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty) ?? false })
    try await Task.sleep(for: .milliseconds(200))
    let bytes = server.bytes
    try await Task.sleep(for: .milliseconds(300))
    #expect(server.bytes == bytes)
  }

  // MARK: What other sources send

  /// The header of `whole.m4a` is at its end, as in most files people have.
  @Test func anyFormatMacOSReadsCanBeStreamed() async throws {
    let whole = try FileSamples(Fixture.url("whole.m4a")).collect()
    let server = try await SongServer(Fixture.data("whole.m4a")), stream = try await folder.stream(server)
    let samples = try await Listener(stream)
    #expect(abs(stream.length - 530_432 / 44_100) < 0.001)
    #expect(difference(try await samples.collect()[0], whole[0]) < same)
    try await samples.seek(to: 300_001)
    #expect(difference(try await samples.collect(20_000)[0], whole[0][300_001...]) < same)

    let mp3 = try await folder.stream(try await SongServer(Fixture.data("song.mp3")), length: 12)
    #expect(mp3.length == 12, "it cannot know by itself before its end")
    let heard = try await Listener(mp3).collect()[0].count
    #expect(abs(heard - 529_200) < 3000, "\(heard)")
  }
}

/// Streams in the engine, rendered into memory. Time passes only as it renders, so a test decides what comes when.
struct StreamPlaybackTests {
  private let folder = Folder()
  private static let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

  /// Renders until `frames` of the song have been heard, leaving out the silence while it waits.
  private func listen(_ engine: AudioEngine, _ frames: Int) async throws -> [Float] {
    var heard: [Float] = []
    let deadline = ContinuousClock.now + .seconds(20)
    while heard.count < frames, ContinuousClock.now < deadline {
      let isWaiting = await engine.status.isWaiting
      let part = try await engine.render(960)[0]
      let isStillWaiting = await engine.status.isWaiting
      if isWaiting, isStillWaiting || part.allSatisfy({ $0 == 0 }) {
        try await Task.sleep(for: .milliseconds(5))
      } else {
        heard += part
      }
      if await !engine.status.isPlaying { break }
    }
    return heard
  }
  private func whole() throws -> [Float] { try FileSamples(Fixture.url("whole.m4a")).collect()[0] }
  /// Where `part` is in `all`, by its first loud stretch. What is before it is silence.
  private func starts(_ part: [Float]) -> Int { part.firstIndex { abs($0) > 0.000_01 } ?? part.count }

  @Test func aStreamIsHeardAsTheFileIs() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")), engine = try AudioEngine(offline: Self.format)
    try await engine.load(.init(.stream(try await folder.stream(server))))
    let heard = try await listen(engine, 400_000), all = try whole()
    #expect(heard.count >= 400_000)
    let shift = starts(all) - starts(heard)
    #expect(abs(shift) < 960, "nothing is cut off: \(shift)")
    #expect(difference(heard.dropFirst(max(0, -shift)), all.dropFirst(max(0, shift))) < 0.001)
  }

  @Test func itWaitsWhenTheStreamRunsDryAndLosesNothing() async throws {
    let engine = try AudioEngine(offline: Self.format)
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.heldFrom = 30_000 }
    try await engine.load(.init(.stream(try await folder.stream(server))))
    let first = try await listen(engine, 100_000)
    // About four seconds are there.
    var rest: [Float] = []
    while await !engine.status.isWaiting { rest += try await engine.render(960)[0] }
    let position = await engine.status.position
    #expect(position > 3 && position < 6)
    for _ in 0..<50 { _ = try await engine.render(960) }
    #expect(await engine.status.position == position, "time stands still while it waits")
    #expect(await engine.status.isPlaying)
    server.change { $0.heldFrom = .max }
    let after = try await listen(engine, 100_000), all = try whole()
    let heard = first + rest
    #expect(difference(heard.dropFirst(starts(heard)).prefix(150_000), all.dropFirst(starts(all))) < 0.001)
    let from = Int((position * 44_100).rounded())
    let shift = (-960...960).min { a, b in
      difference(after.dropFirst(1000).prefix(2000), all.dropFirst(from + 1000 + a))
        < difference(after.dropFirst(1000).prefix(2000), all.dropFirst(from + 1000 + b))
    }!
    #expect(difference(after.dropFirst(1000).prefix(90_000), all.dropFirst(from + 1000 + shift)) < 0.001)
  }

  @Test func itCanBePausedAndMovedWhileItWaits() async throws {
    let engine = try AudioEngine(offline: Self.format)
    let server = try await SongServer(Fixture.long(times: 100)) { $0.heldFrom = 2000 + 65_536 }
    let stream = try await folder.stream(server)
    try await engine.load(.init(.stream(stream)))
    try await engine.seek(to: 600)
    #expect(await engine.status.isWaiting)
    #expect(await engine.status.position == 600)
    #expect(abs(await engine.status.length - stream.length) < 0.001)
    await engine.pause()
    #expect(await !engine.status.isPlaying)
    server.change { $0.heldFrom = .max }
    try await Task.sleep(for: .milliseconds(200))
    #expect(await engine.status.position == 600, "it does not start by itself")
    try await engine.play()
    #expect(try await listen(engine, 44_100).count >= 44_100)
    #expect(abs(await engine.status.position - 601) < 0.2)
  }

  @Test(arguments: [0.0, 2.0]) func streamsFollowEachOther(crossfade: Double) async throws {
    let engine = try AudioEngine(offline: Self.format)
    await engine.setCrossfade(crossfade)
    let one = try await folder.stream(try await SongServer(Fixture.data("fragments.m4a")))
    let second = AudioEngine.Song(.stream(try await folder.stream(try await SongServer(Fixture.data("fragments.m4a")))))
    try await engine.load(.init(.stream(one)), at: 6)
    await engine.setNext(second)
    let seconds = 6 + 4 - crossfade
    _ = try await listen(engine, Int(seconds * 44_100))
    let status = await engine.status
    #expect(status.song == second.id && status.isPlaying)
    #expect(abs(status.position - 4 + 12 - Double(Fixture.frames) / 44_100) < 0.3, "\(status.position)")
  }

  /// The next one is named and opened, and none of its sound has come.
  @Test(arguments: [0.0, 2.0]) func aNextSongThatIsLateIsWaitedFor(crossfade: Double) async throws {
    let engine = try AudioEngine(offline: Self.format)
    await engine.setCrossfade(crossfade)
    let one = try await folder.stream(try await SongServer(Fixture.data("fragments.m4a")))
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.heldFrom = 1300 }
    let second = AudioEngine.Song(.stream(try await folder.stream(server)))
    try await engine.load(.init(.stream(one)), at: 6)
    await engine.setNext(second)
    #expect(try await until {
      _ = try await engine.render(960)
      let status = await engine.status
      return status.song == second.id && status.isWaiting
    })
    #expect(await engine.status.position < 0.05)
    server.change { $0.heldFrom = .max }
    #expect(try await listen(engine, 44_100).count >= 44_100)
  }

  @Test func aStreamThatBreaksOffSaysSoOnceItIsPlayedOut() async throws {
    let engine = try AudioEngine(offline: Self.format)
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.brokenAt = 30_000 }
    let song = AudioEngine.Song(.stream(try await folder.stream(server)))
    try await engine.load(song)
    let heard = try await listen(engine, .max)
    #expect(heard.count > 3 * 44_100, "what had come")
    #expect(await !engine.status.isPlaying)
    var seen: [AudioEngine.Event] = []
    for await event in engine.events {
      if case .waiting = event { continue }
      seen.append(event)
      break
    }
    #expect(seen == [.failed(song.id, .lost)])
  }
}

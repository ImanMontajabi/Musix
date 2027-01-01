import AVFAudio
import AppKit
import MusixKit

/// `--smoke-test`: goes through the running app the way a person would, and exits with 0 only if it all worked.
struct SmokeTest {
  let model: AppModel

  func run() async {
    // Whatever hangs, this ends. Not a task on the main actor, which may be what hangs.
    let limit = model.launch.isSmokePlaying ? 900 : 90
    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(limit)) {
      print("smoke test FAILED: it took longer than \(limit) seconds")
      exit(1)
    }
    guard let window = await window() else { finish("no window appeared") }
    for destination in Destination.allCases {
      model.navigation.selection = destination
      let title = String(localized: destination.title)
      // The title is set by the page itself, so it changes only once that page is on screen.
      guard await eventually({ window.title == title }) else {
        finish("\(destination.rawValue) did not open: the window says \(window.title)")
      }
    }
    await model.open()
    guard model.library.state == .open else { finish("the library did not open: \(model.library.state)") }
    do {
      // Once on the runtime in the bundle, as on a first launch, and once on the copy made from it.
      try await model.catalogue.checkHelper()
      await model.helpers.prepare(updatingResolver: false)
      let copy = model.launch.profile.data.appending(path: "runtime/bin/python3").path(percentEncoded: false)
      guard FileManager.default.isExecutableFile(atPath: copy) else { finish("the runtime was not copied") }
      try await model.catalogue.checkHelper()
    } catch {
      finish("the helper does not work: \(error)")
    }
    var passed = "window shown, every page opened, library opened, helper answered"
    passed += await playback(in: window)
    if let report = model.library.imported { passed += ", imported \(report)" }
    if let words = model.launch.smokeSearch {
      model.navigation.selection = .search
      model.search.query = words
      model.search.search()
      await model.search.finish()
      guard case .found(let items) = model.search.state, let first = items.first else {
        finish("searching for \(words) gave \(model.search.state)")
      }
      passed += ", \(items.count) songs found, first \(first.title) by \(first.artist)"
      if model.launch.isSmokePlaying { passed += await playThrough(items) }
    }
    finish(nil, passed)
  }

  /// Two short files, muted, through the real output: playing, seeking, and going on to the next by itself.
  private func playback(in window: NSWindow) async -> String {
    guard AudioEngine.hasOutput else { return ", playback SKIPPED: this machine has no sound output" }
    let player = model.player
    let folder = model.launch.profile.cache.appending(path: "smoke-test", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let tracks = try ["one", "two"].map { name in
        let url = folder.appending(path: "\(name).m4a")
        try writeTone(to: url, seconds: 12)
        return Track(id: "smoke-\(name)", origin: .file(path: url.path(percentEncoded: false), stamp: ""), title: name)
      }
      player.setVolume(0)
      // The size on a small screen, where the player bar has just room for everything when it appears.
      window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1024, height: 674)), display: true)
      model.navigation.selection = .songs
      player.play(tracks)
    } catch { finish("no test sound could be written: \(error)") }
    guard await eventually({ player.phase == .playing && player.position > 1 }) else {
      finish("nothing played: \(player.phase), \(player.position) s, \(player.problem ?? "no problem reported")")
    }
    player.seek(to: 10.5)
    guard await eventually({ player.position > 10.6 || player.current?.title == "two" }) else {
      finish("seeking stopped at \(player.position) s")
    }
    guard await eventually({ player.current?.title == "two" && player.position > 0.5 }) else {
      finish("the next song did not follow: \(player.current?.title ?? "none") at \(player.position) s")
    }
    await resize(window)
    player.pause()
    return ", played, sought and went on to the next song, every window width laid out"
  }

  /// The player bar at every width, appearing and being resized, with and without the queue beside it. A view that changes the smallest size it can
  /// have while the window is being laid out makes AppKit raise an exception, which ends the app here.
  private func resize(_ window: NSWindow) async {
    let before = window.frame
    for showsQueue in [false, true] {
      model.navigation.showsQueue = showsQueue
      try? await Task.sleep(for: .milliseconds(300))
      let widths = Array(stride(from: window.minSize.width, through: max(before.width, 1200), by: 10))
      for (step, width) in (widths + widths.reversed()).enumerated() {
        // Another page makes the bar anew.
        if step.isMultiple(of: 3) { model.navigation.selection = Destination.allCases[step % Destination.allCases.count] }
        window.setFrame(NSRect(origin: before.origin, size: NSSize(width: width, height: before.height)), display: true)
        try? await Task.sleep(for: .milliseconds(15))
      }
    }
    model.navigation.showsQueue = false
    window.setFrame(before, display: true)
  }

  private func playThrough(_ items: [CatalogueItem]) async -> String {
    let player = model.player, tracks = Array(items.compactMap { Track($0) }.prefix(2))
    guard tracks.count == 2, let expected = tracks[0].length else { finish("not two songs to play") }
    let pressed = ContinuousClock.now
    player.setVolume(0)
    player.play(tracks)
    guard await eventually(within: 120, { player.phase == .playing && player.position > 0.5 }) else {
      finish("the song did not play: \(player.phase), \(player.problem ?? "no problem reported")")
    }
    let wait = ContinuousClock.now - pressed, length = player.length, arrived = player.arrived
    guard abs(length - expected) < 3 else { finish("it is \(length) s long and should be \(expected) s") }
    let started = ", it started after \(wait.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))"
      + " with \(arrived.formatted(.percent.precision(.fractionLength(1)))) of it there"
    if length > 1200 { return started + (await jump(in: length)) }
    var reached = 0.0
    guard await eventually(within: length + 30, {
      if player.current?.id == tracks[0].id { reached = max(reached, player.position) }
      return player.current?.id == tracks[1].id && player.phase == .playing && player.position > 1
    }) else { finish("the next song did not start: \(player.phase) at \(player.position) s, \(player.problem ?? "")") }
    guard reached > length - 2 else { finish("the song broke off at \(reached) of \(length) s") }
    player.pause()
    return started + ", played all of its \(Duration.seconds(length).trackLength), and \(tracks[1].title) followed"
  }

  /// A long recording is not played to its end, but from its middle, which had not come yet.
  private func jump(in length: Double) async -> String {
    let player = model.player, middle = length / 2, pressed = ContinuousClock.now
    guard player.arrived < 0.5 else { finish("half of it was there already, which tells nothing about a seek") }
    player.seek(to: middle)
    guard await eventually(within: 30, { !player.isWaiting && player.position > middle + 2 }) else {
      finish("it did not go on from \(middle) s: at \(player.position) s, \(player.problem ?? "no problem reported")")
    }
    let wait = ContinuousClock.now - pressed - .seconds(2)
    guard player.position < middle + 20 else { finish("it went to \(player.position) s instead of \(middle) s") }
    player.pause()
    return ", is \(Duration.seconds(length).trackLength) long, and went on from the middle after"
      + " \(wait.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))"
  }

  private func writeTone(to url: URL, seconds: Double) throws {
    let file = try AVAudioFile(
      forWriting: url,
      settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2])
    let frames = AVAudioFrameCount(seconds * 44_100)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
      let channels = buffer.floatChannelData
    else { return }
    buffer.frameLength = frames
    for frame in 0..<Int(frames) {
      for channel in 0..<2 { channels[channel][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 44_100) * 0.2) }
    }
    try file.write(from: buffer)
  }

  private func window() async -> NSWindow? {
    var found: NSWindow?
    _ = await eventually {
      found = NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
      return found != nil
    }
    return found
  }

  private func eventually(within seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !condition() {
      if ContinuousClock.now > deadline { return false }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return true
  }

  private func finish(_ failure: String?, _ passed: String = "") -> Never {
    print(failure.map { "smoke test FAILED: \($0)" } ?? "smoke test passed: \(passed)")
    model.helpers.stopAll()
    exit(failure == nil ? 0 : 1)
  }
}

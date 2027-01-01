import Foundation
import os

/// The Python the helpers run on.
///
/// The bundle is signed and must not change, but YouTube does, so the runtime is copied into the data folder and
/// yt-dlp and ytmusicapi are kept up to date there. Nothing is ever changed in place: a new runtime, whether it came
/// with the app or from an update, is made complete beside the current one and swapped in once it is known to work
/// and no helper is running from the old one. An interrupted or broken update therefore costs nothing.
actor PythonRuntime {
  enum UpdateOutcome: Equatable { case updated, alreadyCurrent, failed, skipped }

  private let payload: HelperPayload
  private let installed: URL
  private let staging: URL
  private let updateStamp: URL
  private let log = Logger(subsystem: "Musix", category: "runtime")

  private var running = 0
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []
  private var isSwapPending = false
  private var isBusy = false

  init(payload: HelperPayload, data: URL) {
    self.payload = payload
    installed = data.appending(path: "runtime", directoryHint: .isDirectory)
    staging = data.appending(path: "runtime.new", directoryHint: .isDirectory)
    updateStamp = data.appending(path: "runtime-updated")
  }

  /// Runs `body` with the Python to use now, and keeps that runtime in place until it is done.
  func withPython<R: Sendable>(_ body: @Sendable (URL) async throws -> R) async throws -> R {
    guard let shipped = payload.identity else { throw HelperError.notInstalled }
    // While a swap waits, new work runs from the bundle, which is what lets the wait end.
    guard !isSwapPending, HelperPayload.identity(of: installed) == shipped else {
      return try await body(HelperPayload.python(in: payload.runtime))
    }
    running += 1
    defer {
      running -= 1
      if running == 0 {
        idleWaiters.forEach { $0.resume() }
        idleWaiters = []
      }
    }
    return try await body(HelperPayload.python(in: installed))
  }

  /// Copies the runtime that came with this version of the app, unless that has been done.
  func seed() async {
    guard !isBusy, let shipped = payload.identity, HelperPayload.identity(of: installed) != shipped else { return }
    isBusy = true
    defer { isBusy = false }
    do {
      try await copy(payload.runtime, to: staging)
      try await swapIn()
      try? FileManager.default.removeItem(at: updateStamp)
      log.info("runtime \(shipped, privacy: .public) is in place")
    } catch {
      log.error("could not copy the runtime: \(error, privacy: .public)")
    }
  }

  /// Brings yt-dlp and ytmusicapi up to date: at most daily, unless `force` is set because playback just failed.
  @discardableResult
  func update(environment: [String: String], force: Bool = false, now: Date = .now) async -> UpdateOutcome {
    guard !isBusy, let shipped = payload.identity, HelperPayload.identity(of: installed) == shipped else {
      return .skipped
    }
    if !force, let last = lastUpdate, now.timeIntervalSince(last) < 24 * 60 * 60, last <= now { return .skipped }
    isBusy = true
    defer { isBusy = false }
    // Recorded before trying, so that being offline does not mean trying again on every launch.
    try? Data("\(now.timeIntervalSince1970)".utf8).write(to: updateStamp, options: .atomic)
    do {
      try await copy(installed, to: staging)
      let python = HelperPayload.python(in: staging)
      let before = try await versions(python, environment)
      let pip = try await ChildProcess.run(
        python, ["-m", "pip", "install", "--upgrade", "--quiet", "yt-dlp[default]", "ytmusicapi"],
        environment: environment, timeout: .seconds(300))
      guard pip.status == 0, let after = try await versions(python, environment) else { throw HelperError.noReply }
      guard after != before else {
        discardStaging()
        return .alreadyCurrent
      }
      try await swapIn()
      log.info("resolver updated to \(after, privacy: .public)")
      return .updated
    } catch {
      discardStaging()
      log.error("the resolver was not updated: \(error, privacy: .public)")
      return .failed
    }
  }

  private var lastUpdate: Date? {
    (try? String(contentsOf: updateStamp, encoding: .utf8)).flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
  }

  /// The versions in use, or nil when the packages do not work. Importing them is not enough to know: a gutted
  /// folder still imports, as an empty namespace. So it asks for what the helpers actually use.
  private func versions(_ python: URL, _ environment: [String: String]) async throws -> String? {
    let script = """
      import yt_dlp, ytmusicapi
      from yt_dlp import YoutubeDL
      from ytmusicapi import YTMusic
      print(yt_dlp.version.__version__, ytmusicapi.__version__)
      """
    let result = try await ChildProcess.run(python, ["-c", script], environment: environment, timeout: .seconds(60))
    return result.status == 0 ? String(decoding: result.output, as: UTF8.self) : nil
  }

  @concurrent
  private nonisolated func copy(_ source: URL, to target: URL) async throws {
    let files = FileManager.default
    try? files.removeItem(at: target)
    try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    // A clone on the same volume, so this takes neither time nor space.
    try files.copyItem(at: source, to: target)
  }

  private func discardStaging() { try? FileManager.default.removeItem(at: staging) }

  /// A running helper opens files by path, its certificates among them, so replacing the folder under it breaks its
  /// next request. The swap waits for it.
  private func swapIn() async throws {
    isSwapPending = true
    defer { isSwapPending = false }
    if running > 0 { await withCheckedContinuation { idleWaiters.append($0) } }
    let files = FileManager.default
    try? files.removeItem(at: installed)
    try files.moveItem(at: staging, to: installed)
  }
}

import Foundation
import Testing

@testable import MusixKit

struct ChildProcessTests {
  private func shell(
    _ script: String, environment: [String: String] = [:], input: Data = Data(), timeout: Duration = .seconds(20)
  ) async throws -> ChildProcess.Result {
    try await ChildProcess.run(
      URL(filePath: "/bin/sh"), ["-c", script], environment: environment, input: input, timeout: timeout)
  }

  private func isRunning(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

  private func waitUntilGone(_ pid: pid_t) async throws -> Bool {
    for _ in 0..<100 {
      if !isRunning(pid) { return true }
      try await Task.sleep(for: .milliseconds(20))
    }
    return false
  }

  @Test func itPassesInputAndCollectsOutput() async throws {
    let result = try await shell("cat; echo problem >&2; exit 3", input: Data("héllo".utf8))
    #expect(result.status == 3)
    #expect(String(decoding: result.output, as: UTF8.self) == "héllo")
    #expect(String(decoding: result.errors, as: UTF8.self) == "problem\n")
  }

  /// More than a pipe holds, both ways at once: writing everything before reading anything would hang.
  @Test func largeInputAndOutputDoNotBlockEachOther() async throws {
    let input = Data((0..<4_000_000).map { UInt8(truncatingIfNeeded: $0) })
    let result = try await shell("cat", input: input)
    #expect(result.output == input)
  }

  @Test func aChildThatIgnoresItsInputIsFine() async throws {
    let result = try await shell("exit 0", input: Data(count: 1_000_000))
    #expect(result.status == 0)
  }

  @Test func theEnvironmentIsExactlyWhatWasGiven() async throws {
    let result = try await ChildProcess.run(
      URL(filePath: "/usr/bin/env"), environment: ["ONLY": "this"], timeout: .seconds(20))
    #expect(String(decoding: result.output, as: UTF8.self) == "ONLY=this\n")
  }

  @Test func aMissingProgramIsAnError() async {
    await #expect(throws: ChildProcess.CouldNotStart(code: ENOENT)) {
      try await ChildProcess.run(URL(filePath: "/nowhere/at-all"), environment: [:], timeout: .seconds(20))
    }
  }

  @Test func aSignalIsNotAnExitStatus() async throws {
    #expect(try await shell("kill -TERM $$").status == nil)
  }

  @Test func aTimeoutStopsWhatTheChildStartedToo() async throws {
    let file = URL.temporaryDirectory.appending(path: "musix-pid-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    await #expect(throws: ChildProcess.TimedOut()) {
      try await shell(
        "/bin/sleep 60 & echo $! > '\(file.path(percentEncoded: false))'; wait", timeout: .milliseconds(700))
    }
    let pid = try #require(pid_t(String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines)))
    #expect(try await waitUntilGone(pid))
  }

  @Test func cancellingStopsIt() async throws {
    let began = ContinuousClock.now
    let task = Task { try await shell("/bin/sleep 60") }
    try await Task.sleep(for: .milliseconds(200))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(ContinuousClock.now - began < .seconds(10))
  }

  @Test func aTaskCancelledBeforehandStartsNothing() async throws {
    let file = URL.temporaryDirectory.appending(path: "musix-never-\(UUID().uuidString)")
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await shell("touch '\(file.path(percentEncoded: false))'")
    }
    await #expect(throws: (any Error).self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
  }

  /// A helper that exits while something it started still holds its output open.
  @Test func whatIsLeftBehindDoesNotKeepItWaiting() async throws {
    let began = ContinuousClock.now
    let result = try await shell("/bin/sleep 60 & echo done")
    #expect(String(decoding: result.output, as: UTF8.self) == "done\n")
    #expect(ContinuousClock.now - began < .seconds(10))
  }

  @Test func manyAtOnceAllFinish() async throws {
    try await withThrowingTaskGroup(of: String.self) { group in
      for n in 0..<40 {
        group.addTask {
          String(decoding: try await shell("cat", input: Data("\(n)".utf8)).output, as: UTF8.self)
        }
      }
      var seen: Set<String> = []
      for try await output in group { seen.insert(output) }
      #expect(seen == Set((0..<40).map(String.init)))
    }
  }
}

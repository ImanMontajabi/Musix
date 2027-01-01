import Foundation
import Testing

@testable import MusixKit

struct LineChildTests {
  private func shell(_ script: String) throws -> LineChild {
    try LineChild(URL(filePath: "/bin/sh"), ["-c", script], environment: ["PATH": "/usr/bin:/bin"])
  }
  private func all(_ child: LineChild) async -> [String] {
    var lines: [String] = []
    for await line in child.lines { lines.append(String(decoding: line, as: UTF8.self)) }
    return lines
  }

  @Test(.timeLimit(.minutes(1))) func whatIsSaidIsAnsweredLineByLine() async throws {
    let child = try shell(#"while read -r line; do echo "got $line"; done"#)
    child.send(Data("one".utf8))
    var answers = child.lines.makeAsyncIterator()
    #expect(await answers.next() == Data("got one".utf8))
    child.send(Data("two".utf8))
    #expect(await answers.next() == Data("got two".utf8))
    child.close()
    #expect(await answers.next() == nil)
  }

  @Test(.timeLimit(.minutes(1))) func aLongLineArrivesWhole() async throws {
    let child = try shell("head -c 300000 /dev/zero | tr '\\0' x; echo; echo end")
    let lines = await all(child)
    #expect(lines.map(\.count) == [300_000, 3])
  }

  @Test(.timeLimit(.minutes(1))) func oneThatDoesNotLeaveIsKilledWithWhatItStarted() async throws {
    let child = try shell("sleep 600 & echo $!; trap '' TERM; while :; do sleep 1; done")
    var lines = child.lines.makeAsyncIterator()
    let grandchild = try #require(await lines.next().flatMap { pid_t(String(decoding: $0, as: UTF8.self)) })
    child.close(within: 0.2)
    #expect(await lines.next() == nil)
    for _ in 0..<200 where kill(grandchild, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(kill(grandchild, 0) == -1)
  }

  @Test(.timeLimit(.minutes(1))) func talkingToOneThatHasGoneDoesNoHarm() async throws {
    let child = try shell("echo bye")
    #expect(await all(child) == ["bye"])
    child.send(Data("anyone?".utf8))
    child.close(within: 0)
    child.stop()
  }
}

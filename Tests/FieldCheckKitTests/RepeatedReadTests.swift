import CryptoKit
import Foundation
import Testing
@testable import FieldCheckKit
@testable import FieldTapeKit

@MainActor
@Suite struct RepeatedReadTests {
    private let path = "tapes/repeated/track_1.wav"

    private func simulator() -> SimulatedMTPDevice {
        SimulatedMTPDevice(contents: [.folder("tapes", [.folder("repeated", [.file("track_1.wav", Data(repeating: 7, count: 5_000), format: PTPObjectFormat.wav)])])])
    }

    @Test func readsTheFileEachTimeAndSendsOnlyReads() async {
        let simulator = simulator()
        var lines: [String] = []
        let outcome = await RepeatedRead.run(.init(path), times: 3, on: .simulated(simulator)) { lines.append($0) }
        #expect(outcome == RepeatedRead.Outcome(succeeded: 3, failure: nil))
        #expect(lines.count == 3 && lines[0].hasPrefix("1 of 3: 5000 bytes in ") && lines[2].hasSuffix("the same bytes"))
        let sent = await simulator.sentOperations
        #expect(sent.filter { $0 == PTPOperation.getObject.rawValue }.count == 3)
        #expect(Set(sent).isSubset(of: [PTPOperation.getObjectHandles.rawValue, PTPOperation.getObjectInfo.rawValue,
                                        PTPOperation.getObject.rawValue]))
    }

    @Test func stopsAtTheFirstReadThatFails() async {
        let simulator = simulator()
        let device = FieldDevice.simulated(simulator, timeout: .milliseconds(100), slowAfter: .milliseconds(50))
        // One read, to count its requests, then every request from the second read's on goes unanswered.
        _ = await RepeatedRead.run(.init(path), times: 1, on: device) { _ in }
        let perRead = await simulator.requestCount
        await simulator.add(faults: [.silent(fromRequest: perRead * 2)])
        var lines: [String] = []
        let outcome = await RepeatedRead.run(.init(path), times: 5, on: device) { lines.append($0) }
        #expect(outcome.succeeded == 0 && outcome.failure?.hasPrefix("read 1 failed after ") == true)
        #expect(lines.count == 1, "nothing is read after a failure")
        #expect(await simulator.requestCount == perRead * 2)
    }

    @Test func stopsWhenTheBytesDiffer() async {
        let simulator = simulator()
        let device = FieldDevice.simulated(simulator)
        _ = await RepeatedRead.run(.init(path), times: 1, on: device) { _ in }
        let perRead = await simulator.requestCount
        await simulator.add(faults: [.shortData(request: perRead * 3, keeping: 100)])
        let outcome = await RepeatedRead.run(.init(path), times: 5, on: device) { _ in }
        #expect(outcome.succeeded == 1 && outcome.failure?.hasPrefix("read 2 differs from the first") == true)
    }

    @Test func readsInPiecesAfterOneListing() async {
        let simulator = SimulatedMTPDevice(contents: [.folder("tapes", [.folder("repeated", [
            .file("track_1.wav", Data(repeating: 7, count: 150_000), format: PTPObjectFormat.wav)])])])
        let outcome = await RepeatedRead.run(.init(path), times: 2, method: .pieces64K, on: .simulated(simulator)) { _ in }
        #expect(outcome == RepeatedRead.Outcome(succeeded: 2, failure: nil))
        let sent = await simulator.sentOperations
        #expect(sent.filter { $0 == PTPOperation.getPartialObject.rawValue }.count == 6, "three pieces, twice")
        #expect(!sent.contains(PTPOperation.getObject.rawValue))
        #expect(sent.filter { $0 == PTPOperation.getObjectHandles.rawValue }.count == 3, "one listing of each folder")
    }

    @Test func piecesCoverOnlyTheStartOfALargeFile() async {
        let simulator = SimulatedMTPDevice(contents: [.folder("tapes", [.folder("repeated", [
            .file("track_1.wav", Data(count: 5 << 20), format: PTPObjectFormat.wav)])])])
        var lines: [String] = []
        _ = await RepeatedRead.run(.init(path), times: 1, method: .pieces1M, on: .simulated(simulator)) { lines.append($0) }
        #expect(lines.first?.hasPrefix("1 of 1: 4194304 bytes in ") == true)
        #expect(await simulator.sentOperations.filter { $0 == PTPOperation.getPartialObject.rawValue }.count == 4)
    }

    @Test func smallPiecesFitOneUSBReadWithTheirHeader() async throws {
        #expect(try #require(RepeatedRead.Method.pieces16K.pieceSize) + 12 <= 16 << 10)
        #expect((16_000 + 12) % 512 != 0, "it ends in a short packet")
        let simulator = SimulatedMTPDevice(contents: [.folder("tapes", [.folder("repeated", [
            .file("track_1.wav", Data((0..<5 << 20).map { UInt8(truncatingIfNeeded: $0 / 7) }), format: PTPObjectFormat.wav)])])])
        var lines: [String] = []
        let outcome = await RepeatedRead.run(.init(path), times: 2, method: .pieces16K, on: .simulated(simulator)) { lines.append($0) }
        #expect(outcome == RepeatedRead.Outcome(succeeded: 2, failure: nil))
        #expect(lines.first?.hasPrefix("1 of 2: 4194304 bytes in ") == true)
        // 262 full pieces of the first 4 MiB, and one of 2,304 bytes, each time.
        #expect(await simulator.sentOperations.filter { $0 == PTPOperation.getPartialObject.rawValue }.count == 2 * 263)
    }

    @Test func smallPiecesCanReadTheEndOfTheFile() async throws {
        let contents = Data((0..<5 << 20).map { UInt8(truncatingIfNeeded: $0 / 7) })
        let simulator = SimulatedMTPDevice(contents: [.folder("tapes", [.folder("repeated", [
            .file("track_1.wav", contents, format: PTPObjectFormat.wav)])])])
        var lines: [String] = []
        let outcome = await RepeatedRead.run(.init(path), times: 1, method: .pieces16KAtEnd, on: .simulated(simulator)) { lines.append($0) }
        #expect(outcome == RepeatedRead.Outcome(succeeded: 1, failure: nil))
        let tail = contents.suffix(4 << 20)
        let hex = SHA256.hash(data: tail).map { String(format: "%02x", $0) }.joined()
        let line = try #require(lines.first)
        #expect(line.hasPrefix("1 of 1: 4194304 bytes in ") && line.contains("SHA-256 \(hex)"), "the last 4 MiB")
        #expect(line.contains(", from offset \(1 << 20), ") && line.contains(" in the first 10, ") && line.hasSuffix(" in the last 10"))
        #expect(await simulator.sentOperations.filter { $0 == PTPOperation.getPartialObject.rawValue }.count == 263)
    }

    @Test func pieceCostLeavesOutTheShortLastPiece() {
        let times = Array(repeating: Duration.milliseconds(100), count: 10) + Array(repeating: .milliseconds(300), count: 10)
            + [.milliseconds(5)]
        #expect(RepeatedRead.cost(times) == "100ms a piece in the first 10, 300ms a piece in the last 10")
        #expect(RepeatedRead.cost([.milliseconds(40), .milliseconds(20)]) == "40ms a piece in the first 1, 40ms a piece in the last 1")
    }

    @Test func recoveryNeedsASessionToReopen() async {
        let outcome = await StallRecovery.run(on: .simulated())
        #expect(outcome == StallRecovery.Outcome(answered: false, summary: "this connection has no session to reopen"))
    }
}

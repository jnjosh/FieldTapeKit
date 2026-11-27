import Foundation
import Synchronization
import Testing
@testable import FieldTapeKit

private let le16 = Bytes.le16, le32 = Bytes.le32
private let getDeviceInfo = PTPOperation.getDeviceInfo.rawValue

@Suite struct MTPSessionTests {
    /// A request is never slow here, however slow the test machine, so an unreadable answer is never taken for a
    /// stall. A request with no answer still times out quickly.
    private func session(_ transport: any MTPTransport) -> MTPSession {
        MTPSession(transport: transport, timeout: .milliseconds(100), slowAfter: .seconds(60))
    }

    @Test func returnsPayloadWithoutContainerAndResponseParams() async throws {
        let wrapped = le32(16) + le16(PTPContainerType.data) + le16(0x1009) + le32(1) + [9, 8, 7, 6]
        let transport = ScriptedTransport { _, _ in ScriptedTransport.reply(wrapped, params: [4]) }
        let reply = try await session(transport).send(.getObject, [0x42])
        #expect(Array(reply.payload) == [9, 8, 7, 6])
        #expect(reply.params == [4])
        #expect(await transport.sent == [.init(operation: 0x1009, transactionID: 1, params: [0x42])])
    }

    @Test func transactionIDsCountUp() async throws {
        let transport = ScriptedTransport { _, _ in ScriptedTransport.reply(Bytes.le32(0)) }
        let session = session(transport)
        for _ in 0..<3 { _ = try await session.storageIDs() }
        #expect(await transport.sent.map(\.transactionID) == [1, 2, 3])
    }

    @Test(arguments: [UInt16(0x2002), 0x2003, 0x2009])
    func reportsARefusalWithItsResponseCode(code: UInt16) async {
        let transport = ScriptedTransport { _, _ in ScriptedTransport.reply(code: code) }
        await #expect(throws: MTPError.refused(.getObjectInfo, responseCode: code)) {
            try await session(transport).objectInfo(7)
        }
        #expect(await transport.sent.count == 1, "a refusal isn't retried, and no OpenSession is sent")
    }

    @Test func reportsAnUnreadableResponse() async {
        let transport = ScriptedTransport { _, _ in MTPTransaction(data: Data(), response: Data([1, 2, 3])) }
        await #expect(throws: MTPError.unreadableResponse(.getStorageIDs)) { try await session(transport).storageIDs() }
    }

    @Test func passesOnATransportError() async {
        struct Unplugged: Error {}
        let transport = ScriptedTransport { _, _ in throw Unplugged() }
        await #expect(throws: Unplugged.self) { try await session(transport).storageIDs() }
    }

    @Test func overlappingCallersAreSentOneAtATime() async throws {
        let transport = ScriptedTransport { _, _ in
            try await Task.sleep(for: .milliseconds(5))
            return ScriptedTransport.reply(Bytes.le32(0))
        }
        let session = session(transport)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { _ = try await session.storageIDs() } }
            try await group.waitForAll()
        }
        #expect(await transport.sent.count == 5)
        #expect(await transport.mostInFlight == 1)
    }

    @Test func aSlowRequestIsWaitedForAndItsAnswerUsed() async throws {
        // As the OP-1 did on 2026-11-16: a read stalled, then answered.
        let transport = ScriptedTransport { request, _ in
            if request == 1 { try await Task.sleep(for: .milliseconds(150)) }
            return ScriptedTransport.reply(Bytes.le32(0))
        }
        let session = MTPSession(transport: transport, timeout: .milliseconds(400), slowAfter: .milliseconds(50))
        let lines = Mutex<[String]>([])
        await session.setTrace { line in lines.withLock { $0.append(line) } }
        #expect(try await session.storageIDs() == [])
        #expect(await transport.sent.count == 1, "no ping")
        #expect(await session.isDisconnected == false)
        let trace = lines.withLock { $0 }
        #expect(trace.contains { $0.hasPrefix("⋯ getStorageIDs: no answer after 0.05 seconds, waiting up to 0.4 seconds in all") })
        #expect(trace.last?.hasPrefix("← getStorageIDs 0x2001") == true)
    }

    /// The lines a session's trace has been told.
    private final class Lines: Sendable {
        private let lines = Mutex<[String]>([])
        func append(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }
    }

    @Test func anEmptyAnswerIsLoggedWithWhatCameBack() async {
        // As ImageCaptureCore ends a stall: no error, no response, and perhaps some of the data.
        let transport = ScriptedTransport { _, _ in MTPTransaction(data: Data(count: 3), response: Data()) }
        let session = session(transport)
        let lines = Lines()
        await session.setTrace { lines.append($0) }
        await #expect(throws: MTPError.unreadableResponse(.getObject)) { try await session.object(1) }
        #expect(lines.all.last?.hasPrefix("✕ getObject: unreadable response, 0 bytes, with 3 bytes of data, after ") == true)
    }

    @Test func anObjectsSizeIsLoggedAndNeverItsName() async throws {
        let dataset = PTPObjectInfo.dataset(storageID: 1, format: PTPObjectFormat.wav, size: 1_234, parent: 2, filename: "secret.wav")
        let transport = ScriptedTransport { _, _ in ScriptedTransport.reply([UInt8](dataset)) }
        let session = session(transport)
        let lines = Lines()
        await session.setTrace { lines.append($0) }
        _ = try await session.objectInfo(5)
        #expect(lines.all.last?.hasSuffix("ms, format 0x3008, 1234 bytes") == true)
        #expect(!lines.all.contains { $0.contains("secret") })
    }

    @Test func hostNotesFromBeforeATraceAreKeptForIt() async {
        let session = session(ScriptedTransport { _, _ in ScriptedTransport.reply() })
        for number in 1...25 { await session.hostNote("note \(number)") }
        let lines = Lines()
        await session.setTrace { lines.append($0) }
        #expect(lines.all.count == 20 && lines.all.first == "· note 6" && lines.all.last == "· note 25")
        await session.hostNote("event 0x4006")
        #expect(lines.all.last == "· event 0x4006")
        await session.setTrace { lines.append($0) }
        #expect(lines.all.count == 21, "told once")
    }

    @Test func anEventIsDescribedWithItsCodeAndParameters() {
        // The OP-1's battery event, as the probe logged it (2026-11-08).
        let event = Data([0x18, 0, 0, 0, 4, 0, 6, 0x40, 0, 0, 0, 0, 1, 0x50, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(PTPContainer.eventDescription(event) == "event 0x4006 0x5001 0x0 0x0")
        #expect(PTPContainer.eventDescription(Data([1, 2, 3])) == "event of 3 bytes that couldn't be read")
    }

    /// A transport that can be reopened, and records the order of what happened to it.
    private actor ReopenableTransport: MTPReopenableTransport {
        struct Failure: Error {}
        private(set) var events: [String] = []
        private let hangsOnClose: Bool
        private let failsOnOpen: Bool

        init(hangsOnClose: Bool = false, failsOnOpen: Bool = false) {
            self.hangsOnClose = hangsOnClose
            self.failsOnOpen = failsOnOpen
        }

        func transact(command: Data, dataOut: Data?) async throws -> MTPTransaction {
            events.append("request")
            return ScriptedTransport.reply(Bytes.le32(0))
        }

        func closeSession() async throws {
            events.append("close")
            if hangsOnClose { try await Task.sleep(for: .seconds(3600)) }
        }

        func openSession() async throws {
            events.append("open")
            if failsOnOpen { throw Failure() }
        }
    }

    @Test func reopeningClosesThenOpensAndRequestsGoOn() async throws {
        let transport = ReopenableTransport()
        let session = session(transport)
        #expect(await session.reopen() == .reopened)
        _ = try await session.storageIDs()
        #expect(await transport.events == ["close", "open", "request"], "no MTP operation of its own")
    }

    @Test func reopeningThatHangsOrFailsIsReported() async throws {
        let hanging = session(ReopenableTransport(hangsOnClose: true))
        #expect(await hanging.reopen(timeout: .milliseconds(50)) == .failed("couldn't close the session: no answer after 0.05 seconds"))
        let failing = ReopenableTransport(failsOnOpen: true)
        guard case .failed(let reason) = await session(failing).reopen() else {
            Issue.record("expected a failure")
            return
        }
        #expect(reason.hasPrefix("couldn't open the session: "))
        #expect(await failing.events == ["close", "open"])
        #expect(await session(ScriptedTransport { _, _ in ScriptedTransport.reply() }).reopen() == .unsupported)
    }

    @Test func noAnswerByTheTimeoutIsADisconnect() async throws {
        let transport = ScriptedTransport { _, _ in try await ScriptedTransport.hang() }
        let session = session(transport)
        await #expect(throws: MTPError.lost(.getStorageIDs)) { try await session.storageIDs() }
        #expect(await session.isDisconnected)

        await #expect(throws: MTPError.disconnected) { try await session.storageIDs() }
        #expect(await transport.sent.count == 1, "the request, and no ping")
    }

    @Test func aSlowRequestThatComesBackEmptyIsADisconnect() async throws {
        // As ImageCaptureCore ends a stall on 1.7.3, after which nothing on the connection answers (2026-11-25).
        let transport = ScriptedTransport { _, _ in
            try await Task.sleep(for: .milliseconds(60))
            return MTPTransaction(data: Data(), response: Data())
        }
        let session = MTPSession(transport: transport, timeout: .seconds(5), slowAfter: .milliseconds(30))
        let lines = Lines()
        await session.setTrace { lines.append($0) }
        await #expect(throws: MTPError.lost(.getObject)) { try await session.object(1) }
        #expect(await session.isDisconnected)
        #expect(lines.all.last?.hasSuffix(" ms, so the session is disconnected") == true)
        await #expect(throws: MTPError.disconnected) { try await session.deleteObject(1) }
        #expect(await transport.sent.count == 1, "nothing more is sent, not even a delete")
    }

    @Test func aQuickUnreadableAnswerLeavesTheSessionOpen() async throws {
        let transport = ScriptedTransport { request, _ in
            request == 1 ? MTPTransaction(data: Data(), response: Data()) : ScriptedTransport.reply(Bytes.le32(0))
        }
        // The answer is instant, but a loaded iOS simulator has taken 1.4 s to deliver it, so the line is well clear.
        let session = MTPSession(transport: transport, timeout: .seconds(30), slowAfter: .seconds(10))
        await #expect(throws: MTPError.unreadableResponse(.getStorageIDs)) { try await session.storageIDs() }
        #expect(await session.isDisconnected == false)
        #expect(try await session.storageIDs() == [])
    }

    @Test func aCancelledCallerSendsNothing() async {
        let transport = ScriptedTransport { _, _ in ScriptedTransport.reply(Bytes.le32(0)) }
        let session = session(transport)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await session.storageIDs()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await transport.sent.isEmpty)
    }
}

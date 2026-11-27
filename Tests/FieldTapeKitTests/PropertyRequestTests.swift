import Foundation
import Synchronization
import Testing
@testable import FieldTapeKit

/// libmtp's two property requests before each GetObject, which the session sends when its transport asks
/// (docs/plans/driver-transport.md, step 4).
@Suite struct PropertyRequestTests {
    /// A transport that asks for the requests, around another.
    private struct Asking: MTPTransport {
        let base: any MTPTransport
        var sendsObjectPropertyRequests: Bool { true }
        func transact(command: Data, dataOut: Data?) async throws -> MTPTransaction {
            try await base.transact(command: command, dataOut: dataOut)
        }
    }

    private final class Lines: Sendable {
        private let lines = Mutex<[String]>([])
        func append(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }
    }

    private let track = Data((0..<1_000).map { UInt8($0 % 251) })

    private func simulated() async -> (SimulatedMTPDevice, UInt32) {
        let device = SimulatedMTPDevice()
        let tapes = await device.addFolder("tapes")
        let tape = await device.addFolder("2026-220#02", in: tapes)
        return (device, await device.addFile("track_1.wav", data: track, in: tape))
    }

    @Test func goBeforeEachGetObject() async throws {
        let (device, handle) = await simulated()
        let session = MTPSession(transport: Asking(base: device))
        let lines = Lines()
        await session.setTrace { lines.append($0) }
        _ = try await session.objectInfo(handle)
        #expect(try await session.object(handle) == track)
        #expect(try await session.object(handle) == track)
        let sent = lines.all.filter { $0.hasPrefix("→") }
        let property = String(format: "0x%X", PTPObjectFormat.wav)
        let item = String(format: "0x%X", handle)
        #expect(sent == ["→ getObjectInfo \(item)",
                         "→ getObjectPropsSupported \(property)", "→ getObjectPropValue \(item) 0xDC04", "→ getObject \(item)",
                         "→ getObjectPropsSupported \(property)", "→ getObjectPropValue \(item) 0xDC04", "→ getObject \(item)"])
    }

    @Test func fetchTheFormatWhenItIsntKnown() async throws {
        let (device, handle) = await simulated()
        let transport = ScriptedTransport { _, operation in
            let raw = PTPContainer.command(PTPOperation(rawValue: operation)!, transactionID: 1,
                                           params: operation == PTPOperation.getObjectInfo.rawValue
                                               || operation == PTPOperation.getObject.rawValue ? [handle] : [])
            return try await device.transact(command: raw, dataOut: nil)
        }
        let session = MTPSession(transport: Asking(base: transport))
        _ = try await session.object(handle)
        #expect(await transport.sent.map(\.operation) == [0x1008, 0x9801, 0x9803, 0x1009])
        #expect(await transport.sent[1].params == [UInt32(PTPObjectFormat.wav)])
        #expect(await transport.sent[2].params == [handle, 0xDC04])
    }

    @Test func aRefusalDoesntStopTheRead() async throws {
        let transport = ScriptedTransport { _, operation in
            switch operation {
            case PTPOperation.getObjectInfo.rawValue:
                ScriptedTransport.reply(Array(PTPObjectInfo.dataset(storageID: 1, format: PTPObjectFormat.wav, size: 4,
                                                                    parent: 0, filename: "track_1.wav")))
            case PTPOperation.getObject.rawValue: ScriptedTransport.reply([1, 2, 3, 4])
            default: ScriptedTransport.reply(code: 0x2005)
            }
        }
        let session = MTPSession(transport: Asking(base: transport))
        #expect(Array(try await session.object(7)) == [1, 2, 3, 4])
        #expect(await transport.sent.map(\.operation) == [0x1008, 0x9801, 0x1009], "after a refusal, the second isn't sent")
        #expect(await session.isDisconnected == false)
    }

    @Test func otherTransportsDontSendThem() async throws {
        let (device, handle) = await simulated()
        let session = MTPSession(transport: device)
        let lines = Lines()
        await session.setTrace { lines.append($0) }
        _ = try await session.object(handle)
        #expect(lines.all.filter { $0.hasPrefix("→") } == ["→ getObject " + String(format: "0x%X", handle)])
    }

    @Test func theSimulatedOP1AnswersThem() async throws {
        let (device, handle) = await simulated()
        let session = MTPSession(transport: device)
        var reader = PTPReader(try await session.send(.getObjectPropsSupported, [UInt32(PTPObjectFormat.wav)]).payload)
        let supported = try reader.u16Array()
        #expect(supported.count == 11, "as 1.7.3 answered, in 26 bytes")
        #expect(supported.contains(UInt16(PTPObjectProperty.objectSize)))
        let size = try await session.send(.getObjectPropValue, [handle, PTPObjectProperty.objectSize]).payload
        #expect(Array(size) == Bytes.le64(UInt64(track.count)))
        await #expect(throws: MTPError.refused(.getObjectPropValue, responseCode: 0xA801)) {
            try await session.send(.getObjectPropValue, [handle, 0xDC07])
        }
    }

    @Test func aSimulatedConnectionSaysSo() async {
        #expect(FieldDevice.simulated().transport == .simulated)
    }

    @Test func theDriverTransportAsksForThem() throws {
        #expect(try DriverTransport(connection: FakeDriver { _ in .init() }).sendsObjectPropertyRequests)
    }
}

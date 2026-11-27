import Foundation
import Synchronization
import Testing
@testable import FieldTapeKit

/// libmtp's two property requests before each GetObject, which the session sends with
/// `ReadPattern.propertyRequestsFirst` (docs/plans/driver-transport.md, step 4, and docs/plans/mtp-routes.md, decision 6).
@Suite struct PropertyRequestTests {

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
        let session = MTPSession(transport: device, readPattern: .propertyRequestsFirst)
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
        let session = MTPSession(transport: transport, readPattern: .propertyRequestsFirst)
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
        let session = MTPSession(transport: transport, readPattern: .propertyRequestsFirst)
        #expect(Array(try await session.object(7)) == [1, 2, 3, 4])
        #expect(await transport.sent.map(\.operation) == [0x1008, 0x9801, 0x1009], "after a refusal, the second isn't sent")
        #expect(await session.isDisconnected == false)
    }

    @Test func aTransportsDefaultIsUsedUnlessTheSessionIsToldOtherwise() async throws {
        let (device, _) = await simulated()
        #expect(await MTPSession(transport: device).readPattern == .getObjectOnly)
        #expect(await MTPSession(transport: device, readPattern: .propertyRequestsFirst).readPattern == .propertyRequestsFirst)
        let driver = try DriverTransport(connection: FakeDriver { _ in .init() })
        #expect(await MTPSession(transport: driver).readPattern == .propertyRequestsFirst)
        #expect(await MTPSession(transport: driver, readPattern: .getObjectOnly).readPattern == .getObjectOnly)
        #expect(await MTPSession(transport: ScriptedTransport { _, _ in ScriptedTransport.reply() }).readPattern == .getObjectOnly)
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

    @Test func aSimulatedConnectionSaysSo() async throws {
        #expect(FieldDevice.simulated().transport == .simulated)
        #expect(FieldDevice.simulated().usb == .op1)
        let connected = try await FieldDevice.connect(over: SimulatedMTPDevice())
        #expect(connected.transport == .simulated)
        #expect(connected.usb == .op1)
        #expect(connected.driverConnection == nil)
    }

    @Test func aTransportThatDoesntSayIsAnother() async throws {
        let (device, _) = await simulated()
        let connected = try await FieldDevice.connect(over: ScriptedTransport { _, operation in
            let raw = PTPContainer.command(PTPOperation(rawValue: operation)!, transactionID: 1,
                                           params: operation == PTPOperation.getStorageInfo.rawValue ? [SimulatedMTPDevice.storageID] : [])
            return try await device.transact(command: raw, dataOut: nil)
        })
        #expect(connected.transport == .other)
        #expect(connected.usb == nil)
        #expect(await connected.session.readPattern == .getObjectOnly)
    }

    @Test func connectingCanChooseTheReadPattern() async throws {
        let device = try await FieldDevice.connect(over: SimulatedMTPDevice(), readPattern: .propertyRequestsFirst)
        #expect(await device.session.readPattern == .propertyRequestsFirst)
    }
}

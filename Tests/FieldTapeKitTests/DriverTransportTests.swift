import FieldTapeDriverInterface
import Foundation
import Synchronization
import Testing
@testable import FieldTapeKit

/// `DriverTransport` against a fake FieldTapeDriver, which answers each request with what the test's handler returns
/// and fits it into the reply as the driver does: what doesn't fit is dropped.
@Suite struct DriverTransportTests {
    private static let objectInfo = PTPOperation.getObjectInfo.rawValue
    private static let getObject = PTPOperation.getObject.rawValue

    @Test func opensTheSessionAsTransactionZero() async throws {
        let driver = FakeDriver { _ in .init() }
        try await DriverTransport(connection: driver).openSession()
        #expect(driver.requests.map(\.operation) == [0x1002])
        #expect(driver.requests.first?.transactionID == 0)
        #expect(driver.requests.first?.params == [1])
    }

    @Test func usesASessionThatsAlreadyOpen() async throws {
        let driver = FakeDriver { _ in .init(code: 0x201E) }
        try await DriverTransport(connection: driver).openSession()
    }

    @Test func reportsARefusedSession() async throws {
        let driver = FakeDriver { _ in .init(code: 0x2002) }
        await #expect(throws: MTPError.refused(.openSession, responseCode: 0x2002)) {
            try await DriverTransport(connection: driver).openSession()
        }
    }

    @Test func refusesADriverOfAnotherInterfaceVersion() {
        let driver = FakeDriver(interfaceVersion: UInt32(FIELD_TAPE_DRIVER_INTERFACE_VERSION) + 1) { _ in .init() }
        #expect(throws: DriverTransportError.interfaceVersion(UInt32(FIELD_TAPE_DRIVER_INTERFACE_VERSION) + 1)) {
            try DriverTransport(connection: driver)
        }
    }

    @Test func numbersTransactionsAndRebuildsTheResponse() async throws {
        let driver = FakeDriver { _ in .init(data: [1, 2, 3], params: [7, 8]) }
        let transport = try DriverTransport(connection: driver)
        try await transport.openSession()
        let first = try await transport.transact(command: command(0x1004, id: 41), dataOut: nil)
        let second = try await transport.transact(command: command(0x1004, id: 42), dataOut: nil)
        #expect(driver.requests.map(\.transactionID) == [0, 1, 2], "the session's own numbers are replaced")
        #expect(Array(first.data) == [1, 2, 3])
        #expect(Array(first.response) == Bytes.le32(20) + Bytes.le16(3) + Bytes.le16(0x2001) + Bytes.le32(1)
                + Bytes.le32(7) + Bytes.le32(8))
        #expect(PTPContainer.responseParams(second.response) == [7, 8])
    }

    @Test func sendsTheDataGoingOut() async throws {
        let driver = FakeDriver { _ in .init(params: [0x10001, 0x20, 0x55]) }
        let transport = try DriverTransport(connection: driver)
        let dataset = pattern(300)
        let reply = try await transport.transact(command: command(0x100C, params: [0x10001, 0x20]), dataOut: dataset)
        #expect(driver.requests.first?.dataOut == dataset)
        #expect(PTPContainer.responseParams(reply.response) == [0x10001, 0x20, 0x55])

        _ = try await transport.transact(command: command(0x100D), dataOut: Data())
        #expect(driver.requests.last?.dataOut == Data(), "an empty data phase is still a data phase")
        _ = try await transport.transact(command: command(0x100B, params: [0x55, 0]), dataOut: nil)
        #expect(driver.requests.last?.dataOut == nil)
    }

    @Test func makesRoomForAnObjectFromItsInfo() async throws {
        let size = 1_000_000
        let file = pattern(size)
        let driver = FakeDriver { request in
            switch request.operation {
            case Self.objectInfo:
                .init(data: Array(PTPObjectInfo.dataset(storageID: 0x10001, format: PTPObjectFormat.wav,
                                                        size: UInt32(size), parent: 0x20, filename: "track_1.wav")))
            default:
                .init(data: Array(file))
            }
        }
        let transport = try DriverTransport(connection: driver)
        _ = try await transport.transact(command: command(Self.objectInfo, params: [0x33]), dataOut: nil)
        let read = try await transport.transact(command: command(Self.getObject, params: [0x33]), dataOut: nil)
        #expect(read.data == file)
        #expect(driver.requests.count == 2, "it fit the first time")
        #expect(driver.requests.last.map { $0.replyCapacity >= Int(FIELD_TAPE_DRIVER_HEADER_SIZE) + size } == true)
    }

    @Test func makesRoomForAPartialRead() async throws {
        let driver = FakeDriver { _ in .init(data: Array(repeating: 9, count: 500_000)) }
        let transport = try DriverTransport(connection: driver)
        let read = try await transport.transact(command: command(0x101B, params: [0x33, 0, 500_000]), dataOut: nil)
        #expect(read.data.count == 500_000)
        #expect(driver.requests.count == 1)
    }

    @Test func readsAgainWithRoomWhenAnAnswerDidntFit() async throws {
        let file = pattern(DriverTransport.defaultCapacity + 70_000)
        let driver = FakeDriver { _ in .init(data: Array(file)) }
        let transport = try DriverTransport(connection: driver)
        let read = try await transport.transact(command: command(Self.getObject, params: [0x44]), dataOut: nil)
        #expect(read.data == file)
        #expect(driver.requests.count == 2)
        #expect(driver.requests.map(\.transactionID) == [1, 2], "the second read is a new transaction")
        #expect(PTPContainer.responseCode(read.response) == PTPResponseCode.ok)
    }

    @Test func doesntSendAWriteAgain() async throws {
        let driver = FakeDriver { _ in .init(data: Array(repeating: 1, count: DriverTransport.defaultCapacity + 1)) }
        let transport = try DriverTransport(connection: driver)
        await #expect(throws: DriverTransportError.answerTooLarge(DriverTransport.defaultCapacity + 1)) {
            try await transport.transact(command: command(0x100C, params: [1, 2]), dataOut: Data([1]))
        }
        #expect(driver.requests.count == 1)
    }

    @Test func aFailedTransferLosesTheConnection() async throws {
        let driver = FakeDriver { _ in .init(ioError: Int32(bitPattern: 0xE000_02D6)) }
        let transport = try DriverTransport(connection: driver)
        await #expect(throws: MTPError.disconnected) {
            try await transport.transact(command: command(Self.getObject, params: [1]), dataOut: nil)
        }
        await #expect(throws: MTPError.disconnected) {
            try await transport.transact(command: command(0x1004), dataOut: nil)
        }
        #expect(driver.requests.count == 1, "nothing is sent after the connection is lost")
    }

    @Test func aFailedCallLosesTheConnection() async throws {
        let driver = FakeDriver(failCalls: true) { _ in .init() }
        let transport = try DriverTransport(connection: driver)
        await #expect(throws: MTPError.disconnected) {
            try await transport.transact(command: command(0x1004), dataOut: nil)
        }
    }

    @Test func nothingIsSentOnceRemoved() async throws {
        let driver = FakeDriver { _ in .init() }
        let transport = try DriverTransport(connection: driver)
        transport.markRemoved()
        await #expect(throws: MTPError.disconnected) {
            try await transport.transact(command: command(0x1004), dataOut: nil)
        }
        #expect(driver.requests.isEmpty)
    }

    @Test func aStallEndsTheSession() async throws {
        let driver = FakeDriver { request in
            switch request.operation {
            case Self.getObject: .init(ioError: Int32(bitPattern: 0xE000_02D6))
            case Self.objectInfo: .init(data: Array(PTPObjectInfo.dataset(storageID: 0x10001, format: PTPObjectFormat.wav,
                                                                          size: 4, parent: 0x20, filename: "track_1.wav")))
            default: .init(data: Bytes.le32(0))
            }
        }
        let session = MTPSession(transport: try DriverTransport(connection: driver))
        _ = try await session.storageIDs()
        await #expect(throws: MTPError.lost(.getObject)) { try await session.object(5) }
        #expect(await session.isDisconnected)
        await #expect(throws: MTPError.disconnected) { try await session.storageIDs() }
        #expect(driver.requests.map(\.operation) == [0x1004, 0x1008, 0x9801, 0x9803, 0x1009], "nothing after the stall")
    }

    @Test func connectsAFieldDevice() async throws {
        // The simulated OP-1's answers to what connecting sends, collected first, so the fake answers without waiting.
        let simulator = SimulatedMTPDevice()
        var answers: [UInt16: FakeDriver.Answer] = [:]
        for operation: PTPOperation in [.getDeviceInfo, .getStorageIDs, .getStorageInfo] {
            let params: [UInt32] = operation == .getStorageInfo ? [SimulatedMTPDevice.storageID] : []
            let transaction = try await simulator.transact(
                command: PTPContainer.command(operation, transactionID: 1, params: params), dataOut: nil)
            answers[operation.rawValue] = .init(data: Array(PTPContainer.payload(transaction.data, for: operation)),
                                                code: PTPContainer.responseCode(transaction.response) ?? 0,
                                                params: PTPContainer.responseParams(transaction.response))
        }
        let answered = answers
        let driver = FakeDriver { request in answered[request.operation] ?? .init(code: 0x201E) }
        let transport = try DriverTransport(connection: driver)
        try await transport.openSession()
        let device = try await FieldDevice.connect(over: transport)
        #expect(device.info.model == "OP-1")
        #expect(device.transport == .fieldTapeDriver)
        #expect(device.usb == USBIdentity.op1, "the USB product string is the name")
        #expect(device.driverConnection?.openSessionResponse == 0x201E, "the fake driver says a session was already open")
        #expect(device.driverConnection?.interfaceNumber == Int(transport.info.interfaceNumber))
        #expect(await device.session.readPattern == .propertyRequestsFirst)
        #expect(driver.requests.map { $0.operation } == [0x1002, 0x1001, 0x1004, 0x1005])
    }

    /// Bytes that differ at the start, the middle and the end, made cheaply, since debug builds are slow at
    /// byte-by-byte loops and these tests run beside timing-sensitive ones.
    private func pattern(_ count: Int) -> Data {
        var data = Data(repeating: 0x5A, count: count)
        for index in [0, count / 2, count - 1] where index >= 0 && index < count { data[index] = UInt8(index % 255) &+ 1 }
        return data
    }

    private func command(_ operation: UInt16, id: UInt32 = 1, params: [UInt32] = []) -> Data {
        Data(Bytes.le32(UInt32(12 + 4 * params.count)) + Bytes.le16(1) + Bytes.le16(operation) + Bytes.le32(id)
             + params.flatMap(Bytes.le32))
    }
}

/// A fake FieldTapeDriver. It decodes each request, asks the handler for the answer, and writes the reply as the
/// driver does, with the data that fits and the data container's whole length.
final class FakeDriver: DriverConnection, @unchecked Sendable {
    struct Request: Sendable {
        let operation: UInt16
        let transactionID: UInt32
        let params: [UInt32]
        let command: Data
        let dataOut: Data?
        let replyCapacity: Int
    }

    struct Answer {
        var data: [UInt8]? = nil
        var code: UInt16 = 0x2001
        var params: [UInt32] = []
        var ioError: Int32 = 0

        init(data: [UInt8]? = nil, code: UInt16 = 0x2001, params: [UInt32] = [], ioError: Int32 = 0) {
            self.data = data
            self.code = code
            self.params = params
            self.ioError = ioError
        }
    }

    private let handler: @Sendable (Request) -> Answer
    private let interfaceVersion: UInt32
    private let failCalls: Bool
    private let recorded = Mutex<[Request]>([])
    var requests: [Request] { recorded.withLock { $0 } }

    init(interfaceVersion: UInt32 = UInt32(FIELD_TAPE_DRIVER_INTERFACE_VERSION), failCalls: Bool = false,
         _ handler: @escaping @Sendable (Request) -> Answer) {
        self.handler = handler
        self.interfaceVersion = interfaceVersion
        self.failCalls = failCalls
    }

    func info() throws(DriverConnectionError) -> FieldTapeDriverInfo {
        var info = FieldTapeDriverInfo()
        info.interfaceVersion = interfaceVersion
        info.idVendor = 0x2367
        info.idProduct = 0x0102
        info.maxPacketSize = 512
        withUnsafeMutableBytes(of: &info.productName) { $0.copyBytes(from: Array("OP-1".utf8)) }
        return info
    }

    func transact(_ request: Data, replyCapacity: Int) throws(DriverConnectionError) -> Data {
        guard !failCalls else { throw DriverConnectionError(code: Int32(bitPattern: 0xE000_02C0)) }
        let header = request.withUnsafeBytes { $0.loadUnaligned(as: FieldTapeDriverRequest.self) }
        let command = withUnsafeBytes(of: header.command) { Data($0.prefix(Int(header.commandLength))) }
        var reader = PTPReader(command)
        _ = try? reader.u32()
        _ = try? reader.u16()
        let operation = (try? reader.u16()) ?? 0
        let id = (try? reader.u32()) ?? 0
        var params: [UInt32] = []
        while let param = try? reader.u32() { params.append(param) }
        let headerSize = Int(FIELD_TAPE_DRIVER_HEADER_SIZE)
        let dataOut = header.hasDataOut != 0 ? request.subdata(in: headerSize..<headerSize + Int(header.dataOutLength)) : nil
        let made = Request(operation: operation, transactionID: id, params: params, command: command, dataOut: dataOut,
                           replyCapacity: replyCapacity)
        recorded.withLock { $0.append(made) }

        let answer = handler(made)
        var reply = FieldTapeDriverReply()
        reply.ioError = answer.ioError
        var data: [UInt8] = []
        if answer.ioError == 0 {
            reply.responseCode = answer.code
            reply.responseParameterCount = UInt16(min(answer.params.count, 5))
            withUnsafeMutableBytes(of: &reply.responseParameters) { buffer in
                for (index, param) in answer.params.prefix(5).enumerated() {
                    buffer.storeBytes(of: param, toByteOffset: index * 4, as: UInt32.self)
                }
            }
            if let full = answer.data {
                reply.dataContainerLength = UInt32(12 + full.count)
                data = Array(full.prefix(replyCapacity - headerSize))
                reply.dataLength = UInt32(data.count)
            }
        }
        var output = Data(count: replyCapacity)
        output.withUnsafeMutableBytes { buffer in
            withUnsafeBytes(of: reply) { buffer.copyBytes(from: $0) }
            if !data.isEmpty { (buffer.baseAddress! + headerSize).copyMemory(from: data, byteCount: data.count) }
        }
        return output
    }

    func close() {}
}

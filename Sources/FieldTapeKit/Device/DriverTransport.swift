import Foundation
internal import FieldTapeDriverInterface
import os
import Synchronization

/// The calls ``DriverTransport`` makes on FieldTapeDriver's user client (FieldTapeDriverInterface.h). IOKit in an app,
/// and a fake in tests. Each call blocks until the driver answers, for a second or more on a large file.
protocol DriverConnection: Sendable {
    /// Selector 0: what the driver claimed, and its interface version.
    func info() throws(DriverConnectionError) -> FieldTapeDriverInfo
    /// Selector 1: `request` is a `FieldTapeDriverRequest` and any data going out, and the reply, a
    /// `FieldTapeDriverReply` and any data that came back, has room for `replyCapacity` bytes.
    func transact(_ request: Data, replyCapacity: Int) throws(DriverConnectionError) -> Data
    func close()
}

/// An IOKit call to the driver that failed, with its `kern_return_t`.
struct DriverConnectionError: Error, Equatable {
    let code: Int32
}

/// Sends PTP transactions through FieldTapeDriver, FieldTapeKit's USB driver for the iPad (ADR 0004).
///
/// What ImageCaptureCore did for ``ImageCaptureTransport``, it does here:
/// - **It opens the MTP session,** with OpenSession, which ImageCaptureCore sent by itself.
/// - **It numbers the transactions,** as ImageCaptureCore replaced `MTPSession`'s numbers with its own: OpenSession is
///   0, and each transaction after it gets the next.
/// - **It sizes each answer's buffer.** The driver can't grow it, so the transport keeps each object's size from the
///   GetObjectInfo answers it carries, which `FieldDevice` fetches fresh before every read. A GetPartialObject gets
///   room for its length. If an answer still doesn't fit, the driver drops the rest, and a request with no data going
///   out, which only reads, is sent once more with room for it.
///
/// A failed USB transfer, as in a stall, or an IOKit call that fails, as after an unplug, throws
/// `MTPError.disconnected`, and the session ends: on 1.7.3 nothing recovers the OP-1 but leaving MTP mode
/// (docs/plans/driver-transport.md, decision 4). After that the transport sends nothing.
///
/// Each call runs on the transport's own serial queue, since it blocks, never on Swift's cooperative thread pool.
final class DriverTransport: MTPTransport, @unchecked Sendable {
    /// The buffer for an answer whose size isn't known, such as a listing.
    static let defaultCapacity = 256 << 10
    /// The driver takes output larger than 4 KiB as memory it maps, so every reply buffer is at least this.
    private static let smallestReply = 64 << 10
    private static let headerSize = Int(FIELD_TAPE_DRIVER_HEADER_SIZE)
    private static let log = Logger(subsystem: "com.jnjosh.FieldTapeKit", category: "driver")

    private struct State {
        var nextTransactionID: UInt32 = 1
        var sizes: [UInt32: Int] = [:]
        var isLost = false
        var openSessionResponse: UInt16?
    }

    private let connection: any DriverConnection
    private let queue = DispatchQueue(label: "com.jnjosh.FieldTapeKit.driver")
    private let state = Mutex(State())
    /// What the driver claimed.
    let info: FieldTapeDriverInfo

    /// What OpenSession answered, or nil before it's sent: OK, or 0x201E when a session was already open.
    var openSessionResponse: UInt16? { state.withLock { $0.openSessionResponse } }

    /// The device's USB identity, with its USB product string as its name.
    var usb: USBIdentity {
        let name = withUnsafeBytes(of: info.productName) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return USBIdentity(vendorID: Int(info.idVendor), productID: Int(info.idProduct), name: name.isEmpty ? nil : name)
    }

    /// Checks that the driver speaks this interface version.
    init(connection: any DriverConnection) throws {
        let info: FieldTapeDriverInfo
        do {
            info = try connection.info()
        } catch {
            throw MTPError.disconnected
        }
        guard info.interfaceVersion == FIELD_TAPE_DRIVER_INTERFACE_VERSION else {
            Self.log.error("FieldTapeDriver speaks interface \(info.interfaceVersion, privacy: .public), not \(FIELD_TAPE_DRIVER_INTERFACE_VERSION, privacy: .public)")
            throw DriverTransportError.interfaceVersion(info.interfaceVersion)
        }
        self.connection = connection
        self.info = info
    }

    deinit {
        connection.close()
    }

    /// Called when the driver's service goes away, as after an unplug. Every later call throws `disconnected`.
    func markRemoved() {
        state.withLock { $0.isLost = true }
    }

    /// Opens the MTP session, as transaction 0. One that's already open, as after an app relaunch while the driver
    /// kept the OP-1, is used as it is.
    func openSession() async throws {
        let command = PTPContainer.command(.openSession, transactionID: 0, params: [1])
        let reply = try await run { try self.send(command, dataOut: nil, capacity: 0) }
        state.withLock { $0.openSessionResponse = reply.responseCode }
        guard reply.responseCode == PTPResponseCode.ok || reply.responseCode == PTPResponseCode.sessionAlreadyOpen else {
            throw MTPError.refused(.openSession, responseCode: reply.responseCode)
        }
    }

    /// FieldTapeDriver, with what it claimed and how OpenSession answered. It reads as libmtp does by default, with
    /// its two property requests before each GetObject (ADR 0002, safety rule 7).
    var details: TransportDetails {
        TransportDetails(kind: .fieldTapeDriver, usb: usb,
                         driver: DriverConnectionInfo(interfaceNumber: Int(info.interfaceNumber), bulkIn: Int(info.bulkIn),
                                                      bulkOut: Int(info.bulkOut), maxPacketSize: Int(info.maxPacketSize),
                                                      openSessionResponse: openSessionResponse),
                         readPattern: .propertyRequestsFirst)
    }

    func transact(command: Data, dataOut: Data?) async throws -> MTPTransaction {
        try await run { try self.transactNow(command: command, dataOut: dataOut) }
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    // MARK: On the queue

    private func transactNow(command: Data, dataOut: Data?) throws -> MTPTransaction {
        var reader = PTPReader(command)
        let length = try reader.u32()
        _ = try reader.u16()
        let operation = try reader.u16()
        _ = try reader.u32()
        let params = try (0..<max(0, (Int(length) - PTPContainer.headerSize) / 4)).map { _ in try reader.u32() }

        var capacity = capacity(for: operation, params)
        for attempt in 0..<2 {
            var numbered = command
            let id = state.withLock { state in
                defer { state.nextTransactionID &+= 1 }
                return state.nextTransactionID
            }
            numbered.replaceSubrange(8..<12, with: withUnsafeBytes(of: id.littleEndian) { Data($0) })
            let reply = try send(numbered, dataOut: dataOut, capacity: capacity)

            let needed = Int(reply.dataContainerLength) - PTPContainer.headerSize
            if reply.dataContainerLength > 0, reply.data.count < needed {
                Self.log.notice("0x\(String(operation, radix: 16), privacy: .public): \(needed, privacy: .public) bytes didn't fit in \(capacity, privacy: .public)")
                guard dataOut == nil, attempt == 0 else {
                    throw DriverTransportError.answerTooLarge(needed)
                }
                capacity = needed
                continue
            }
            if operation == PTPOperation.getObjectInfo.rawValue, reply.responseCode == PTPResponseCode.ok,
               let handle = params.first, let object = try? PTPObjectInfo(reply.data) {
                state.withLock { $0.sizes[handle] = Int(object.compressedSize) }
            }
            var response = Data()
            response.appendLittleEndian(UInt32(PTPContainer.headerSize + 4 * reply.params.count))
            response.appendLittleEndian(PTPContainerType.response)
            response.appendLittleEndian(reply.responseCode)
            response.appendLittleEndian(id)
            reply.params.forEach { response.appendLittleEndian($0) }
            return MTPTransaction(data: reply.data, response: response)
        }
        // Not reached: the second attempt either returns or throws.
        throw DriverTransportError.answerTooLarge(capacity)
    }

    /// Room for the answer's data: the object's size for a GetObject whose info this transport carried, the length
    /// asked for in a GetPartialObject, and `defaultCapacity` for anything else.
    private func capacity(for operation: UInt16, _ params: [UInt32]) -> Int {
        switch operation {
        case PTPOperation.getObject.rawValue:
            if let handle = params.first, let size = state.withLock({ $0.sizes[handle] }) { return size }
        case PTPOperation.getPartialObject.rawValue:
            if params.count >= 3 { return Int(params[2]) }
        default:
            break
        }
        return Self.defaultCapacity
    }

    private struct Reply {
        var responseCode: UInt16
        var params: [UInt32]
        var data: Data
        var dataContainerLength: UInt32
    }

    /// One call to the driver. A failed call, or a failed USB transfer, ends the connection.
    private func send(_ command: Data, dataOut: Data?, capacity: Int) throws -> Reply {
        guard !state.withLock({ $0.isLost }) else { throw MTPError.disconnected }
        var header = FieldTapeDriverRequest()
        header.commandLength = UInt32(command.count)
        header.hasDataOut = dataOut == nil ? 0 : 1
        header.dataOutLength = UInt32(dataOut?.count ?? 0)
        withUnsafeMutableBytes(of: &header.command) { $0.copyBytes(from: command.prefix($0.count)) }
        var request = Data(count: Self.headerSize)
        request.withUnsafeMutableBytes { buffer in
            withUnsafeBytes(of: header) { buffer.copyBytes(from: $0) }
        }
        if let dataOut { request.append(dataOut) }

        let raw: Data
        do {
            raw = try connection.transact(request, replyCapacity: max(Self.headerSize + capacity, Self.smallestReply))
        } catch {
            state.withLock { $0.isLost = true }
            Self.log.error("The call to FieldTapeDriver failed: \(String(format: "0x%08x", UInt32(bitPattern: error.code)), privacy: .public)")
            throw MTPError.disconnected
        }
        guard raw.count >= MemoryLayout<FieldTapeDriverReply>.size else {
            state.withLock { $0.isLost = true }
            throw MTPError.disconnected
        }
        let reply = raw.withUnsafeBytes { $0.loadUnaligned(as: FieldTapeDriverReply.self) }
        if reply.ioError != 0 {
            state.withLock { $0.isLost = true }
            Self.log.error("A USB transfer failed: \(String(format: "0x%08x", UInt32(bitPattern: reply.ioError)), privacy: .public) after \(reply.writes, privacy: .public) writes and \(reply.reads, privacy: .public) reads, \(reply.dataLength, privacy: .public) of \(reply.dataContainerLength, privacy: .public) bytes back, so the connection is lost")
            throw MTPError.disconnected
        }
        let dataLength = min(Int(reply.dataLength), raw.count - Self.headerSize)
        let params = withUnsafeBytes(of: reply.responseParameters) { Array($0.bindMemory(to: UInt32.self)) }
        return Reply(responseCode: reply.responseCode,
                     params: Array(params.prefix(Int(reply.responseParameterCount))),
                     data: raw.subdata(in: Self.headerSize..<Self.headerSize + max(0, dataLength)),
                     dataContainerLength: reply.dataContainerLength)
    }
}

enum DriverTransportError: Error, Equatable {
    /// The driver speaks another version of FieldTapeDriverInterface.h, so the app embeds a driver that doesn't match
    /// its FieldTapeKit.
    case interfaceVersion(UInt32)
    /// An answer was larger than the room made for it, even when sent again with room for its size.
    case answerTooLarge(Int)
}

/// The IOKit connection to FieldTapeDriver's user client.
final class IOKitDriverConnection: DriverConnection, @unchecked Sendable {
    private let connection: FieldTapeDriverConnection

    /// Opens the user client of the driver's service with this registry ID, from `DriverWatch`.
    ///
    /// - Throws: `DriverConnectionError`, with kIOReturnNotFound if the service is gone.
    init(registryID: UInt64) throws(DriverConnectionError) {
        var connection: FieldTapeDriverConnection = 0
        let result = FieldTapeDriverOpenService(registryID, &connection)
        guard result == 0 else { throw DriverConnectionError(code: result) }
        self.connection = connection
    }

    func info() throws(DriverConnectionError) -> FieldTapeDriverInfo {
        var info = FieldTapeDriverInfo()
        var size = MemoryLayout<FieldTapeDriverInfo>.size
        let result = FieldTapeDriverCall(connection, UInt32(FieldTapeDriverSelectorInfo), nil, 0, &info, &size)
        guard result == 0 else { throw DriverConnectionError(code: result) }
        return info
    }

    func transact(_ request: Data, replyCapacity: Int) throws(DriverConnectionError) -> Data {
        let output = UnsafeMutableRawPointer.allocate(byteCount: replyCapacity, alignment: 16)
        var size = replyCapacity
        let result = request.withUnsafeBytes { input in
            FieldTapeDriverCall(connection, UInt32(FieldTapeDriverSelectorTransact), input.baseAddress, input.count, output, &size)
        }
        guard result == 0 else {
            output.deallocate()
            throw DriverConnectionError(code: result)
        }
        // The driver writes into the buffer it mapped, so the reply is all of it, up to the data's end.
        return Data(bytesNoCopy: output, count: replyCapacity, deallocator: .custom { pointer, _ in pointer.deallocate() })
    }

    func close() {
        FieldTapeDriverClose(connection)
    }
}

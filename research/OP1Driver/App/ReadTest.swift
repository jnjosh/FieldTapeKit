// ADR 0004's second question: does one GetObject of a 22 MB track, read 16 KiB at a time by the driver, work 100 times
// in one session without a stall, as libmtp's reads do on the Mac? Only reads: OpenSession, GetStorageIDs,
// GetObjectHandles, GetObjectInfo and GetObject. It never closes the session, since that may end MTP mode.

import CryptoKit
import Foundation

enum ReadTest {
    /// How each GetObject is read.
    enum Mode: String, CaseIterable, Sendable {
        /// 16 KiB reads from the start of the data, as in the runs that stalled on 2026-11-26.
        case aligned = "16 KiB reads"
        /// libmtp's reads: 512 bytes first, then 16 KiB, so no read ends on a 16 KiB boundary of the data.
        case libmtpReads = "libmtp's reads (512 bytes first)"
        /// libmtp's reads, and its two requests before each GetObject: GetObjectPropsSupported (0x9801) for the
        /// file's format, and GetObjectPropValue (0x9803) for its ObjectSize (0xDC04). Both only read, and both are
        /// standard MTP, but not in ADR 0002's list of operations.
        case libmtpAll = "libmtp's reads and requests"
    }

    /// Recovery after a stall didn't work in any form (PROBE-NOTES.md, 2026-11-26), so a stall ends the test.
    static let recoverAfterStall = false

    static let path = ["tapes", "2026-220#01", "track_4.wav"]
    /// The SHA-256 the probe and FieldTapeKit recorded for this track (2026-11-08 and 2026-11-14), first and last 8 hex digits.
    static let knownPrefix = "9aecf102", knownSuffix = "ecb69497"

    /// Runs the test, calling `report` with each line. Blocking, so call it off the main actor.
    static func run(times: Int, mode: Mode, report: @escaping @Sendable (String) -> Void) {
        do {
            var client = try MTPClient()
            defer { client.close() }
            let firstRead: UInt32 = mode == .aligned ? 16384 : 512
            try client.setFirstReadSize(firstRead)
            report("Mode: \(mode.rawValue), first read of each container \(firstRead) bytes")

            let session = try client.transact(0x1002, [1], capacity: 0)
            guard session.code == 0x2001 || session.code == 0x201E else {
                throw TestError("OpenSession answered \(hex(session.code))")
            }
            report("OpenSession: \(hex(session.code))\(session.code == 0x201E ? ", already open" : "")")

            var track = try locate(with: &client)
            report("Found \(path.joined(separator: "/")): handle \(hex32(track.handle)), \(track.size) bytes")

            var first: String?
            var resets = 0
            var seconds: [Double] = []
            var stalls = 0
            for number in 1...times {
                let clock = ContinuousClock()
                let start = clock.now
                if mode == .libmtpAll {
                    let supported = try client.transact(0x9801, [UInt32(track.format)], capacity: 4096)
                    let size = try client.transact(0x9803, [track.handle, 0xDC04], capacity: 4096)
                    if number == 1 {
                        report(describe(supported, "GetObjectPropsSupported"))
                        report(describe(size, "GetObjectPropValue, ObjectSize"))
                    }
                    guard supported.ioError == 0, size.ioError == 0 else {
                        report("Read \(number) of \(times): a property request stalled. Stopped. \(number - 1) of \(times) worked.")
                        return
                    }
                }
                var read = try client.transact(0x1009, [track.handle], capacity: track.size)
                var data = read.data
                var resumes = 0
                while !(read.ioError == 0 && read.code == 0x2001 && data.count == track.size) {
                    let at = (clock.now - start) / .seconds(1)
                    report(String(format: "Read %d of %d stalled at %.3f s: USB 0x%08x, response %@, %d of %d bytes so far, the failed USB read got %d of %d bytes (data container byte %d, %d past a 16 KiB boundary)",
                                  number, times, at, UInt32(bitPattern: read.ioError), hex(read.code), data.count, track.size,
                                  read.failedReadBytes, read.failedReadSize, data.count + 12, (data.count + 12) % 16384))
                    // Only a stall is recovered. A refusal, or a short answer, ends the test.
                    guard recoverAfterStall, read.ioError != 0, resumes < 5 else {
                        report("Stopped. \(number - 1) of \(times) worked, with \(stalls) stalls recovered before this.")
                        return
                    }
                    // Level 1, which the last run showed isn't enough, then a small request to see whether any data
                    // flows at all.
                    let cleared = try client.recover(transactionID: client.lastTransactionID, level: 1)
                    report(describe(cleared, "Recovery 1, pipes and Cancel"))
                    report(describe(try client.transact(0x1004, [], capacity: 4096), "Small request after recovery 1, GetStorageIDs"))
                    // Level 2: Device Reset, which ends the session, then a new session.
                    let reset = try client.recover(transactionID: client.lastTransactionID, level: 2)
                    report(describe(reset, "Recovery 2, Device Reset"))
                    guard reset.statusCode == 0x2001 else {
                        report("Stopped: the OP-1 wasn't ready after Device Reset. \(number - 1) of \(times) worked.")
                        return
                    }
                    client.startNewSession()
                    let reopened = try client.transact(0x1002, [1], capacity: 0)
                    report(describe(reopened, "OpenSession after Device Reset"))
                    let probe = try client.transact(0x1004, [], capacity: 4096)
                    report(describe(probe, "Small request after Device Reset, GetStorageIDs"))
                    guard reopened.ioError == 0, reopened.code == 0x2001 || reopened.code == 0x201E,
                          probe.ioError == 0, probe.code == 0x2001 else {
                        report("Stopped: no session after Device Reset. \(number - 1) of \(times) worked.")
                        return
                    }
                    resets += 1
                    let before = track.handle
                    track = try locate(with: &client)
                    if track.handle != before { report(String(format: "The track's handle changed to 0x%08x", track.handle)) }
                    resumes += 1
                    stalls += 1
                    let offset = data.count
                    read = try client.transact(0x101B, [track.handle, UInt32(offset), UInt32(track.size - offset)],
                                               capacity: track.size - offset)
                    data.append(read.data)
                    if read.ioError == 0, read.code == 0x2001 {
                        report(String(format: "Resumed from byte %d with GetPartialObject: %d bytes, %.3f s since the read began",
                                      offset, read.data.count, (clock.now - start) / .seconds(1)))
                    }
                }
                let took = (clock.now - start) / .seconds(1)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                if let first, digest != first {
                    report("Read \(number) of \(times): different bytes, SHA-256 \(digest). Stopped.")
                    return
                }
                seconds.append(took)
                let rate = Double(track.size) / took / 1_000_000
                if first == nil {
                    first = digest
                    let known = digest.hasPrefix(knownPrefix) && digest.hasSuffix(knownSuffix)
                    report(String(format: "Read 1 of %d: %.3f s, %.1f MB/s, %d reads, SHA-256 %@ (%@)", times, took, rate,
                                  read.reads, digest, known ? "matches the recorded copy" : "NOT the recorded copy"))
                } else {
                    report(String(format: "Read %d of %d: %.3f s, %.1f MB/s, the same bytes", number, times, took, rate))
                }
            }
            let mean = seconds.reduce(0, +) / Double(seconds.count)
            report("Device Resets: \(resets)")
            report(String(format: "%d of %d worked, with %d stalls recovered. %.3f to %.3f s a read, %.3f s on average, %.1f MB/s.",
                          times, times, stalls, seconds.min() ?? 0, seconds.max() ?? 0, mean, Double(track.size) / mean / 1_000_000))
        } catch {
            report("Stopped: \(error)")
        }
    }

    /// Finds the track by listing from the root, as after a new session the handles may differ.
    static func locate(with client: inout MTPClient) throws -> (handle: UInt32, size: Int, format: UInt16) {
        let storages = try client.transact(0x1004, [], capacity: 4096)
        guard storages.code == 0x2001, let storage = Array32(storages.data).first else {
            throw TestError("GetStorageIDs answered \(hex(storages.code))")
        }
        var parent: UInt32 = 0xFFFF_FFFF
        var found: (handle: UInt32, size: Int, format: UInt16)?
        for name in path {
            let handles = try client.transact(0x1007, [storage, 0, parent], capacity: 1 << 20)
            guard handles.code == 0x2001 else { throw TestError("GetObjectHandles answered \(hex(handles.code))") }
            found = nil
            for handle in Array32(handles.data) {
                let info = try client.transact(0x1008, [handle], capacity: 4096)
                guard info.code == 0x2001, let object = ObjectInfo(info.data) else { continue }
                if object.filename.lowercased() == name {
                    found = (handle, object.size, object.format)
                    break
                }
            }
            guard let match = found else { throw TestError("no \(name) on the OP-1") }
            parent = match.handle
        }
        guard let track = found else { throw TestError("the track wasn't found") }
        return track
    }

    private static func describe(_ r: OP1DriverRecovery, _ label: String) -> String {
        String(format: "%@: abort 0x%x/0x%x, clear 0x%x/0x%x, cancel 0x%x, reset 0x%x, status %@ after %d polls, drained %d bytes, %.3f s",
               label, r.abortIn, r.abortOut, r.clearIn, r.clearOut, r.cancel, r.deviceReset, hex(r.statusCode),
               r.statusPolls, r.drainedBytes, Double(r.microseconds) / 1_000_000)
    }

    static func describe(_ r: MTPClient.Result, _ label: String) -> String {
        String(format: "%@: USB 0x%08x, response %@, %d bytes", label, UInt32(bitPattern: r.ioError), hex(r.code), r.data.count)
    }

    static func hex(_ value: UInt16) -> String { String(format: "0x%04x", value) }
    static func hex32(_ value: UInt32) -> String { String(format: "0x%08x", value) }
}

struct TestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// MTP through OP1Driver's selectors 1 and 4. Each call sends one command, and any data going out, and reads back its
/// data and response.
struct MTPClient {
    struct Result {
        var code: UInt16
        var ioError: Int32
        var reads: UInt32
        var failedReadSize: UInt32
        var failedReadBytes: UInt32
        var data: Data
        var params: [UInt32] = []
        var writes: UInt32 = 0
        var microseconds: UInt32 = 0
        var sendMicroseconds: UInt32 = 0
        var responseMicroseconds: UInt32 = 0
    }

    private var connection: io_connect_t = 0

    /// Driver selector 3: the size of the first bulk read of each container.
    func setFirstReadSize(_ size: UInt32) throws {
        var input = size
        let called = IOConnectCallStructMethod(connection, 3, &input, 4, nil, nil)
        guard called == KERN_SUCCESS else { throw TestError(String(format: "setting the first read size failed: 0x%08x", called)) }
    }
    private var transactionID: UInt32 = 0
    /// The ID of the transaction sent last.
    var lastTransactionID: UInt32 { transactionID &- 1 }

    /// After a Device Reset: the next OpenSession uses transaction 0, as the first one did.
    mutating func startNewSession() { transactionID = 0 }

    init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("OP1Driver"))
        guard service != 0 else { throw TestError("no OP1Driver service") }
        defer { IOObjectRelease(service) }
        let opened = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard opened == KERN_SUCCESS else { throw TestError(String(format: "IOServiceOpen failed: 0x%08x", opened)) }
    }

    func close() {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// Driver selector 2: abort and clear the pipes, PTP Cancel, then Get Device Status until OK.
    func recover(transactionID: UInt32, level: UInt32) throws -> OP1DriverRecovery {
        var input: (UInt32, UInt32) = (transactionID, level)
        var recovery = OP1DriverRecovery()
        var size = MemoryLayout<OP1DriverRecovery>.size
        let called = IOConnectCallStructMethod(connection, 2, &input, 8, &recovery, &size)
        guard called == KERN_SUCCESS else { throw TestError(String(format: "the recovery call failed: 0x%08x", called)) }
        return recovery
    }

    /// `capacity` is the most data the answer may carry. The output is always over 4 KiB, so the driver gets it as a
    /// memory descriptor.
    mutating func transact(_ code: UInt16, _ parameters: [UInt32], capacity: Int) throws -> Result {
        let command = nextCommand(code, parameters)
        return try command.withUnsafeBytes { try call(1, input: $0, capacity: capacity) }
    }

    /// Driver selector 4: a transaction with `data` as its data phase going out, such as SendObjectInfo or
    /// SendObject. Its input is over 4 KiB once the data is, so the driver gets it as a memory descriptor.
    mutating func send(_ code: UInt16, _ parameters: [UInt32], data: Data, capacity: Int = 0) throws -> Result {
        let command = nextCommand(code, parameters)
        let offset = Int(OP1_DRIVER_SEND_DATA_OFFSET)
        var input = Data(count: offset + data.count)
        var header = OP1DriverSend()
        header.commandLength = UInt32(command.count)
        header.dataLength = UInt32(data.count)
        withUnsafeMutableBytes(of: &header.command) { $0.copyBytes(from: command) }
        withUnsafeBytes(of: header) { input.replaceSubrange(0..<$0.count, with: $0) }
        input.replaceSubrange(offset..<offset + data.count, with: data)
        return try input.withUnsafeBytes { try call(4, input: $0, capacity: capacity) }
    }

    private mutating func nextCommand(_ code: UInt16, _ parameters: [UInt32]) -> Data {
        var command = Data()
        func append32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { command.append(contentsOf: $0) } }
        append32(UInt32(12 + 4 * parameters.count))
        withUnsafeBytes(of: UInt16(1).littleEndian) { command.append(contentsOf: $0) }
        withUnsafeBytes(of: code.littleEndian) { command.append(contentsOf: $0) }
        append32(transactionID)
        parameters.forEach(append32)
        transactionID += 1
        return command
    }

    private func call(_ selector: UInt32, input: UnsafeRawBufferPointer, capacity: Int) throws -> Result {
        let offset = Int(OP1_DRIVER_TRANSACTION_DATA_OFFSET)
        var outputSize = max(offset + capacity, 64 << 10)
        let output = UnsafeMutableRawPointer.allocate(byteCount: outputSize, alignment: 16)
        defer { output.deallocate() }
        let called = IOConnectCallStructMethod(connection, selector, input.baseAddress, input.count, output, &outputSize)
        guard called == KERN_SUCCESS else { throw TestError(String(format: "the driver call failed: 0x%08x", called)) }
        let header = output.load(as: OP1DriverTransaction.self)
        let data = Data(bytes: output + offset, count: Int(header.dataLength))
        let params = withUnsafeBytes(of: header.responseParameters) { Array($0.bindMemory(to: UInt32.self)) }
        return Result(code: header.responseCode, ioError: header.ioError, reads: header.reads,
                      failedReadSize: header.failedReadSize, failedReadBytes: header.failedReadBytes, data: data,
                      params: Array(params.prefix(Int(header.responseParameterCount))), writes: header.writes,
                      microseconds: header.microseconds, sendMicroseconds: header.sendMicroseconds,
                      responseMicroseconds: header.responseMicroseconds)
    }
}

func Array32(_ data: Data) -> [UInt32] {
    guard data.count >= 4 else { return [] }
    let bytes = [UInt8](data)
    func u32(_ i: Int) -> UInt32 { UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24 }
    let count = Int(u32(0))
    guard data.count >= 4 + 4 * count else { return [] }
    return (0..<count).map { u32(4 + 4 * $0) }
}

/// The fields of an ObjectInfo dataset the tests need.
struct ObjectInfo {
    let size: Int
    let format: UInt16
    let filename: String

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 53 else { return nil }
        format = UInt16(bytes[4]) | UInt16(bytes[5]) << 8
        size = Int(UInt32(bytes[8]) | UInt32(bytes[9]) << 8 | UInt32(bytes[10]) << 16 | UInt32(bytes[11]) << 24)
        let count = Int(bytes[52])
        guard bytes.count >= 53 + 2 * count else { return nil }
        let units = (0..<count).map { UInt16(bytes[53 + 2 * $0]) | UInt16(bytes[54 + 2 * $0]) << 8 }.filter { $0 != 0 }
        filename = String(decoding: units, as: UTF16.self)
    }
}

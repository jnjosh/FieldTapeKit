// ADR 0004's fourth question, step 1 of docs/plans/driver-transport.md: do the writes and deletes ADR 0002 needs work
// through the driver? It reads track 4 of tapes/2026-220#01, then, a few times over, makes a new tape folder,
// tapes/driver-test, sends the track into it, reads it back and matches it by SHA-256, and deletes the file and the
// folder. It changes nothing that already exists: it stops before writing if that folder is already there, or if all
// 8 tape slots are taken. It stops at the first failure. After a stall nothing more is sent, so what it made is left;
// after a refusal it deletes what it made, once (ADR 0002, safety rule 6).

import CryptoKit
import Foundation

enum WriteTest {
    static let cycles = 5
    static let folderName = "driver-test"
    static let fileName = "track_4.wav"

    private static let ok: UInt16 = 0x2001
    private static let association: UInt16 = 0x3001
    private static let wav: UInt16 = 0x3008
    private static let genericFolder: UInt16 = 0x0001

    /// A request that failed. `lost` means the USB transfer failed, as in a stall, so nothing more is sent.
    private struct Failure: Error {
        let message: String
        let lost: Bool
    }

    /// Runs the test, calling `report` with each line. Blocking, so call it off the main actor.
    static func run(report: @escaping @Sendable (String) -> Void) {
        var client: MTPClient
        do {
            client = try MTPClient()
        } catch {
            report("Stopped: \(error)")
            return
        }
        defer { client.close() }
        // What this run made on the OP-1 and hasn't deleted yet, newest last.
        var made: [(handle: UInt32, path: String)] = []
        do {
            try client.setFirstReadSize(512)
            let session = try client.transact(0x1002, [1], capacity: 0)
            guard session.code == ok || session.code == 0x201E else { throw TestError("OpenSession answered \(ReadTest.hex(session.code))") }
            report("OpenSession: \(ReadTest.hex(session.code))\(session.code == 0x201E ? ", already open" : "")")

            let storages = try check(client.transact(0x1004, [], capacity: 4096), "GetStorageIDs")
            guard let storage = Array32(storages.data).first else { throw TestError("no storage") }
            let tapes = try folder(named: "tapes", in: 0xFFFF_FFFF, storage: storage, client: &client)
            let slots = try children(of: tapes, storage: storage, client: &client)
            let folders = slots.filter { $0.info.format == association }
            report("tapes/ holds \(folders.count) of 8 tapes")
            if folders.contains(where: { $0.info.filename.lowercased() == folderName }) {
                report("Stopped before writing: tapes/\(folderName) is already on the OP-1, so nothing was changed.")
                return
            }
            guard folders.count < 8 else {
                report("Stopped before writing: all 8 tape slots are taken, so nothing was changed.")
                return
            }

            let track = try ReadTest.locate(with: &client)
            let source = try readWhole(track.handle, format: track.format, size: track.size, client: &client)
            let sourceDigest = digest(source.data)
            guard sourceDigest.hasPrefix(ReadTest.knownPrefix), sourceDigest.hasSuffix(ReadTest.knownSuffix) else {
                report("Stopped before writing: \(ReadTest.path.joined(separator: "/")) read as SHA-256 \(sourceDigest), not the recorded copy.")
                return
            }
            report(String(format: "Read the source, %@: %d bytes, %.3f s, SHA-256 %@", ReadTest.path.joined(separator: "/"),
                          source.data.count, source.seconds, sourceDigest))

            var sendSeconds: [Double] = []
            for cycle in 1...cycles {
                let folderPath = "tapes/\(folderName)"
                let filePath = "\(folderPath)/\(fileName)"

                let folderInfo = dataset(storage: storage, format: association, size: 0, parent: tapes,
                                         filename: folderName, associationType: genericFolder)
                let newFolder = try check(client.send(0x100C, [storage, tapes], data: folderInfo), "SendObjectInfo for \(folderPath)")
                guard newFolder.params.count >= 3 else { throw Failure(message: "SendObjectInfo for \(folderPath) gave no handle", lost: false) }
                made.append((newFolder.params[2], folderPath))
                let folderListed = try objectInfo(newFolder.params[2], client: &client)
                guard folderListed.filename.lowercased() == folderName, folderListed.format == association else {
                    throw Failure(message: "the new folder lists as \(folderListed.filename), format \(ReadTest.hex(folderListed.format))", lost: false)
                }

                let fileInfo = dataset(storage: storage, format: wav, size: UInt32(source.data.count), parent: newFolder.params[2],
                                       filename: fileName)
                let announced = try check(client.send(0x100C, [storage, newFolder.params[2]], data: fileInfo), "SendObjectInfo for \(filePath)")
                guard announced.params.count >= 3 else { throw Failure(message: "SendObjectInfo for \(filePath) gave no handle", lost: false) }
                made.append((announced.params[2], filePath))
                let sent = try check(client.send(0x100D, [], data: source.data), "SendObject for \(filePath)")
                let total = Double(sent.microseconds) / 1_000_000
                sendSeconds.append(total)

                let listed = try objectInfo(announced.params[2], client: &client)
                guard listed.size == source.data.count else {
                    throw Failure(message: "\(filePath) lists as \(listed.size) bytes, not the \(source.data.count) sent", lost: false)
                }
                let back = try readWhole(announced.params[2], format: listed.format, size: listed.size, client: &client)
                let backDigest = digest(back.data)
                guard backDigest == sourceDigest else {
                    throw Failure(message: "\(filePath) read back as SHA-256 \(backDigest), not what was sent", lost: false)
                }

                _ = try check(client.transact(0x100B, [announced.params[2], 0], capacity: 0), "DeleteObject for \(filePath)")
                made.removeLast()
                _ = try check(client.transact(0x100B, [newFolder.params[2], 0], capacity: 0), "DeleteObject for \(folderPath)")
                made.removeLast()
                let after = try children(of: tapes, storage: storage, client: &client)
                guard !after.contains(where: { $0.info.filename.lowercased() == folderName }) else {
                    throw Failure(message: "tapes/\(folderName) is still listed after its delete", lost: false)
                }

                report(String(format: "Cycle %d of %d: folder and file made, SendObject %.3f s in all (%.1f MB/s): %.3f s sending in %d writes, then %.3f s until the OP-1 answered. Read back in %.3f s, the same SHA-256. Deleted, and gone from tapes/.",
                              cycle, cycles, total, Double(source.data.count) / total / 1_000_000,
                              Double(sent.sendMicroseconds) / 1_000_000, sent.writes,
                              Double(sent.responseMicroseconds) / 1_000_000, back.seconds))
            }
            report(String(format: "%d of %d cycles worked. SendObject took %.3f to %.3f s. tapes/ is as it was.",
                          cycles, cycles, sendSeconds.min() ?? 0, sendSeconds.max() ?? 0))
        } catch let failure as Failure {
            report("Failed: \(failure.message)")
            leave(made, lost: failure.lost, client: &client, report: report)
        } catch {
            report("Failed: \(error)")
            leave(made, lost: true, client: &client, report: report)
        }
    }

    /// After a failure: deletes what this run made, newest first, once, unless the connection is lost.
    private static func leave(_ made: [(handle: UInt32, path: String)], lost: Bool, client: inout MTPClient,
                              report: @Sendable (String) -> Void) {
        guard !made.isEmpty else {
            report("Nothing this run made is left on the OP-1.")
            return
        }
        guard !lost else {
            report("Stopped with nothing more sent. Left on the OP-1: \(made.map(\.path).joined(separator: ", ")).")
            return
        }
        for item in made.reversed() {
            let deleted = try? client.transact(0x100B, [item.handle, 0], capacity: 0)
            guard let deleted, deleted.ioError == 0, deleted.code == ok else {
                report("Couldn't delete \(item.path)\(deleted.map { ": " + ReadTest.describe($0, "DeleteObject") } ?? ""). Left on the OP-1: "
                       + made.reversed().drop { $0.path != item.path }.map(\.path).joined(separator: ", ") + ".")
                return
            }
            report("Deleted \(item.path), which this run made.")
        }
    }

    /// libmtp's whole pattern (mode 3): its two property requests, then the GetObject.
    private static func readWhole(_ handle: UInt32, format: UInt16, size: Int,
                                  client: inout MTPClient) throws -> (data: Data, seconds: Double) {
        let clock = ContinuousClock()
        let start = clock.now
        _ = try check(client.transact(0x9801, [UInt32(format)], capacity: 4096), "GetObjectPropsSupported")
        _ = try check(client.transact(0x9803, [handle, 0xDC04], capacity: 4096), "GetObjectPropValue")
        let read = try check(client.transact(0x1009, [handle], capacity: size), "GetObject")
        guard read.data.count == size else {
            throw Failure(message: "GetObject gave \(read.data.count) of \(size) bytes", lost: false)
        }
        return (read.data, (clock.now - start) / .seconds(1))
    }

    private static func objectInfo(_ handle: UInt32, client: inout MTPClient) throws -> ObjectInfo {
        let info = try check(client.transact(0x1008, [handle], capacity: 4096), "GetObjectInfo")
        guard let object = ObjectInfo(info.data) else { throw Failure(message: "an unreadable ObjectInfo", lost: false) }
        return object
    }

    private static func children(of parent: UInt32, storage: UInt32,
                                 client: inout MTPClient) throws -> [(handle: UInt32, info: ObjectInfo)] {
        let handles = try check(client.transact(0x1007, [storage, 0, parent], capacity: 1 << 20), "GetObjectHandles")
        return try Array32(handles.data).map { ($0, try objectInfo($0, client: &client)) }
    }

    private static func folder(named name: String, in parent: UInt32, storage: UInt32, client: inout MTPClient) throws -> UInt32 {
        guard let found = try children(of: parent, storage: storage, client: &client)
            .first(where: { $0.info.filename.lowercased() == name && $0.info.format == association })
        else { throw TestError("no \(name)/ on the OP-1") }
        return found.handle
    }

    /// Fails on a USB error, as `lost`, or on any response but OK.
    private static func check(_ result: MTPClient.Result, _ label: String) throws -> MTPClient.Result {
        guard result.ioError == 0 else { throw Failure(message: ReadTest.describe(result, label), lost: true) }
        guard result.code == ok else { throw Failure(message: ReadTest.describe(result, label), lost: false) }
        return result
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The ObjectInfo dataset SendObjectInfo sends, as FieldTapeKit's `PTPObjectInfo.dataset` makes it.
    private static func dataset(storage: UInt32, format: UInt16, size: UInt32, parent: UInt32, filename: String,
                                associationType: UInt16 = 0) -> Data {
        var data = Data()
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func string(_ s: String) {
            let units = Array(s.utf16)
            guard !units.isEmpty else { return data.append(0) }
            data.append(UInt8(units.count + 1))
            (units + [0]).forEach(u16)
        }
        u32(storage)
        u16(format)
        u16(0)            // ProtectionStatus
        u32(size)
        u16(0)            // ThumbFormat
        for _ in 0..<6 { u32(0) }
        u32(parent)
        u16(associationType)
        u32(0)            // AssociationDesc
        u32(0)            // SequenceNumber
        string(filename)
        for _ in 0..<3 { string("") }
        return data
    }
}

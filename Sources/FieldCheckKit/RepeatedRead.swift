import CryptoKit
import FieldTapeKit
import Foundation
import System

/// Reads one file from the OP-1 several times over, to see how often a read stalls (docs/plans/read-stall-investigation.md,
/// step 3). It only reads, and keeps nothing.
///
/// A whole-file read is what copying a file off does: a fresh listing, then one GetObject. A read in pieces is
/// GetPartialObjects of the file's first few MiB, or its last, after one listing for the whole run. Each read in
/// pieces also reports what its first and last few pieces took, to show whether a piece costs more further into the
/// file. It stops at the first read that
/// fails or gives different bytes, since after a stall every later request stalls too.
public enum RepeatedRead {
    /// How each read asks for the file.
    public enum Method: Sendable, Hashable, CaseIterable {
        /// `pieces16K` asks for 16,000 bytes at a time, so each data phase, with its 12-byte container header, fits in
        /// one 16 KiB USB read, as libmtp's reads do, and ends in a short packet, so it needs no zero-length packet.
        /// It's the one way of libmtp's reading an app can copy through ImageCaptureCore (H10, PROBE-NOTES.md,
        /// 2026-11-25). Whether ImageCaptureCore asks the USB stack for just that much isn't known.
        ///
        /// `pieces16KAtEnd` reads the file's last 4 MiB in the same pieces, to compare their cost with the first 4 MiB's.
        case whole, pieces16K, pieces16KAtEnd, pieces64K, pieces256K, pieces1M

        /// Nil for a whole-file read.
        public var pieceSize: Int? {
            switch self {
            case .whole: nil
            case .pieces16K, .pieces16KAtEnd: 16_000
            case .pieces64K: 64 << 10
            case .pieces256K: 256 << 10
            case .pieces1M: 1 << 20
            }
        }

        /// Whether a read in pieces covers the end of the file, not the start.
        public var atEnd: Bool { self == .pieces16KAtEnd }
    }

    /// How much of the file a read in pieces covers. The OP-1 seemed to charge each piece for everything before it,
    /// so pieces all through a file could take many minutes.
    public static let piecesLimit = 4 << 20

    /// How many pieces at each end of a read are timed.
    static let timedPieces = 10

    public struct Outcome: Sendable, Hashable {
        /// How many reads gave the same bytes.
        public let succeeded: Int
        /// Why it stopped early, or nil if every read worked.
        public let failure: String?
    }

    /// - Precondition: `times` is at least 1.
    /// - Parameters:
    ///   - pause: How long to wait between reads.
    ///   - report: Told about each read as it ends.
    @MainActor
    public static func run(_ path: FilePath, times: Int, pause: Duration = .zero, method: Method = .whole,
                           on device: FieldDevice, report: (String) -> Void) async -> Outcome {
        let clock = ContinuousClock()
        var located: (handle: UInt32, size: Int)?
        var first: SHA256.Digest?
        for number in 1...times {
            var start = clock.now
            do {
                if number > 1, pause > .zero { try await Task.sleep(for: pause) }
                start = clock.now
                let data: Data
                var pieceCost = ""
                if let pieceSize = method.pieceSize {
                    if located == nil {
                        guard let found = try await device.locate(path), let info = found.info, !info.isFolder else {
                            throw CocoaError(.fileReadNoSuchFile)
                        }
                        located = (found.handle, Int(info.compressedSize))
                    }
                    let read = try await pieces(of: located!, size: pieceSize, atEnd: method.atEnd, session: device.session)
                    data = read.data
                    pieceCost = ", from offset \(read.offset), " + cost(read.times)
                } else {
                    data = try await device.contents(of: path, maximumSize: 128 << 20)
                }
                let seconds = (clock.now - start).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
                let digest = SHA256.hash(data: data)
                let hex = digest.map { String(format: "%02x", $0) }.joined()
                guard first == nil || first == digest else {
                    let failure = "read \(number) differs from the first: \(data.count) bytes, SHA-256 \(hex)"
                    report("\(number) of \(times): \(failure)")
                    return Outcome(succeeded: number - 1, failure: failure)
                }
                report("\(number) of \(times): \(data.count) bytes in \(seconds)"
                       + (first == nil ? ", SHA-256 \(hex)" : ", the same bytes") + pieceCost)
                first = digest
            } catch {
                let seconds = (clock.now - start).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
                let failure = "read \(number) failed after \(seconds): \(error.localizedDescription)"
                report("\(number) of \(times): \(failure)")
                return Outcome(succeeded: number - 1, failure: failure)
            }
        }
        return Outcome(succeeded: times, failure: nil)
    }

    private static func pieces(of file: (handle: UInt32, size: Int), size: Int, atEnd: Bool,
                               session: MTPSession) async throws -> (data: Data, offset: Int, times: [Duration]) {
        let length = min(file.size, piecesLimit)
        let start = atEnd ? file.size - length : 0
        let clock = ContinuousClock()
        var data = Data(capacity: length)
        var times: [Duration] = []
        while data.count < length {
            let began = clock.now
            let piece = try await session.partialObject(file.handle, offset: UInt32(start + data.count),
                                                        maxLength: UInt32(min(size, length - data.count)))
            times.append(clock.now - began)
            guard !piece.isEmpty else { break }
            data.append(piece)
        }
        return (data, start, times)
    }

    /// The mean time of the first and the last few pieces, leaving out the last piece, which is usually short.
    static func cost(_ times: [Duration]) -> String {
        func mean(_ slice: ArraySlice<Duration>) -> String {
            let total = slice.reduce(Duration.zero, +)
            return "\((total / max(slice.count, 1)).formatted(.units(allowed: [.milliseconds], width: .narrow))) a piece"
        }
        let whole = times.count > 1 ? times.dropLast() : times[...]
        return "\(mean(whole.prefix(timedPieces))) in the first \(min(timedPieces, whole.count)), "
            + "\(mean(whole.suffix(timedPieces))) in the last \(min(timedPieces, whole.count))"
    }
}

/// After a stall, closes ImageCaptureCore's session and opens it again, then lists the root, to see whether the
/// connection answers without a replug (docs/plans/read-stall-investigation.md, H11). It changes nothing on the OP-1,
/// which may leave MTP mode when its session closes.
public enum StallRecovery {
    public struct Outcome: Sendable, Hashable {
        public let answered: Bool
        public let summary: String
    }

    public static func run(on device: FieldDevice) async -> Outcome {
        switch await device.session.reopen() {
        case .unsupported:
            return Outcome(answered: false, summary: "this connection has no session to reopen")
        case .failed(let reason):
            return Outcome(answered: false, summary: reason)
        case .reopened:
            let clock = ContinuousClock()
            let start = clock.now
            do {
                let count = try await device.contentsOfDirectory(at: FilePath()).count
                let took = (clock.now - start).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
                return Outcome(answered: true, summary: "reopened, and listing the root answered in \(took) with \(count) items")
            } catch {
                return Outcome(answered: false, summary: "reopened, but listing the root failed: \(error.localizedDescription)")
            }
        }
    }
}

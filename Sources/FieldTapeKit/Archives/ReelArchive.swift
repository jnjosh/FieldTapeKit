import AppleArchive
import CryptoKit
import Foundation
import System
import UniformTypeIdentifiers

extension UTType {
    /// A `.reelarchive`: one tape, as an Apple Archive.
    ///
    /// Every app that uses FieldTapeKit shares this one identifier, so archives open in any of them, and two such
    /// apps on one device don't fight over the extension. The type belongs to FieldTapeKit, not to an app, so an app
    /// declares it in its Info.plist under `UTImportedTypeDeclarations`, to open these files from Files and from other
    /// apps:
    ///
    /// ```xml
    /// <key>UTImportedTypeDeclarations</key>
    /// <array>
    ///     <dict>
    ///         <key>UTTypeIdentifier</key>
    ///         <string>com.jnjosh.fieldtapekit.reelarchive</string>
    ///         <key>UTTypeDescription</key>
    ///         <string>OP-1 Tape Archive</string>
    ///         <key>UTTypeConformsTo</key>
    ///         <array>
    ///             <string>public.data</string>
    ///             <string>public.archive</string>
    ///         </array>
    ///         <key>UTTypeTagSpecification</key>
    ///         <dict>
    ///             <key>public.filename-extension</key>
    ///             <array><string>reelarchive</string></array>
    ///         </dict>
    ///     </dict>
    /// </array>
    /// ```
    ///
    /// Its identifier and extension never change: archives already shared depend on them.
    public static let reelArchive = UTType(importedAs: "com.jnjosh.fieldtapekit.reelarchive", conformingTo: .archive)
}

/// One tape kept off the OP-1, in a `.reelarchive` file.
///
/// The file is an Apple Archive of the tape's four tracks and `tape.json`, exactly as they were on the OP-1, and
/// `reel.json`, which records the tape and the size and SHA-256 of every file (ADR 0002, section 4).
///
/// Opening one checks all of it, so a `ReelArchive` is always one that was complete and undamaged when opened. To list
/// archives without reading each one whole, use ``details(contentsOf:)``.
public struct ReelArchive: Sendable, Hashable {
    /// The format this version writes. Every version reads every earlier format; writing one an earlier 1.x can't
    /// open is a major version (ADR 0002, section 11).
    public static let currentFormat = 1

    /// The compression an archive is written with. Uncompressed PCM barely shrinks, so the default is none.
    public enum Compression: Sendable, Hashable {
        /// No compression: the fastest, and the default.
        case none
        /// LZ4: fast, with little gain on audio.
        case lz4
        /// LZFSE, Apple's balance of speed and size.
        case lzfse
        /// zlib, the most widely readable.
        case zlib
        /// LZMA: the smallest and the slowest.
        case lzma

        var algorithm: ArchiveCompression? {
            switch self {
            case .none: nil
            case .lz4: .lz4
            case .lzfse: .lzfse
            case .zlib: .zlib
            case .lzma: .lzma
            }
        }
    }

    /// One of the archived tracks.
    public struct Track: Sendable, Hashable {
        /// 1 to 4.
        public let number: Int
        /// The WAV file's size, header included.
        public let size: Int
        /// Lowercase hex.
        public let sha256: String

        /// Only the 44-byte header, with no audio.
        public var isBlank: Bool { size <= WAVHeader.size }
        /// The audio after the header.
        public var duration: Duration { Tape.duration(frames: frames) }
        /// Its length in frames, from its size.
        var frames: Int { max(size - WAVHeader.size, 0) / FirmwareProfile.v1_7_3.trackFormat.frameBytes }
    }

    /// Where the archive was opened from or written to. Moving the file doesn't update this.
    public internal(set) var url: URL
    /// The format it was written in.
    public let format: Int
    /// The tape's name on the OP-1 when it was archived.
    public let name: TapeName
    /// The tape's type, from its `tape.json`.
    public let type: TapeType
    /// The OP-1 it came from.
    public let model: String
    /// The serial number of the OP-1 it came from.
    public let serialNumber: String
    /// The firmware it was archived on. Restoring onto another isn't refused, so an app can warn.
    public let firmware: String
    /// When the archive was written.
    public let created: Date
    /// The archived `tape.json`.
    public let manifest: TapeManifest
    /// All four, in order.
    public let tracks: [Track]

    /// To the end of the last clip.
    public var duration: Duration { Tape.duration(frames: manifest.endFrame) }

    /// Opens a `.reelarchive` and checks all of it.
    ///
    /// It must hold exactly a tape's files and `reel.json`, every file's size and SHA-256 must match `reel.json`, and
    /// `tape.json` must match the tracks' sizes. Every file is read once to check it, a little at a time: about
    /// 0.24 s for a full 508 MB archive on a Mac. To list many archives, read each one's ``details(contentsOf:)``
    /// instead, and open one fully when it's needed, such as to restore it.
    ///
    /// - Parameter url: The local `.reelarchive` file.
    /// - Throws: `FieldError` with `.invalidArchive`, `.archiveMismatch`, or `.localFileFailed` if the file can't be
    ///   read.
    public init(contentsOf url: URL) throws(FieldError) {
        var found: [String: (size: Int, sha256: String)] = [:]
        var small: [String: Data] = [:]
        try Self.read(url) { name, size, chunks in
            guard Self.expected.contains(name), found[name] == nil else {
                throw FieldError(.invalidArchive, reason: "it holds \(name), which a tape archive doesn't")
            }
            var hash = SHA256()
            var kept = Data()
            let keep = !name.hasPrefix("track_")
            try chunks { chunk in
                hash.update(data: chunk)
                if keep { kept.append(chunk) }
            }
            found[name] = (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
            if keep { small[name] = kept }
            return true
        }

        let metadata = try Self.metadata(small[ReelMetadata.fileName])
        let missing = ReelArchiveWriter.tapeFiles.filter { found[$0] == nil }
        guard missing.isEmpty else { throw FieldError(.invalidArchive, reason: "it's missing " + missing.joined(separator: ", ")) }
        guard Set(metadata.files.map(\.name)) == Set(ReelArchiveWriter.tapeFiles), metadata.files.count == ReelArchiveWriter.tapeFiles.count else {
            throw FieldError(.invalidArchive, reason: "its reel.json doesn't list exactly a tape's files")
        }
        for file in metadata.files {
            let actual = found[file.name]!
            guard actual.size == file.size else {
                throw FieldError(.archiveMismatch, reason: "\(file.name) is \(actual.size) bytes, but reel.json says \(file.size)")
            }
            guard actual.sha256 == file.sha256 else {
                throw FieldError(.archiveMismatch, reason: "\(file.name)'s SHA-256 isn't the one reel.json records")
            }
        }

        let json = small["tape.json"]!
        do {
            manifest = try TapeManifest(json)
        } catch {
            throw FieldError(.invalidArchive, reason: error.description)
        }
        let sizes = Dictionary(uniqueKeysWithValues: metadata.files.filter { $0.name.hasPrefix("track_") }.map { ($0.name, $0.size) })
        if let problem = TapeConsistency.problems(json: json, trackSizes: sizes).first {
            throw FieldError(.invalidArchive, reason: "its tape.json doesn't match its tracks: \(problem)")
        }

        self.url = url
        format = metadata.format
        name = TapeName(listed: metadata.tape.name)
        type = TapeType(rawValue: metadata.tape.type)
        model = metadata.device.model
        serialNumber = metadata.device.serialNumber
        firmware = metadata.device.firmware
        created = metadata.created
        tracks = Self.tracks(metadata)
    }

    /// Reads what an archive's own `reel.json` and `tape.json` say, without checking its files.
    ///
    /// It reads only those two small files, and skips the tracks' data, so it's quick whatever the tape's length: about
    /// 30 ms for a full 508 MB archive on a Mac. That makes it the way to list many archives. Nothing is hashed, and the
    /// files aren't checked against `reel.json`, so a damaged archive can read as sound here. Open it with
    /// ``init(contentsOf:)`` to check it, as every restore needs.
    ///
    /// - Parameter url: The local `.reelarchive` file.
    /// - Returns: The archive's details, as its `reel.json` and `tape.json` record them.
    /// - Throws: `FieldError` with `.invalidArchive` if it isn't an Apple Archive, if `reel.json` or `tape.json` is
    ///   missing or can't be read, or if it's a format from a newer FieldTapeKit, or `.localFileFailed` if the file can't
    ///   be read.
    public static func details(contentsOf url: URL) throws(FieldError) -> Details {
        var small: [String: Data] = [:]
        try read(url) { name, size, chunks in
            guard name == ReelMetadata.fileName || name == "tape.json" else { return false }
            guard size <= smallFileLimit else {
                throw FieldError(.invalidArchive, reason: "its \(name) is \(size) bytes, far larger than a tape's")
            }
            var kept = Data()
            try chunks { kept.append($0) }
            small[name] = kept
            return true
        }
        let metadata = try metadata(small[ReelMetadata.fileName])
        guard let json = small["tape.json"] else { throw FieldError(.invalidArchive, reason: "it's missing tape.json") }
        let manifest: TapeManifest
        do {
            manifest = try TapeManifest(json)
        } catch {
            throw FieldError(.invalidArchive, reason: error.description)
        }
        let trackFiles = (1...4).map { "track_\($0).wav" }
        guard trackFiles.allSatisfy({ name in metadata.files.contains { $0.name == name } }) else {
            throw FieldError(.invalidArchive, reason: "its reel.json doesn't list a tape's four tracks")
        }
        return Details(url: url, format: metadata.format, name: TapeName(listed: metadata.tape.name),
                       type: TapeType(rawValue: metadata.tape.type), model: metadata.device.model,
                       serialNumber: metadata.device.serialNumber, firmware: metadata.device.firmware,
                       created: metadata.created, manifest: manifest, tracks: tracks(metadata))
    }

    /// `reel.json` decoded, in a format this version reads.
    private static func metadata(_ data: Data?) throws(FieldError) -> ReelMetadata {
        guard let data else { throw FieldError(.invalidArchive, reason: "it has no reel.json") }
        let metadata: ReelMetadata
        do {
            metadata = try ReelMetadata.decoder().decode(ReelMetadata.self, from: data)
        } catch {
            throw FieldError(.invalidArchive, underlying: error, reason: "its reel.json can't be read")
        }
        guard metadata.format <= currentFormat else {
            throw FieldError(.invalidArchive, reason: "it's format \(metadata.format), from a newer FieldTapeKit than this one, "
                                 + "which reads up to \(currentFormat)")
        }
        return metadata
    }

    /// The four tracks as `reel.json` records them. Each must be listed.
    private static func tracks(_ metadata: ReelMetadata) -> [Track] {
        (1...4).map { number in
            let file = metadata.files.first { $0.name == "track_\(number).wav" }!
            return Track(number: number, size: file.size, sha256: file.sha256)
        }
    }

    /// Writes one track into a folder as a WAV file, checking its SHA-256 on the way.
    ///
    /// The file is named `<tape name> track_<n>.wav`. It never overwrites a file: a taken name gets a number, as
    /// Finder does. Only a little of the track is in memory at a time.
    ///
    /// - Precondition: `number` is 1 to 4.
    /// - Parameters:
    ///   - number: The track, 1 to 4.
    ///   - folder: The local folder to write it into. It must exist.
    /// - Returns: The file written.
    /// - Throws: `FieldError` with `.archiveMismatch` if the track no longer matches (the file isn't kept),
    ///   `.invalidArchive`, or `.localFileFailed`.
    public func extractTrack(_ number: Int, to folder: URL) throws(FieldError) -> URL {
        precondition((1...4).contains(number), "a tape's tracks are 1 to 4")
        let track = tracks[number - 1]
        let name = "track_\(number).wav"
        let destination = try Self.create(folder.appending(path: "\(self.name.string) \(name)"))
        var hash = SHA256()
        var size = 0
        do {
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }
            try Self.read(url) { entry, _, chunks in
                guard entry == name else { return false }
                do {
                    try chunks { chunk in
                        hash.update(data: chunk)
                        size += chunk.count
                        try handle.write(contentsOf: chunk)
                    }
                } catch let error as FieldError {
                    throw error
                } catch {
                    throw FieldError(.localFileFailed, underlying: error)
                }
                return true
            }
            guard size == track.size, hash.finalize().map({ String(format: "%02x", $0) }).joined() == track.sha256 else {
                throw FieldError(.archiveMismatch, reason: "\(name) no longer matches what was checked when the archive was opened")
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw FieldError.local(error)
        }
    }

    /// One track's file, read whole and checked against its SHA-256, for writing it back to the OP-1.
    ///
    /// - Throws: `FieldError` with `.archiveMismatch` if it no longer matches what was checked when the archive was
    ///   opened, `.invalidArchive`, or `.localFileFailed`.
    func trackData(_ number: Int) throws(FieldError) -> Data {
        let track = tracks[number - 1]
        let name = "track_\(number).wav"
        var data = Data(capacity: track.size)
        try Self.read(url) { entry, _, chunks in
            guard entry == name else { return false }
            try chunks { data.append($0) }
            return true
        }
        guard data.count == track.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == track.sha256 else {
            throw FieldError(.archiveMismatch, reason: "\(name) no longer matches what was checked when the archive was opened")
        }
        return data
    }

    // MARK: Reading

    static let expected = Set(ReelArchiveWriter.tapeFiles + [ReelMetadata.fileName])
    /// The most ``details(contentsOf:)`` reads of `tape.json` or `reel.json`. Both are about a kilobyte.
    private static let smallFileLimit = 1 << 20
    private static let chunkSize = 1 << 20

    /// Reads the archive's entries in order. For each, `visit` gets its name, its size and a function that reads its
    /// data in chunks, and returns whether it read them. Data it skips isn't read: Apple Archive moves past it when the
    /// next header is read, so skipping the tracks of an uncompressed archive costs almost nothing.
    private static func read(_ url: URL, visit: (String, Int, (_ each: (Data) throws -> Void) throws -> Void) throws -> Bool)
        throws(FieldError) {
        // Apple Archive reports a missing or unreadable file only as an I/O error, so that's told apart first.
        guard FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else {
            throw FieldError(.localFileFailed, underlying: CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]))
        }
        do {
            try ArchiveByteStream.withFileStream(path: FilePath(url.path(percentEncoded: false)), mode: .readOnly,
                                                 options: [], permissions: []) { file in
                try ArchiveByteStream.withDecompressionStream(readingFrom: file) { decompressed in
                    try ArchiveStream.withDecodeStream(readingFrom: decompressed) { decoder in
                        while let header = try decoder.readHeader() {
                            guard case .string(_, let name)? = header.field(forKey: ArchiveHeader.FieldKey("PAT")),
                                  case .uint(_, let type)? = header.field(forKey: ArchiveHeader.FieldKey("TYP")),
                                  type == UInt64(ArchiveHeader.EntryType.regularFile.rawValue) else {
                                throw FieldError(.invalidArchive, reason: "it holds something other than files")
                            }
                            var size = 0
                            if case .blob(_, let blobSize, _)? = header.field(forKey: ArchiveHeader.FieldKey("DAT")) {
                                size = Int(blobSize)
                            }
                            let chunks = { (each: (Data) throws -> Void) throws in
                                var buffer = Data(count: min(chunkSize, max(size, 1)))
                                var remaining = size
                                while remaining > 0 {
                                    let count = min(remaining, buffer.count)
                                    try buffer.withUnsafeMutableBytes {
                                        try decoder.readBlob(key: ArchiveHeader.FieldKey("DAT"),
                                                             into: UnsafeMutableRawBufferPointer(rebasing: $0[..<count]))
                                    }
                                    try each(buffer.prefix(count))
                                    remaining -= count
                                }
                            }
                            _ = try visit(name, size, chunks)
                        }
                    }
                }
            }
        } catch {
            throw local(error, reading: true)
        }
    }

    /// A FieldError as it is, and anything else from Apple Archive or the file system as a file that can't be read.
    private static func local(_ error: any Error, reading: Bool) -> FieldError {
        if let error = error as? FieldError { return error }
        if error is ArchiveError, reading {
            return FieldError(.invalidArchive, underlying: error, reason: "it isn't an Apple Archive that can be read")
        }
        return FieldError(.localFileFailed, underlying: error)
    }

    /// Makes an empty file at `url`, or at the first free numbered name next to it, never one that exists.
    private static func create(_ url: URL) throws(FieldError) -> URL {
        var number = 1
        while true {
            let candidate = number == 1 ? url : FieldDevice.numbered(url, number)
            do {
                let descriptor = try FileDescriptor.open(FilePath(candidate.path(percentEncoded: false)), .writeOnly,
                                                         options: [.create, .exclusiveCreate],
                                                         permissions: FilePermissions(rawValue: 0o644))
                try descriptor.close()
                return candidate
            } catch Errno.fileExists {
                number += 1
            } catch {
                throw FieldError(.localFileFailed, underlying: error)
            }
        }
    }
}

extension FieldError {
    /// A FieldError as it is, and any other error as a local file that couldn't be read or written.
    static func local(_ error: any Error) -> FieldError {
        error as? FieldError ?? FieldError(.localFileFailed, underlying: error)
    }
}

import Foundation
import Testing
@testable import FieldTapeKit

/// `ReelArchive.details(contentsOf:)`: an archive's details, read without its tracks and without checking them
/// (decided by the owner, 2026-11-17, docs/FUTURE.md).
@Suite struct ReelArchiveDetailsTests {
    typealias Archives = ReelArchiveTests

    static func expectRefusal(_ code: FieldError.Code, _ reason: String, reading url: URL) {
        #expect { try ReelArchive.details(contentsOf: url) } throws: { error in
            let error = error as? FieldError
            return error?.code == code && error?.reason == reason
        }
    }

    /// Everything the details hold is what a full open finds, however the archive is compressed, since skipping a
    /// compressed track still has to get past it.
    @Test(arguments: [ReelArchive.Compression.none, .lz4, .lzfse, .zlib, .lzma])
    func detailsAreWhatAFullOpenFinds(compression: ReelArchive.Compression) throws {
        let folder = try Archives.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Archives.write(to: folder.appending(path: "2026-220#02.reelarchive"), compression: compression)

        let details = try ReelArchive.details(contentsOf: url)
        let archive = try ReelArchive(contentsOf: url)
        #expect(details.url == url)
        #expect(details.format == archive.format)
        #expect(details.name == archive.name && details.type == archive.type)
        #expect(details.model == archive.model && details.serialNumber == archive.serialNumber)
        #expect(details.firmware == archive.firmware && details.created == archive.created)
        #expect(details.manifest == archive.manifest)
        #expect(details.tracks == archive.tracks)
        #expect(details.duration == archive.duration)
        #expect(details.recordedTracks == [1, 3])
    }

    /// The archive copyTape writes, from a tape on the simulated OP-1.
    @Test func readsAnArchiveCopiedOffTheOP1() async throws {
        let folder = try Archives.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = FieldDevice.simulated { SimulatedTape("2026-276#01", type: .diskMini, seconds: [2, 0, 0, 1.5]) }
        let tape = try #require(try await device.tapes().first)
        let archive = try await device.copyTape(tape, to: folder)

        let details = try ReelArchive.details(contentsOf: archive.url)
        #expect(details.name == tape.name && details.type == .diskMini)
        #expect(details.duration == tape.duration)
        #expect(details.recordedTracks == tape.recordedTracks)
        #expect(details.tracks == archive.tracks)
    }

    /// Every later version reads every earlier format's details too.
    @Test func readsTheFormat1Fixture() throws {
        let details = try ReelArchive.details(contentsOf: Archives.fixture)
        #expect(details.format == 1)
        #expect(details.name.string == "2026-220#02" && details.type == .vintage && details.serialNumber == "SIMULATED")
        #expect(details.created == Archives.created)
        #expect(details.manifest.data == Archives.files[4].1)
        #expect(details.tracks.map(\.size) == Archives.files.prefix(4).map(\.1.count))
    }

    /// Nothing is checked, as decided: a damaged track still reads, and only a full open, which every restore needs,
    /// refuses it.
    @Test func aDamagedTrackStillReadsButDoesntOpen() throws {
        let folder = try Archives.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Archives.write(to: folder.appending(path: "a.reelarchive"))
        try Archives.damage(url)

        let details = try ReelArchive.details(contentsOf: url)
        #expect(details.tracks[0].size == Archives.files[0].1.count)
        Archives.expectRefusal(.archiveMismatch, "track_1.wav's SHA-256 isn't the one reel.json records", opening: url)
    }

    @Test func refusesWhatItCantRead() throws {
        let folder = try Archives.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "x.reelarchive")

        try Data("not an archive at all".utf8).write(to: url)
        Self.expectRefusal(.invalidArchive, "it isn't an Apple Archive that can be read", reading: url)

        try Archives.writeRaw(to: url, Archives.files)
        Self.expectRefusal(.invalidArchive, "it has no reel.json", reading: url)

        try Archives.writeRaw(to: url, Array(Archives.files.dropLast()) + [("reel.json", try Archives.reel())])
        Self.expectRefusal(.invalidArchive, "it's missing tape.json", reading: url)

        try Archives.writeRaw(to: url, Archives.files + [("reel.json", try Archives.reel(format: 2))])
        Self.expectRefusal(.invalidArchive, "it's format 2, from a newer FieldTapeKit than this one, which reads up to 1",
                           reading: url)

        try Archives.writeRaw(to: url, Archives.files + [("reel.json", Data("{".utf8))])
        Self.expectRefusal(.invalidArchive, "its reel.json can't be read", reading: url)

        try Archives.writeRaw(to: url, Archives.files + [("reel.json", try Archives.reel(files: Array(Archives.files.dropFirst())))])
        Self.expectRefusal(.invalidArchive, "its reel.json doesn't list a tape's four tracks", reading: url)

        var unreadable = Archives.files
        unreadable[4].1 = Data("[]".utf8)
        try Archives.writeRaw(to: url, unreadable + [("reel.json", try Archives.reel(files: unreadable))])
        #expect { try ReelArchive.details(contentsOf: url) } throws: { ($0 as? FieldError)?.code == .invalidArchive }
    }

    /// A tape.json or reel.json far larger than any tape's isn't read into memory.
    @Test func refusesAnOversizedSmallFile() throws {
        let folder = try Archives.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "x.reelarchive")
        var files = Archives.files
        files[4].1 = Data(count: (1 << 20) + 1)
        try Archives.writeRaw(to: url, files + [("reel.json", try Archives.reel())])
        Self.expectRefusal(.invalidArchive, "its tape.json is 1048577 bytes, far larger than a tape's", reading: url)
    }

    @Test func aMissingFileCantBeRead() {
        let url = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID()).reelarchive")
        #expect { try ReelArchive.details(contentsOf: url) } throws: { ($0 as? FieldError)?.code == .localFileFailed }
    }
}

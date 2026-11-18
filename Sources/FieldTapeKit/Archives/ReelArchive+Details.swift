import Foundation

extension ReelArchive {
    /// What a `.reelarchive` says about itself, read quickly and without checking its files.
    ///
    /// Get one from ``ReelArchive/details(contentsOf:)``, to list archives without reading each one whole. It comes from
    /// the archive's own `reel.json` and `tape.json`: its tracks' sizes and SHA-256s are as recorded, not checked. So
    /// it's never a ``ReelArchive``, and can't be restored. Open the archive with ``ReelArchive/init(contentsOf:)`` to
    /// check it and restore it.
    ///
    /// Read the details again when the file might have changed. They're a snapshot of the file when it was read, and
    /// moving it doesn't update ``url``.
    public struct Details: Sendable, Hashable {
        /// Where the details were read from.
        public let url: URL
        /// The format the archive was written in.
        public let format: Int
        /// The tape's name on the OP-1 when it was archived.
        public let name: TapeName
        /// The tape's type, as `reel.json` records it.
        public let type: TapeType
        /// The OP-1 it came from.
        public let model: String
        /// The serial number of the OP-1 it came from.
        public let serialNumber: String
        /// The firmware it was archived on.
        public let firmware: String
        /// When the archive was written.
        public let created: Date
        /// The archived `tape.json`.
        public let manifest: TapeManifest
        /// All four tracks, in order, with their sizes and SHA-256s as `reel.json` records them.
        public let tracks: [Track]

        /// To the end of the last clip.
        public var duration: Duration { Tape.duration(frames: manifest.endFrame) }

        /// The numbers, 1 to 4, of the tracks with audio.
        public var recordedTracks: [Int] { tracks.filter { !$0.isBlank }.map(\.number) }
    }
}

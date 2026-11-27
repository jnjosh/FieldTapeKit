import Foundation

/// One PTP transaction as ImageCaptureCore's `requestSendPTPCommand` shapes it: a command container and an
/// optional data phase go out, and the device's data phase and response container come back.
///
/// Its conformers are `DriverTransport` (FieldTapeDriver), `ImageCaptureTransport` and the simulated OP-1. The session
/// above doesn't know which one it's on: each one says what it is in `details` (docs/plans/mtp-routes.md, decision 5).
protocol MTPTransport: Sendable {
    func transact(command: Data, dataOut: Data?) async throws -> MTPTransaction

    /// What this transport is, for `FieldDevice` and FieldCheck. Read once the transport is ready, when the device
    /// connects.
    var details: TransportDetails { get }
}

extension MTPTransport {
    /// For a transport that doesn't say, such as a test's.
    var details: TransportDetails { TransportDetails(kind: .other) }
}

/// What a transport says about itself.
package struct TransportDetails: Sendable, Hashable {
    /// What the connection goes through.
    package var kind: TransportKind
    /// The USB device as the transport reports it, or nil if it doesn't (`device.identity`).
    package var usb: USBIdentity?
    /// What FieldTapeDriver claimed and how its session opened, or nil through another transport
    /// (`device.interface`, `session.implicit`).
    package var driver: DriverConnectionInfo?
    /// How a session reads whole objects through this transport, unless it's told otherwise.
    package var readPattern: ReadPattern

    package init(kind: TransportKind, usb: USBIdentity? = nil, driver: DriverConnectionInfo? = nil,
                 readPattern: ReadPattern = .getObjectOnly) {
        self.kind = kind
        self.usb = usb
        self.driver = driver
        self.readPattern = readPattern
    }
}

/// How a session reads a whole object. It's the session's setting, so any transport can be tried with either
/// (docs/plans/mtp-routes.md, decision 6). How the USB reads are sized is the transport's, out of the session's reach.
package enum ReadPattern: String, Sendable, Hashable, CaseIterable {
    /// A GetObject alone.
    case getObjectOnly
    /// libmtp's two property requests first: GetObjectPropsSupported for the object's format, then
    /// GetObjectPropValue for its size, then GetObject. With them, and reading as libmtp does, the driver read a 22 MB
    /// track 300 times in 300 without a stall (PROBE-NOTES.md, 2026-11-26). The driver's default.
    case propertyRequestsFirst
}

/// A transport whose connection can be closed and opened again, as ImageCaptureCore's session can. Only FieldCheck uses
/// it, to see whether that clears a stall (docs/plans/read-stall-investigation.md, H11).
protocol MTPReopenableTransport: MTPTransport {
    func closeSession() async throws
    func openSession() async throws
}

struct MTPTransaction: Sendable {
    var data: Data
    var response: Data
}

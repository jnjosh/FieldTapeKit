import Foundation

/// One PTP transaction as ImageCaptureCore's `requestSendPTPCommand` shapes it: a command container and an
/// optional data phase go out, and the device's data phase and response container come back.
///
/// The live transport is ImageCaptureCore (step 3). The simulated OP-1 is the other implementation.
protocol MTPTransport: Sendable {
    func transact(command: Data, dataOut: Data?) async throws -> MTPTransaction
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

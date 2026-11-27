import FieldTapeKit

extension FieldDevice {
    /// What this connection goes through, as FieldCheck's log names it: FieldTapeDriver, ImageCaptureCore or the
    /// simulated OP-1.
    public nonisolated var transportName: String { transport.rawValue }
}

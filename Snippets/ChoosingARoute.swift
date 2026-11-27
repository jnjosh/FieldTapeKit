// Chooses how to reach the OP-1, as Choosing a Route shows: the platform's own route, or ImageCaptureCore when the
// person has asked to connect without the driver. With no OP-1 plugged in, `swift run ChoosingARoute` waits until one is.
import FieldTapeKit

// snippet.choose
/// The OP-1s to show, through ImageCaptureCore if the person turned on "Connect without the driver", such as on an
/// iPhone, and otherwise through this platform's own route.
func connections(withoutDriver: Bool) -> some AsyncSequence<FieldDevice.ConnectionEvent, any Error> {
    FieldDevice.connections(through: withoutDriver ? .imageCaptureCore : .platform)
}
// snippet.end

// snippet.which
func describe(_ device: FieldDevice) -> String {
    if device.route == .imageCaptureCore {
        "Connected without the driver. A large copy can stall: if it does, leave MTP mode on the OP-1 and enter it again."
    } else {
        "Connected through \(device.route)."
    }
}
// snippet.end

do {
    for try await event in connections(withoutDriver: false) {
        if case .connected(let device) = event { print(describe(device)) }
    }
} catch {
    print(error.localizedDescription)
}

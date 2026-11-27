import FieldTapeKit
import Foundation

extension FieldDevice {
    /// What this connection goes through, as FieldCheck's log names it: FieldTapeDriver, ImageCaptureCore or the
    /// simulated OP-1.
    public nonisolated var transportName: String { transport.rawValue }
}

/// How FieldCheck reaches the OP-1, chosen at launch, so routes and read patterns can be compared on one device
/// (docs/plans/mtp-routes.md, step 6):
/// - `-Route driver`, `-Route imageCaptureCore` or `-Route simulated`. Without it, the platform's own: FieldTapeDriver
///   on iOS and iPadOS, ImageCaptureCore on macOS, and a simulated OP-1 in the iOS simulator.
/// - `-PropertyRequests YES` or `NO`, for libmtp's two property requests before each GetObject. Without it, each
///   transport's own: on through FieldTapeDriver, off otherwise.
public struct ConnectionChoice: Sendable {
    let route: FieldDevice.Route
    let readPattern: ReadPattern?

    /// Reads the choice from `defaults`, where launch arguments land. `simulated` is what a chosen simulated OP-1
    /// holds. The iOS simulator's own, without `-Route`, holds nothing.
    public init(_ defaults: UserDefaults = .standard, simulated: SimulatedContents = SimulatedContents()) {
        route = switch defaults.string(forKey: "Route") {
        case "driver": .fieldTapeDriver
        case "imageCaptureCore": .imageCaptureCore
        case "simulated": .simulated(simulated)
        default: .platform
        }
        readPattern = defaults.object(forKey: "PropertyRequests") == nil ? nil
            : defaults.bool(forKey: "PropertyRequests") ? .propertyRequestsFirst : .getObjectOnly
    }

    /// The route's name: FieldTapeDriver, ImageCaptureCore or the simulated OP-1.
    public var routeName: String { route.name }

    /// Whether it goes through FieldTapeDriver, which the person turns on in Settings.
    public var isDriver: Bool {
        if case .fieldTapeDriver = route { true } else { false }
    }

    /// What `-PropertyRequests` asked for, for the log, or nil if it wasn't given.
    public var readPatternDescription: String? {
        readPattern.map { $0 == .propertyRequestsFirst ? "the property requests first" : "GetObject only" }
    }

    /// The connect and disconnect events through this route. Each call makes its own, so call it once.
    @MainActor
    public func connections() -> AsyncThrowingStream<FieldDevice.ConnectionEvent, any Error> {
        FieldDevice.connections(through: route, readPattern: readPattern)
    }
}

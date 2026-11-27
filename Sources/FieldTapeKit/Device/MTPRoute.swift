import Foundation

/// A way to reach OP-1s: it finds them, gets each one ready for PTP, and gives `DeviceMonitor` a transport for it
/// (docs/plans/mtp-routes.md, decision 2). Everything after that, connecting, keeping track of each `FieldDevice`, and
/// telling listeners, is `DeviceMonitor`'s, the same for every route.
///
/// A route does whatever its platform needs before PTP can be sent: ImageCaptureCore asks for authorization, opens
/// its session and waits for the catalog, and FieldTapeDriver opens its service and sends OpenSession. A route owns
/// its transports: when an OP-1 goes, it marks that one's transport removed before it reports `removed`, so nothing
/// more is sent through it.
///
/// A route reports to one `DeviceMonitor`, and only between `start(_:)` and `stop()`.
@MainActor
protocol MTPRoute: AnyObject {
    /// Starts finding OP-1s, and reporting them to `report`, first each one already there. It's called when the first
    /// listener arrives.
    func start(_ report: @escaping @MainActor (RouteEvent) -> Void)

    /// Stops reporting. OP-1s already found stay connected. It's called when the last listener leaves.
    func stop()
}

/// Names one OP-1 the route found, for as long as it's there. A reconnect may reuse it, once `removed` was reported.
struct RouteKey: Hashable, Sendable {
    private let value: UInt

    init(_ object: ObjectIdentifier) {
        value = UInt(bitPattern: object)
    }

    init(_ number: UInt64) {
        value = UInt(number)
    }
}

/// What a route reports to `DeviceMonitor`.
enum RouteEvent: Sendable {
    /// An OP-1 is ready for PTP through `transport`. `DeviceMonitor` reads its info and connects it.
    case found(RouteKey, any MTPTransport)
    /// The OP-1 went: unplugged, out of MTP mode, or let go of. Its transport is already marked removed.
    case removed(RouteKey)
    /// Something the platform reported by itself on this OP-1's connection, such as a PTP event, for its session's log.
    /// One that comes before the device is connected is kept until it is.
    case note(RouteKey, String)
    /// An OP-1 was found but couldn't be got ready. Watching goes on.
    case couldNotOpen(FieldError)
    /// The route can't go on, such as when the app isn't authorized. Every listener's stream ends with this.
    case failed(FieldError)
}

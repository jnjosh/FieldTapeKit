import Foundation
import os

extension FieldDevice {
    /// Connect and disconnect events for every OP-1 in MTP mode.
    ///
    /// Each iteration starts with a `.connected` event for every OP-1 already attached. Watching starts when
    /// something iterates and stops when the last iterating task is cancelled. Several listeners share one watch.
    ///
    /// On iOS and iPadOS, OP-1s are found only through FieldTapeDriver, FieldTapeKit's USB driver, which the app embeds
    /// and the person turns on in Settings. It runs on iPads with an M-series chip. With no driver, or with it off,
    /// nothing is found, and nothing says why. On macOS, OP-1s are found with ImageCaptureCore.
    ///
    /// An OP-1 that's found but can't be opened, such as when another app holds it, is a `.couldNotOpen` event
    /// with `.deviceRefused` and the system's error as `underlying`, and watching goes on.
    ///
    /// The iOS simulator has no USB devices, so there it yields one simulated OP-1, as ``simulated(_:)`` makes it with
    /// no contents: a 1.7.3 OP-1 with no tapes. It connects when watching starts, and never disconnects.
    ///
    /// - Throws: `FieldError` with `.notAuthorized` if the system denies access to connected devices. Neither
    ///   FieldTapeDriver nor ImageCaptureCore on macOS asks for it today.
    public static var connections: some AsyncSequence<ConnectionEvent, any Error> {
        ConnectionHub.stream { DeviceMonitor.shared.hub }
    }

    /// A way to reach OP-1s, for FieldCheck to choose one (docs/plans/mtp-routes.md, step 6).
    package enum Route: Sendable {
        /// FieldTapeDriver, the default on iOS and iPadOS. It finds nothing unless the app embeds the driver.
        case fieldTapeDriver
        /// ImageCaptureCore, the default on macOS. On iOS it asks for camera access first.
        case imageCaptureCore
        /// One simulated 1.7.3 OP-1 with these contents added, as ``simulated(_:)`` makes it. The default in the iOS
        /// simulator, with none.
        case simulated(SimulatedContents)

        /// The route `connections` uses on this platform.
        package static var platform: Route {
            #if targetEnvironment(simulator)
            .simulated(SimulatedContents())
            #elseif os(iOS)
            .fieldTapeDriver
            #else
            .imageCaptureCore
            #endif
        }

        /// Its name, for a log.
        package var name: String {
            switch self {
            case .fieldTapeDriver: TransportKind.fieldTapeDriver.rawValue
            case .imageCaptureCore: TransportKind.imageCaptureCore.rawValue
            case .simulated: TransportKind.simulated.rawValue
            }
        }

        @MainActor
        fileprivate func make() -> any MTPRoute {
            switch self {
            case .fieldTapeDriver:
                return DriverRoute()
            case .imageCaptureCore:
                return ImageCaptureRoute()
            case .simulated(let contents):
                let route = SimulatedRoute()
                let device = SimulatedMTPDevice(contents: SimulatedNode.merge(contents.nodes, into: SimulatedNode.layout173,
                                                                              path: []))
                Task { await route.plugIn(device) }
                return route
            }
        }
    }

    /// Connect and disconnect events through `route`, as `connections` gives them through the platform's own. Each call
    /// makes its own route and monitor. `readPattern` overrides each transport's default. Package-only: it's for
    /// FieldCheck, to compare routes and read patterns (docs/plans/mtp-routes.md, decision 3).
    @MainActor
    package static func connections(through route: Route, readPattern: ReadPattern? = nil)
        -> AsyncThrowingStream<ConnectionEvent, any Error> {
        DeviceMonitor(route: route.make(), readPattern: readPattern).connections
    }

    /// Connect and disconnect events for the OP-1s `route` finds. Each call makes its own monitor, so give each route
    /// to one call only. For tests.
    @MainActor
    static func connections(through route: any MTPRoute, readPattern: ReadPattern? = nil)
        -> AsyncThrowingStream<ConnectionEvent, any Error> {
        DeviceMonitor(route: route, readPattern: readPattern).connections
    }
}

/// Turns what a route finds into `FieldDevice`s, and tells `ConnectionHub`, which `FieldDevice.connections` reads.
/// It's the one place that connects, the same for every route (docs/plans/mtp-routes.md, decision 2):
/// - A `found` OP-1 is connected with `FieldDevice.connect(over:)`, reading its device and storage info.
/// - One `removed` while it's being connected is dropped quietly, and one that couldn't be connected is a
///   `couldNotOpen`.
/// - A connected one that's `removed` is marked gone, and a `disconnected` event.
/// - A note goes to the connected device's session, or waits until it's connected.
///
/// Watching starts with the first listener and stops with the last, through the hub.
@MainActor
final class DeviceMonitor {
    /// The platform's own route, for `FieldDevice.connections`: FieldTapeDriver on iOS and iPadOS, ImageCaptureCore on
    /// macOS, and a simulated OP-1 in the iOS simulator.
    static let shared = DeviceMonitor(route: FieldDevice.Route.platform.make())

    let hub = ConnectionHub()
    private let route: any MTPRoute
    private let readPattern: ReadPattern?
    private let timeout: Duration
    private let slowAfter: Duration
    private let log = Logger(subsystem: "com.jnjosh.FieldTapeKit", category: "connections")

    /// OP-1s being connected, with the notes that came for each before it was.
    private var connecting: [RouteKey: [String]] = [:]
    private var connected: [RouteKey: FieldDevice] = [:]

    /// `readPattern` overrides each transport's default. `timeout` and `slowAfter` are each session's.
    init(route: any MTPRoute, readPattern: ReadPattern? = nil, timeout: Duration = .seconds(90),
         slowAfter: Duration = .seconds(30)) {
        self.route = route
        self.readPattern = readPattern
        self.timeout = timeout
        self.slowAfter = slowAfter
        hub.onWatchingChanged = { [unowned self] watching in
            if watching {
                self.route.start { [weak self] event in self?.handle(event) }
            } else {
                self.route.stop()
            }
        }
    }

    /// A new listener's events. The stream keeps the monitor, and its route, while it's iterated.
    var connections: AsyncThrowingStream<FieldDevice.ConnectionEvent, any Error> {
        ConnectionHub.stream { self.hub }
    }

    private func handle(_ event: RouteEvent) {
        switch event {
        case .found(let key, let transport):
            guard connecting[key] == nil, connected[key] == nil else { return }
            connecting[key] = []
            Task { await connect(key, over: transport) }
        case .removed(let key):
            connecting[key] = nil
            guard let device = connected.removeValue(forKey: key) else { return }
            log.info("Disconnected, from \(device.transport.rawValue, privacy: .public)")
            Task { await device.markRemoved() }
            hub.disconnected(device.id)
        case .note(let key, let note):
            if let device = connected[key] {
                Task { await device.session.hostNote(note) }
            } else {
                // Before the device is connected. One for an OP-1 that's gone is dropped.
                connecting[key]?.append(note)
            }
        case .couldNotOpen(let error):
            hub.couldNotOpen(error)
        case .failed(let error):
            hub.fail(error)
        }
    }

    private func connect(_ key: RouteKey, over transport: any MTPTransport) async {
        let device: FieldDevice
        do {
            device = try await FieldDevice.connect(over: transport, timeout: timeout, slowAfter: slowAfter,
                                                   readPattern: readPattern)
        } catch {
            // Gone while it was being connected, so it's no failure.
            guard connecting.removeValue(forKey: key) != nil else { return }
            log.error("Couldn't read the OP-1's info: \(String(describing: error), privacy: .public)")
            hub.couldNotOpen(FieldError.wrapping(error) as? FieldError ?? FieldError(.deviceRefused, underlying: error))
            return
        }
        // Takes the notes before each hop, so one that arrives meanwhile is logged after them, in order.
        while let notes = connecting[key], !notes.isEmpty {
            connecting[key] = []
            for note in notes { await device.session.hostNote(note) }
        }
        guard connecting.removeValue(forKey: key) != nil else {
            await device.markRemoved()
            return
        }
        log.info("Connected through \(device.transport.rawValue, privacy: .public): firmware \(device.info.firmware, privacy: .public)")
        connected[key] = device
        hub.connected(device)
    }
}

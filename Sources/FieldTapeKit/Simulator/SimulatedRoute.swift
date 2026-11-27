import Foundation
import Synchronization

/// A route to simulated OP-1s, which a test or FieldCheck plugs in and unplugs, so connecting, reconnecting and
/// failing to open can be tried without hardware (docs/plans/mtp-routes.md, decision 7). Give it to
/// `FieldDevice.connections(through:)`.
///
/// Like a real OP-1:
/// - Each time one is plugged in, it gets a new connection, so a `FieldDevice` from before an unplug stays
///   disconnected.
/// - Plugging one in again is a reconnect. Unplugging took it out of MTP mode, so it first does what the OP-1 does
///   then, with `SimulatedMTPDevice.leaveAndReenterMTPMode()`: new handles, lowercase names, and so on.
///
/// Internal for now: FieldCheck gets a package way to choose it in step 6. A public one, for apps' previews and tests,
/// is in docs/FUTURE.md.
@MainActor
final class SimulatedRoute: MTPRoute {
    private struct Plugged {
        let device: SimulatedMTPDevice
        let connection: SimulatedConnection
    }

    private var report: (@MainActor (RouteEvent) -> Void)?
    private var plugged: [RouteKey: Plugged] = [:]
    /// Simulated OP-1s that were plugged in before, so plugging one in again is a reconnect.
    private var seen: Set<RouteKey> = []
    /// How long a plugged-in OP-1 takes to be ready, as ImageCaptureCore's session and catalog do.
    private let readyAfter: Duration

    init(readyAfter: Duration = .zero) {
        self.readyAfter = readyAfter
    }

    /// Whether a monitor is listening.
    var isStarted: Bool { report != nil }

    /// Plugs `device` in, in MTP mode. If it was plugged in before, this is a reconnect.
    func plugIn(_ device: SimulatedMTPDevice) async {
        let key = RouteKey(ObjectIdentifier(device))
        guard plugged[key] == nil else { return }
        if !seen.insert(key).inserted { await device.leaveAndReenterMTPMode() }
        let connection = SimulatedConnection(device)
        plugged[key] = Plugged(device: device, connection: connection)
        guard report != nil else { return }
        await found(key, connection)
    }

    /// Unplugs `device`. Its connection fails every request from now on.
    func unplug(_ device: SimulatedMTPDevice) {
        let key = RouteKey(ObjectIdentifier(device))
        guard let gone = plugged.removeValue(forKey: key) else { return }
        gone.connection.markRemoved()
        report?(.removed(key))
    }

    /// Reports an OP-1 that was found but couldn't be got ready, such as when another app holds it.
    func failToOpen(_ error: FieldError = FieldError(.deviceRefused)) {
        report?(.couldNotOpen(error))
    }

    /// Reports that the route can't go on, such as when the app isn't authorized. Every listener's stream ends.
    func fail(_ error: FieldError = FieldError(.notAuthorized)) {
        report?(.failed(error))
    }

    /// Reports something the platform said by itself on `device`'s connection, for its session's log.
    func note(_ note: String, on device: SimulatedMTPDevice) {
        report?(.note(RouteKey(ObjectIdentifier(device)), note))
    }

    func start(_ report: @escaping @MainActor (RouteEvent) -> Void) {
        self.report = report
        for (key, plugged) in plugged {
            Task { await found(key, plugged.connection) }
        }
    }

    func stop() {
        report = nil
    }

    private func found(_ key: RouteKey, _ connection: SimulatedConnection) async {
        if readyAfter > .zero { try? await Task.sleep(for: readyAfter) }
        // Unplugged, or plugged in again, while it got ready.
        guard plugged[key]?.connection === connection else { return }
        report?(.found(key, connection))
    }
}

/// One connection to a simulated OP-1, from being plugged in to being unplugged. After that it sends nothing, as a
/// real transport does once its device is removed.
final class SimulatedConnection: MTPTransport {
    private let device: SimulatedMTPDevice
    private let removed = Mutex(false)

    init(_ device: SimulatedMTPDevice) {
        self.device = device
    }

    var details: TransportDetails { SimulatedMTPDevice.details }

    func markRemoved() {
        removed.withLock { $0 = true }
    }

    func transact(command: Data, dataOut: Data?) async throws -> MTPTransaction {
        guard !removed.withLock({ $0 }) else { throw MTPError.disconnected }
        return try await device.transact(command: command, dataOut: dataOut)
    }
}

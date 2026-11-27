import Foundation
internal import FieldTapeDriverInterface
import os

/// IOKit's notifications for FieldTapeDriver's services, as they're published and as they go.
final class DriverWatch: @unchecked Sendable {
    typealias Handler = @Sendable (_ appeared: Bool, _ registryID: UInt64) -> Void

    private let handler: Handler
    private var watch: FieldTapeDriverWatchRef?

    /// Starts watching. `handler` is called on the watch's own queue, first for each service already there.
    ///
    /// - Throws: `DriverConnectionError` if IOKit refuses.
    init(_ handler: @escaping Handler) throws(DriverConnectionError) {
        self.handler = handler
        var error: Int32 = 0
        // The watch holds this object unretained, and `stop()` ends the watch before the object can go.
        let context = Unmanaged.passUnretained(self).toOpaque()
        watch = FieldTapeDriverWatchStart({ context, appeared, registryID in
            guard let context else { return }
            Unmanaged<DriverWatch>.fromOpaque(context).takeUnretainedValue().handler(appeared != 0, registryID)
        }, context, &error)
        guard watch != nil else { throw DriverConnectionError(code: error) }
    }

    /// Stops the notifications. None comes after it returns.
    func stop() {
        guard let watch else { return }
        FieldTapeDriverWatchStop(watch)
        self.watch = nil
    }

    deinit {
        stop()
    }
}

/// Finds OP-1s through FieldTapeDriver and turns them into `FieldDevice`s, for `DeviceMonitor` on iOS and iPadOS,
/// where the driver is the only transport (ADR 0004's change log, 2026-11-26).
///
/// Each driver service that appears is opened, checked, and given a session. One that goes, as when the OP-1 is
/// unplugged or leaves MTP mode, is reported disconnected. The driver publishes its service only once it holds the OP-1
/// and its pipes are ready.
@MainActor
final class DriverMonitor {
    private let hub: ConnectionHub
    private let log = Logger(subsystem: "com.jnjosh.FieldTapeKit", category: "connections")
    private var watch: DriverWatch?
    /// Services being opened.
    private var opening: Set<UInt64> = []
    private var connected: [UInt64: (transport: DriverTransport, device: FieldDevice)] = [:]

    init(hub: ConnectionHub) {
        self.hub = hub
    }

    func start() {
        guard watch == nil else { return }
        do {
            watch = try DriverWatch { [weak self] appeared, registryID in
                Task { @MainActor [weak self] in
                    if appeared { self?.appeared(registryID) } else { self?.gone(registryID) }
                }
            }
            log.info("Watching for FieldTapeDriver")
        } catch {
            log.error("Couldn't watch for FieldTapeDriver: \(String(format: "0x%08x", UInt32(bitPattern: error.code)), privacy: .public)")
            hub.couldNotOpen(FieldError(.deviceRefused, underlying: error))
        }
    }

    /// Stops watching. OP-1s already connected stay connected.
    func stop() {
        watch?.stop()
        watch = nil
    }

    private func appeared(_ registryID: UInt64) {
        guard !opening.contains(registryID), connected[registryID] == nil else { return }
        log.info("Found FieldTapeDriver, opening it")
        opening.insert(registryID)
        Task { await connect(registryID) }
    }

    private func connect(_ registryID: UInt64) async {
        let transport: DriverTransport
        do {
            transport = try DriverTransport(connection: try IOKitDriverConnection(registryID: registryID))
            try await transport.openSession()
        } catch {
            failed(registryID, error)
            return
        }
        do {
            let device = try await FieldDevice.connect(over: transport, usb: transport.usb)
            // Gone while it was being opened.
            guard opening.remove(registryID) != nil else {
                transport.markRemoved()
                await device.markRemoved()
                return
            }
            log.info("Connected through FieldTapeDriver: firmware \(device.info.firmware, privacy: .public)")
            connected[registryID] = (transport, device)
            hub.connected(device)
        } catch {
            failed(registryID, error)
        }
    }

    private func failed(_ registryID: UInt64, _ error: any Error) {
        guard opening.remove(registryID) != nil else { return }
        log.error("Couldn't open the OP-1 through FieldTapeDriver: \(String(describing: error), privacy: .public)")
        hub.couldNotOpen(FieldError.wrapping(error) as? FieldError ?? FieldError(.deviceRefused, underlying: error))
    }

    private func gone(_ registryID: UInt64) {
        opening.remove(registryID)
        guard let (transport, device) = connected.removeValue(forKey: registryID) else { return }
        log.info("FieldTapeDriver let go of the OP-1")
        transport.markRemoved()
        Task { await device.markRemoved() }
        hub.disconnected(device.id)
    }
}

import Foundation
internal import FieldTapeDriverInterface
import os

/// Something watching for FieldTapeDriver's services, which can be stopped. `DriverWatch` in an app, and a fake in
/// tests.
protocol DriverWatching: AnyObject {
    func stop()
}

/// IOKit's notifications for FieldTapeDriver's services, as they're published and as they go.
final class DriverWatch: DriverWatching, @unchecked Sendable {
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

/// The route to OP-1s through FieldTapeDriver, the only one on iOS and iPadOS (ADR 0004's change log, 2026-11-26).
///
/// Each driver service that appears is opened, checked, and given its MTP session with OpenSession, then reported
/// `found`. One that goes, as when the OP-1 is unplugged or leaves MTP mode, has its transport marked removed and is
/// reported `removed`. The driver publishes its service only once it holds the OP-1 and its pipes are ready.
@MainActor
final class DriverRoute: MTPRoute {
    /// Starts a watch that calls its handler, on any queue, as services appear and go.
    typealias Watcher = (@escaping DriverWatch.Handler) throws -> any DriverWatching
    /// Opens the driver's connection for a service, by its registry ID.
    typealias Opener = @Sendable (UInt64) throws -> any DriverConnection

    private let watcher: Watcher
    private let opener: Opener
    private let log = Logger(subsystem: "com.jnjosh.FieldTapeKit", category: "connections")
    private var report: (@MainActor (RouteEvent) -> Void)?
    private var watch: (any DriverWatching)?
    /// Services being opened.
    private var opening: Set<UInt64> = []
    private var transports: [UInt64: DriverTransport] = [:]

    /// IOKit's watch and connection by default, and fakes in tests.
    init(watcher: @escaping Watcher = { try DriverWatch($0) },
         opener: @escaping Opener = { try IOKitDriverConnection(registryID: $0) }) {
        self.watcher = watcher
        self.opener = opener
    }

    func start(_ report: @escaping @MainActor (RouteEvent) -> Void) {
        self.report = report
        guard watch == nil else { return }
        do {
            watch = try watcher { [weak self] appeared, registryID in
                Task { @MainActor [weak self] in
                    if appeared { self?.appeared(registryID) } else { self?.gone(registryID) }
                }
            }
            log.info("Watching for FieldTapeDriver")
        } catch {
            let code = (error as? DriverConnectionError).map { String(format: "0x%08x", UInt32(bitPattern: $0.code)) }
            log.error("Couldn't watch for FieldTapeDriver: \(code ?? String(describing: error), privacy: .public)")
            report(.couldNotOpen(FieldError(.deviceRefused, underlying: error)))
        }
    }

    /// Stops watching. OP-1s already found stay connected.
    func stop() {
        watch?.stop()
        watch = nil
        report = nil
    }

    private func appeared(_ registryID: UInt64) {
        guard !opening.contains(registryID), transports[registryID] == nil else { return }
        log.info("Found FieldTapeDriver, opening it")
        opening.insert(registryID)
        Task { await open(registryID) }
    }

    private func open(_ registryID: UInt64) async {
        let transport: DriverTransport
        do {
            transport = try DriverTransport(connection: try opener(registryID))
            try await transport.openSession()
        } catch {
            guard opening.remove(registryID) != nil else { return }
            log.error("Couldn't open the OP-1 through FieldTapeDriver: \(String(describing: error), privacy: .public)")
            report?(.couldNotOpen(FieldError.wrapping(error) as? FieldError ?? FieldError(.deviceRefused, underlying: error)))
            return
        }
        // Gone while it was being opened.
        guard opening.remove(registryID) != nil else {
            transport.markRemoved()
            return
        }
        transports[registryID] = transport
        report?(.found(RouteKey(registryID), transport))
    }

    private func gone(_ registryID: UInt64) {
        opening.remove(registryID)
        guard let transport = transports.removeValue(forKey: registryID) else { return }
        log.info("FieldTapeDriver let go of the OP-1")
        transport.markRemoved()
        report?(.removed(RouteKey(registryID)))
    }
}

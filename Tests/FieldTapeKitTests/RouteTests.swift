import Foundation
import Synchronization
import Testing
@testable import FieldTapeKit

/// `DeviceMonitor` and the simulated route: what every route's OP-1s go through on their way to
/// `FieldDevice.connections` (docs/plans/mtp-routes.md, step 3).
@MainActor
@Suite struct RouteTests {
    private typealias Iterator = AsyncThrowingStream<FieldDevice.ConnectionEvent, any Error>.Iterator

    /// Starts listening, and waits until the route has been started.
    private func listen(_ route: SimulatedRoute, monitor: DeviceMonitor? = nil) async throws -> Iterator {
        let stream = monitor?.connections ?? FieldDevice.connections(through: route)
        let iterator = stream.makeAsyncIterator()
        try await settle { route.isStarted }
        return iterator
    }

    private func settle(until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func next(_ events: inout Iterator) async throws -> FieldDevice.ConnectionEvent? {
        try await events.next(isolation: MainActor.shared)
    }

    private func connected(_ event: FieldDevice.ConnectionEvent?) -> FieldDevice? {
        if case .connected(let device) = event { device } else { nil }
    }

    private func simulated(_ serial: String) async -> SimulatedMTPDevice {
        let device = SimulatedMTPDevice(serialNumber: serial)
        let tapes = await device.addFolder("tapes")
        _ = await device.addFolder("2026-220#02", in: tapes)
        return device
    }

    @Test func aListenerHearsEveryOP1AlreadyPluggedIn() async throws {
        let route = SimulatedRoute()
        await route.plugIn(await simulated("ONE"))
        await route.plugIn(await simulated("TWO"))
        var events = try await listen(route)
        let first = try #require(connected(try await next(&events)))
        let second = try #require(connected(try await next(&events)))
        #expect(Set([first.info.serialNumber, second.info.serialNumber]) == ["ONE", "TWO"])
        #expect(first.transport == .simulated)
        #expect(first.usb == .op1)
    }

    @Test func anOP1PluggedInWhileListeningConnects() async throws {
        let route = SimulatedRoute()
        var events = try await listen(route)
        await route.plugIn(await simulated("LATE"))
        let device = try #require(connected(try await next(&events)))
        #expect(device.info.serialNumber == "LATE")
        #expect(await device.isConnected)
    }

    @Test func unpluggingDisconnectsAndTheOldDeviceStaysGone() async throws {
        let route = SimulatedRoute()
        let op1 = await simulated("UNPLUG")
        var events = try await listen(route)
        await route.plugIn(op1)
        let device = try #require(connected(try await next(&events)))
        route.unplug(op1)
        guard case .disconnected(let id) = try await next(&events) else {
            Issue.record("expected disconnected")
            return
        }
        #expect(id == device.id)
        #expect(await !device.isConnected)
        await #expect(throws: MTPError.lost(.getStorageIDs), "the first request after an unplug is lost") {
            try await device.session.storageIDs()
        }

        await route.plugIn(op1)
        let again = try #require(connected(try await next(&events)))
        #expect(again.id != device.id, "a reconnect is a new FieldDevice")
        await #expect(throws: MTPError.disconnected, "the old one sends nothing, though the OP-1 is back") {
            try await device.session.storageIDs()
        }
    }

    @Test func aReconnectGivesNewHandles() async throws {
        let route = SimulatedRoute()
        let op1 = await simulated("HANDLES")
        var events = try await listen(route)
        await route.plugIn(op1)
        let before = try #require(connected(try await next(&events)))
        let handlesBefore = try await before.session.objectHandles(parent: PTPContainer.rootParent)
        route.unplug(op1)
        _ = try await next(&events)
        await route.plugIn(op1)
        let after = try #require(connected(try await next(&events)))
        let handlesAfter = try await after.session.objectHandles(parent: PTPContainer.rootParent)
        #expect(handlesBefore.count == handlesAfter.count)
        #expect(Set(handlesBefore).isDisjoint(with: handlesAfter), "as reconnect.handles saw on 1.7.3")
    }

    @Test func anOP1UnpluggedWhileItGetsReadyReportsNothing() async throws {
        let route = SimulatedRoute(readyAfter: .milliseconds(100))
        let gone = await simulated("GONE")
        var events = try await listen(route)
        await route.plugIn(gone)
        route.unplug(gone)
        await route.plugIn(await simulated("NEXT"))
        let device = try #require(connected(try await next(&events)), "nothing came before it")
        #expect(device.info.serialNumber == "NEXT")
    }

    @Test func anOP1UnpluggedWhileItsConnectedReportsNothing() async throws {
        let route = SimulatedRoute()
        let monitor = DeviceMonitor(route: route, timeout: .milliseconds(200), slowAfter: .milliseconds(200))
        let silent = SimulatedMTPDevice(serialNumber: "SILENT", faults: [.silent(fromRequest: 1)])
        var events = try await listen(route, monitor: monitor)
        await route.plugIn(silent)
        try await Task.sleep(for: .milliseconds(50))
        route.unplug(silent)
        await route.plugIn(await simulated("NEXT"))
        let device = try #require(connected(try await next(&events)), "no couldNotOpen for one that went")
        #expect(device.info.serialNumber == "NEXT")
    }

    @Test func anOP1ThatDoesntAnswerCouldNotBeOpened() async throws {
        let route = SimulatedRoute()
        let monitor = DeviceMonitor(route: route, timeout: .milliseconds(100), slowAfter: .milliseconds(100))
        var events = try await listen(route, monitor: monitor)
        await route.plugIn(SimulatedMTPDevice(faults: [.silent(fromRequest: 1)]))
        guard case .couldNotOpen(let error) = try await next(&events) else {
            Issue.record("expected couldNotOpen")
            return
        }
        #expect(error.code == .disconnected)
    }

    @Test func couldNotOpenReachesEveryListenerAndWatchingGoesOn() async throws {
        let route = SimulatedRoute()
        let monitor = DeviceMonitor(route: route)
        var first = try await listen(route, monitor: monitor)
        var second = monitor.connections.makeAsyncIterator()
        try await settle { monitor.hub.listenerCount == 2 }
        route.failToOpen(FieldError(.deviceRefused))
        guard case .couldNotOpen(let one) = try await next(&first), case .couldNotOpen(let two) = try await next(&second) else {
            Issue.record("expected couldNotOpen on both")
            return
        }
        #expect(one.code == .deviceRefused && two.code == .deviceRefused)
        await route.plugIn(await simulated("STILL"))
        #expect(connected(try await next(&first))?.info.serialNumber == "STILL")
    }

    @Test func aFailedRouteEndsEveryStream() async throws {
        let route = SimulatedRoute()
        let monitor = DeviceMonitor(route: route)
        var first = try await listen(route, monitor: monitor)
        var second = monitor.connections.makeAsyncIterator()
        try await settle { monitor.hub.listenerCount == 2 }
        route.fail(FieldError(.notAuthorized))
        await #expect { try await next(&first) } throws: { ($0 as? FieldError)?.code == .notAuthorized }
        await #expect { try await next(&second) } throws: { ($0 as? FieldError)?.code == .notAuthorized }
        var later = monitor.connections.makeAsyncIterator()
        await #expect("a later listener's stream ends at once") { try await next(&later) } throws: {
            ($0 as? FieldError)?.code == .notAuthorized
        }
    }

    @Test func watchingStartsWithTheFirstListenerAndStopsAfterTheLast() async throws {
        let route = SimulatedRoute()
        let monitor = DeviceMonitor(route: route)
        #expect(!route.isStarted)
        let one = Task { for try await _ in monitor.connections {} }
        let two = Task { for try await _ in monitor.connections {} }
        try await settle { monitor.hub.listenerCount == 2 }
        #expect(route.isStarted)
        one.cancel()
        try await settle { monitor.hub.listenerCount == 1 }
        #expect(route.isStarted)
        two.cancel()
        try await settle { !route.isStarted }
        #expect(!route.isStarted)
    }

    @Test func aNoteBeforeConnectingReachesTheSessionsLog() async throws {
        let route = SimulatedRoute(readyAfter: .milliseconds(50))
        let op1 = await simulated("NOTES")
        var events = try await listen(route)
        await route.plugIn(op1)
        route.note("catalog ready", on: op1)
        let device = try #require(connected(try await next(&events)))
        let lines = Mutex<[String]>([])
        await device.session.setTrace { line in lines.withLock { $0.append(line) } }
        #expect(lines.withLock { $0 } == ["· catalog ready"])
        route.note("PTP event", on: op1)
        try await settle { lines.withLock { $0.count } == 2 }
        #expect(lines.withLock { $0 }.last == "· PTP event")
    }

    @Test func theReadPatternCanBeChosen() async throws {
        let route = SimulatedRoute()
        var events = FieldDevice.connections(through: route, readPattern: .propertyRequestsFirst).makeAsyncIterator()
        try await settle { route.isStarted }
        await route.plugIn(await simulated("PATTERN"))
        let device = try #require(connected(try await next(&events)))
        #expect(await device.session.readPattern == .propertyRequestsFirst)
    }
}

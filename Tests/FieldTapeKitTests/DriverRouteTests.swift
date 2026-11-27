import Foundation
import Synchronization
import Testing
@testable import FieldTapeKit
import FieldTapeDriverInterface

/// FieldTapeDriver's route, with a fake IOKit watch and fake drivers (docs/plans/mtp-routes.md, step 4).
@MainActor
@Suite struct DriverRouteTests {
    private typealias Iterator = AsyncThrowingStream<FieldDevice.ConnectionEvent, any Error>.Iterator

    /// Stands in for IOKit's notifications: a test adds and removes services by registry ID.
    private final class FakeWatch: DriverWatching, @unchecked Sendable {
        private let handler = Mutex<DriverWatch.Handler?>(nil)
        private(set) var stopped = false

        func begin(_ handler: @escaping DriverWatch.Handler) -> FakeWatch {
            self.handler.withLock { $0 = handler }
            return self
        }

        var isWatching: Bool { handler.withLock { $0 != nil } }

        func add(_ registryID: UInt64) { handler.withLock { $0 }?(true, registryID) }
        func remove(_ registryID: UInt64) { handler.withLock { $0 }?(false, registryID) }

        func stop() {
            stopped = true
            handler.withLock { $0 = nil }
        }
    }

    /// The drivers a test's services open to, by registry ID, and which were opened.
    private final class Drivers: @unchecked Sendable {
        private let drivers = Mutex<[UInt64: FakeDriver]>([:])
        private let opened = Mutex<[UInt64]>([])

        subscript(_ registryID: UInt64) -> FakeDriver? {
            get { drivers.withLock { $0[registryID] } }
            set { drivers.withLock { $0[registryID] = newValue } }
        }

        var openedIDs: [UInt64] { opened.withLock { $0 } }

        func open(_ registryID: UInt64) throws -> any DriverConnection {
            opened.withLock { $0.append(registryID) }
            guard let driver = self[registryID] else { throw DriverConnectionError(code: -536_870_208) }
            return driver
        }
    }

    /// A fake driver that answers as `simulator` does, so connecting reads its device and storage info.
    private func driver(like simulator: SimulatedMTPDevice, sessionAnswer: UInt16 = 0x2001) async throws -> FakeDriver {
        var answers: [UInt16: FakeDriver.Answer] = [PTPOperation.openSession.rawValue: .init(code: sessionAnswer)]
        for operation: PTPOperation in [.getDeviceInfo, .getStorageIDs, .getStorageInfo] {
            let params: [UInt32] = operation == .getStorageInfo ? [SimulatedMTPDevice.storageID] : []
            let transaction = try await simulator.transact(
                command: PTPContainer.command(operation, transactionID: 1, params: params), dataOut: nil)
            answers[operation.rawValue] = .init(data: Array(PTPContainer.payload(transaction.data, for: operation)),
                                                code: PTPContainer.responseCode(transaction.response) ?? 0,
                                                params: PTPContainer.responseParams(transaction.response))
        }
        let answered = answers
        return FakeDriver { request in answered[request.operation] ?? .init(code: 0x2005) }
    }

    private func setUp() -> (FakeWatch, Drivers, DriverRoute) {
        let watch = FakeWatch(), drivers = Drivers()
        let route = DriverRoute(watcher: { handler in watch.begin(handler) }, opener: { try drivers.open($0) })
        return (watch, drivers, route)
    }

    private func listen(_ route: DriverRoute, _ watch: FakeWatch) async throws -> Iterator {
        let iterator = FieldDevice.connections(through: route).makeAsyncIterator()
        for _ in 0..<200 where !watch.isWatching { try await Task.sleep(for: .milliseconds(5)) }
        return iterator
    }

    private func next(_ events: inout Iterator) async throws -> FieldDevice.ConnectionEvent? {
        try await events.next(isolation: MainActor.shared)
    }

    private func connected(_ event: FieldDevice.ConnectionEvent?) -> FieldDevice? {
        if case .connected(let device) = event { device } else { nil }
    }

    @Test func aServiceThatAppearsIsOpenedAndConnected() async throws {
        let (watch, drivers, route) = setUp()
        let driver = try await driver(like: SimulatedMTPDevice(serialNumber: "DRIVEN"))
        drivers[0x100] = driver
        var events = try await listen(route, watch)
        watch.add(0x100)
        let device = try #require(connected(try await next(&events)))
        #expect(device.info.serialNumber == "DRIVEN")
        #expect(device.transport == .fieldTapeDriver)
        #expect(device.route == .fieldTapeDriver)
        #expect(device.usb == .op1)
        #expect(device.driverConnection?.openSessionResponse == 0x2001)
        #expect(await device.session.readPattern == .propertyRequestsFirst)
        #expect(driver.requests.map(\.operation) == [0x1002, 0x1001, 0x1004, 0x1005], "OpenSession first, as transaction 0")
        #expect(driver.requests.first?.transactionID == 0)
    }

    @Test func aSessionAlreadyOpenIsUsed() async throws {
        let (watch, drivers, route) = setUp()
        drivers[0x100] = try await driver(like: SimulatedMTPDevice(), sessionAnswer: 0x201E)
        var events = try await listen(route, watch)
        watch.add(0x100)
        let device = try #require(connected(try await next(&events)))
        #expect(device.driverConnection?.openSessionResponse == 0x201E)
    }

    @Test func aServiceThatGoesIsDisconnected() async throws {
        let (watch, drivers, route) = setUp()
        drivers[0x100] = try await driver(like: SimulatedMTPDevice())
        var events = try await listen(route, watch)
        watch.add(0x100)
        let device = try #require(connected(try await next(&events)))
        watch.remove(0x100)
        guard case .disconnected(let id) = try await next(&events) else {
            Issue.record("expected disconnected")
            return
        }
        #expect(id == device.id)
        #expect(await !device.isConnected)
        await #expect(throws: MTPError.self, "its transport sends nothing more") { try await device.session.storageIDs() }
    }

    @Test func aServiceAppearingTwiceIsOpenedOnce() async throws {
        let (watch, drivers, route) = setUp()
        drivers[0x100] = try await driver(like: SimulatedMTPDevice(serialNumber: "ONCE"))
        drivers[0x200] = try await driver(like: SimulatedMTPDevice(serialNumber: "SECOND"))
        var events = try await listen(route, watch)
        watch.add(0x100)
        watch.add(0x100)
        let first = try #require(connected(try await next(&events)))
        watch.add(0x200)
        let second = try #require(connected(try await next(&events)), "nothing came between them")
        #expect([first.info.serialNumber, second.info.serialNumber] == ["ONCE", "SECOND"])
        #expect(drivers.openedIDs == [0x100, 0x200])
    }

    @Test func aServiceThatCantBeOpenedCouldNotOpen() async throws {
        let (watch, _, route) = setUp()
        var events = try await listen(route, watch)
        watch.add(0x300)
        guard case .couldNotOpen(let error) = try await next(&events) else {
            Issue.record("expected couldNotOpen")
            return
        }
        #expect(error.code == .deviceRefused, "with IOKit's error underneath, as before")
        #expect(error.underlying as? DriverConnectionError == DriverConnectionError(code: -536_870_208))
    }

    @Test func aDriverOfAnotherInterfaceVersionCouldNotOpen() async throws {
        let (watch, drivers, route) = setUp()
        drivers[0x100] = FakeDriver(interfaceVersion: UInt32(FIELD_TAPE_DRIVER_INTERFACE_VERSION) + 1) { _ in .init() }
        var events = try await listen(route, watch)
        watch.add(0x100)
        guard case .couldNotOpen(let error) = try await next(&events) else {
            Issue.record("expected couldNotOpen")
            return
        }
        #expect(error.code == .deviceRefused)
        #expect(error.underlying as? DriverTransportError == .interfaceVersion(UInt32(FIELD_TAPE_DRIVER_INTERFACE_VERSION) + 1))
    }

    @Test func aRefusedSessionCouldNotOpen() async throws {
        let (watch, drivers, route) = setUp()
        drivers[0x100] = FakeDriver { _ in .init(code: 0x2002) }
        var events = try await listen(route, watch)
        watch.add(0x100)
        guard case .couldNotOpen = try await next(&events) else {
            Issue.record("expected couldNotOpen")
            return
        }
    }

    @Test func aWatchThatCantStartCouldNotOpen() async throws {
        let route = DriverRoute(watcher: { _ in throw DriverConnectionError(code: -536_870_212) }, opener: { _ in
            throw DriverConnectionError(code: 0)
        })
        var events = FieldDevice.connections(through: route).makeAsyncIterator()
        guard case .couldNotOpen(let error) = try await next(&events) else {
            Issue.record("expected couldNotOpen")
            return
        }
        #expect(error.code == .deviceRefused)
        #expect(error.underlying as? DriverConnectionError == DriverConnectionError(code: -536_870_212))
    }

    @Test func watchingStopsWithTheLastListener() async throws {
        let (watch, _, route) = setUp()
        let listening = Task { for try await _ in FieldDevice.connections(through: route) {} }
        for _ in 0..<200 where !watch.isWatching { try await Task.sleep(for: .milliseconds(5)) }
        #expect(watch.isWatching)
        listening.cancel()
        for _ in 0..<200 where !watch.stopped { try await Task.sleep(for: .milliseconds(5)) }
        #expect(watch.stopped)
    }
}

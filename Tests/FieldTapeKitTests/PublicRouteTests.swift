import Foundation
import Testing
@testable import FieldTapeKit

/// The public `FieldDevice.Route`, `connections(through:)` and `FieldDevice.route`.
@MainActor
@Suite struct PublicRouteTests {
    @Test func routesAreValuesWithNames() {
        #expect(FieldDevice.Route.fieldTapeDriver == .fieldTapeDriver)
        #expect(FieldDevice.Route.fieldTapeDriver != .imageCaptureCore)
        #expect(FieldDevice.Route.fieldTapeDriver.description == "FieldTapeDriver")
        #expect(FieldDevice.Route.imageCaptureCore.description == "ImageCaptureCore")
        #expect(Set<FieldDevice.Route>([.fieldTapeDriver, .imageCaptureCore, .fieldTapeDriver]).count == 2)
    }

    @Test func theDefaultIsThePlatformsOwn() {
        #if targetEnvironment(simulator)
        #expect(FieldDevice.Route.platform.description == "the simulated OP-1")
        #elseif os(iOS)
        #expect(FieldDevice.Route.platform == .fieldTapeDriver)
        #else
        #expect(FieldDevice.Route.platform == .imageCaptureCore)
        #endif
    }

    @Test func aSimulatedRoutesContentsDontCountInComparisons() {
        let full = FieldDevice.Route.simulated(SimulatedContents([]))
        #expect(full == .simulated())
        #expect(full.hashValue == FieldDevice.Route.simulated().hashValue)
        #expect(full != .imageCaptureCore)
    }

    @Test func everyListenerToARouteSharesOneWatch() {
        #expect(DeviceMonitor.shared(for: .fieldTapeDriver) === DeviceMonitor.shared(for: .fieldTapeDriver))
        #expect(DeviceMonitor.shared(for: .imageCaptureCore) === DeviceMonitor.shared(for: .imageCaptureCore))
        #expect(DeviceMonitor.shared(for: .fieldTapeDriver) !== DeviceMonitor.shared(for: .imageCaptureCore))
        #expect(DeviceMonitor.shared(for: .platform) === DeviceMonitor.shared(for: FieldDevice.Route.platform),
                "connections and connections(through: .platform) are the same")
    }

    @Test func aDeviceSaysWhichRouteItCameThrough() async throws {
        #expect(FieldDevice.simulated().route == .simulated())
        #expect(FieldDevice.simulated().route.description == "the simulated OP-1")
        let other = try await FieldDevice.connect(over: ScriptedTransport { _, operation in
            let device = SimulatedMTPDevice()
            let raw = PTPContainer.command(PTPOperation(rawValue: operation)!, transactionID: 1,
                                           params: operation == PTPOperation.getStorageInfo.rawValue ? [SimulatedMTPDevice.storageID] : [])
            return try await device.transact(command: raw, dataOut: nil)
        })
        #expect(other.route.description == "another transport")
        #expect(other.route != .fieldTapeDriver && other.route != .imageCaptureCore)
    }

    @Test func aSimulatedRouteConnectsThroughConnections() async throws {
        var events = FieldDevice.connections(through: .simulated(), readPattern: nil).makeAsyncIterator()
        guard case .connected(let device) = try await events.next(isolation: MainActor.shared) else {
            Issue.record("expected connected")
            return
        }
        #expect(device.route == .simulated())
        #expect(device.info.firmware == "1.7.3")
    }
}

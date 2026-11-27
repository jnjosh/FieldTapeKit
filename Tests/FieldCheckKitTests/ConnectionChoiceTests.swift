import FieldTapeKit
import Foundation
import Testing
@testable import FieldCheckKit

/// FieldCheck's `-Route` and `-PropertyRequests` launch arguments (docs/plans/mtp-routes.md, step 6).
@Suite struct ConnectionChoiceTests {
    private func defaults(_ values: [String: Any]) -> UserDefaults {
        let name = "ConnectionChoiceTests-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults
    }

    @Test func eachRouteByName() {
        #expect(ConnectionChoice(defaults(["Route": "driver"])).routeName == "FieldTapeDriver")
        #expect(ConnectionChoice(defaults(["Route": "driver"])).isDriver)
        #expect(ConnectionChoice(defaults(["Route": "imageCaptureCore"])).routeName == "ImageCaptureCore")
        #expect(ConnectionChoice(defaults(["Route": "simulated"])).routeName == "the simulated OP-1")
    }

    @Test func withoutOneThePlatformsOwn() {
        let choice = ConnectionChoice(defaults([:]))
        #if targetEnvironment(simulator)
        #expect(choice.routeName == "the simulated OP-1")
        #elseif os(iOS)
        #expect(choice.isDriver)
        #else
        #expect(choice.routeName == "ImageCaptureCore")
        #endif
        #expect(ConnectionChoice(defaults(["Route": "usb"])).routeName == choice.routeName, "an unknown name is ignored")
    }

    @Test func theReadPattern() {
        #expect(ConnectionChoice(defaults([:])).readPatternDescription == nil, "each transport's own")
        #expect(ConnectionChoice(defaults(["PropertyRequests": true])).readPatternDescription == "the property requests first")
        #expect(ConnectionChoice(defaults(["PropertyRequests": false])).readPatternDescription == "GetObject only")
        #expect(ConnectionChoice(defaults(["PropertyRequests": "YES"])).readPatternDescription == "the property requests first",
                "as a launch argument gives it")
    }

    @MainActor
    @Test func aSimulatedRouteConnectsItsOP1() async throws {
        let choice = ConnectionChoice(defaults(["Route": "simulated", "PropertyRequests": true]), simulated: contents)
        var events = choice.connections().makeAsyncIterator()
        guard case .connected(let device) = try await events.next(isolation: MainActor.shared) else {
            Issue.record("expected connected")
            return
        }
        #expect(device.transportName == "the simulated OP-1")
        #expect(try await device.tapes().map(\.name.string) == ["2026-220#02"])
    }

    @SimulatedContentsBuilder private var contents: SimulatedContents {
        SimulatedTape("2026-220#02", type: .vintage, seconds: [1])
    }
}

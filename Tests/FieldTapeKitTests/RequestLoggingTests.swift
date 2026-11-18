import Foundation
import OSLog
import Testing
@testable import FieldTapeKit

/// Every MTP request goes to the unified log, so an app's stall can be read from the device's log (2026-11-17).
@Suite struct RequestLoggingTests {
    /// The `mtp` category's messages in this process since `start`.
    static func logged(since start: Date) throws -> [OSLogEntryLog] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        return try store.getEntries(at: store.position(date: start))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "com.jnjosh.FieldTapeKit" && $0.category == "mtp" }
    }

    @Test func eachRequestAndItsAnswerIsLogged() async throws {
        let start = Date.now.addingTimeInterval(-1)
        let device = FieldDevice.simulated { SimulatedTape("logged tape", seconds: [1]) }
        _ = try await device.tapes()

        let messages = try Self.logged(since: start).map(\.composedMessage)
        #expect(messages.contains { $0.hasPrefix("→ getObjectHandles") })
        #expect(messages.contains { $0.hasPrefix("← getObjectHandles 0x2001") })
        #expect(messages.contains { $0.hasPrefix("→ getObject ") })
    }

    @Test func aFailedRequestIsAnError() async throws {
        let start = Date.now.addingTimeInterval(-1)
        let simulator = SimulatedMTPDevice()
        let device = try await FieldDevice.connect(over: simulator, usb: nil, timeout: .milliseconds(200),
                                                   slowAfter: .milliseconds(100))
        await simulator.add(faults: [.noAnswer(request: await simulator.requestCount + 1)])
        await #expect(throws: FieldError.self) { _ = try await device.tapes() }

        // The log is the whole test process's, and other tests run alongside, so this looks for these lines among theirs.
        let entries = try Self.logged(since: start)
        #expect(entries.contains {
            $0.level == .notice && $0.composedMessage.hasPrefix("⋯ getObjectHandles: no answer after")
        })
        #expect(entries.contains {
            $0.level == .error && $0.composedMessage.hasPrefix("✕ getObjectHandles: no answer after")
                && $0.composedMessage.hasSuffix("so the session is disconnected")
        })
    }
}

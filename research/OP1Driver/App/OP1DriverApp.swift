// ADR 0004's prototype app. It carries OP1Driver, says how to turn it on, and shows how far the driver got with the
// OP-1: matched, opened, configured, pipes, and one GetDeviceInfo read 16 KiB at a time. It runs the read test and
// the write test. Each launch writes op1driver-<timestamp>.txt to Documents, as FieldCheck does.

import SwiftUI

@main
struct OP1DriverApp: App {
    @State private var model = DriverModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}

struct ContentView: View {
    @Bindable var model: DriverModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("1. Turn on the driver in Settings › Apps › OP-1 Driver › Drivers.")
                    Text("2. Plug the OP-1 into this iPad, and enter MTP mode on the OP-1.")
                    Text("3. Come back here. The status updates by itself.")
                } header: {
                    Text("Steps")
                }
                Section {
                    ForEach(model.lines, id: \.self) { Text($0).font(.callout.monospaced()) }
                } header: {
                    Text("Driver")
                }
                Section {
                    Picker("Reads", selection: $model.mode) {
                        ForEach(ReadTest.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Button(model.testing ? "Reading…" : "Read track 4 \(ReadTestModel.times) times") {
                        model.runReadTest()
                    }
                    .disabled(model.testing || model.stage < UInt32(OP1DriverStagePipesCopied))
                } header: {
                    Text("Read test")
                } footer: {
                    Text("Opens a session and reads \(ReadTest.path.joined(separator: "/")) whole, \(ReadTestModel.times) times, each "
                         + "checked by SHA-256. Only reads. Takes a few minutes. Keep this app in front.")
                }
                Section {
                    Button(model.testing ? "Working…" : "Write and delete a test tape \(WriteTest.cycles) times") {
                        model.runWriteTest()
                    }
                    .disabled(model.testing || model.stage < UInt32(OP1DriverStagePipesCopied))
                } header: {
                    Text("Write test")
                } footer: {
                    Text("Writes to the OP-1. Each time, it makes tapes/\(WriteTest.folderName), sends a copy of track 4 into it, "
                         + "reads it back by SHA-256, and deletes it. It changes nothing that's already there, and won't start if "
                         + "tapes/\(WriteTest.folderName) exists or all 8 slots are taken. Stops at the first failure.")
                }
                Section {
                    ForEach(model.log, id: \.self) { Text($0).font(.caption.monospaced()) }
                } header: {
                    Text("Log, also in Documents/\(model.logName)")
                }
            }
            .navigationTitle("OP-1 Driver")
        }
        .task { await model.watch() }
    }
}

@MainActor @Observable
final class DriverModel {
    private(set) var lines: [String] = ["Looking for the driver…"]
    private(set) var log: [String] = []
    private(set) var stage: UInt32 = 0
    private(set) var testing = false
    var mode = ReadTest.Mode.libmtpReads
    let logName: String
    private let logURL: URL
    private let started = ContinuousClock.now
    private var lastSummary = ""

    init() {
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "")
        logName = "op1driver-\(stamp).txt"
        logURL = URL.documentsDirectory.appending(path: logName)
        let device = UIDevice.current
        record("OP-1 Driver prototype on \(device.model), \(device.systemName) \(device.systemVersion)")
    }

    /// Looks for the driver's service once a second, and records each change in what it reports.
    func watch() async {
        while !Task.isCancelled {
            if testing {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            let result = DriverConnection.readStatus()
            let summary: [String]
            switch result {
            case .notFound:
                stage = 0
                summary = ["No OP1Driver service. Either the driver is off in Settings, or it hasn't matched an OP-1."]
            case .openFailed(let code):
                summary = [String(format: "Found OP1Driver, but IOServiceOpen failed: 0x%08x", code)]
            case .callFailed(let code):
                summary = [String(format: "Opened OP1Driver, but reading its status failed: 0x%08x", code)]
            case .status(let status):
                stage = status.stage
                summary = describe(status)
            }
            let joined = summary.joined(separator: "\n")
            if joined != lastSummary {
                lastSummary = joined
                lines = summary
                summary.forEach { record($0) }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func runReadTest() {
        guard !testing else { return }
        testing = true
        record("Read test: \(ReadTest.path.joined(separator: "/")), up to \(ReadTestModel.times) times")
        let mode = mode
        Task.detached {
            ReadTest.run(times: ReadTestModel.times, mode: mode) { line in
                Task { @MainActor in self.record("Read test: " + line) }
            }
            await MainActor.run { self.testing = false }
        }
    }

    func runWriteTest() {
        guard !testing else { return }
        testing = true
        record("Write test: tapes/\(WriteTest.folderName), \(WriteTest.cycles) times, from \(ReadTest.path.joined(separator: "/"))")
        Task.detached {
            WriteTest.run { line in
                Task { @MainActor in self.record("Write test: " + line) }
            }
            await MainActor.run { self.testing = false }
        }
    }

    private func record(_ line: String) {
        let seconds = (ContinuousClock.now - started) / .seconds(1)
        let entry = String(format: "[%8.2f] ", seconds) + line
        log.append(entry)
        let data = Data((entry + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logURL)
        }
    }

    private func describe(_ s: OP1DriverStatus) -> [String] {
        let stages = ["none", "started: it matched the OP-1", "device opened", "configured", "interface opened",
                      "pipes copied", "GetDeviceInfo answered"]
        var out = [
            "Stage \(s.stage): \(s.stage < stages.count ? stages[Int(s.stage)] : "?")",
            String(format: "Last error: 0x%08x", UInt32(bitPattern: s.lastError)),
            "Message: \(Self.string(s.message))",
            String(format: "Device: 0x%04x:0x%04x, configuration %u", s.idVendor, s.idProduct, s.configurationValue),
        ]
        if s.stage >= UInt32(OP1DriverStageInterfaceOpened) || s.bulkIn != 0 {
            out.append(String(format: "Interface %u: class 0x%02x/0x%02x/0x%02x, bulk in 0x%02x (max packet %u), bulk out 0x%02x, interrupt in 0x%02x",
                              s.interfaceNumber, s.interfaceClass, s.interfaceSubClass, s.interfaceProtocol,
                              s.bulkIn, s.bulkInMaxPacket, s.bulkOut, s.interruptIn))
        }
        if s.deviceInfoReads > 0 {
            out.append(String(format: "GetDeviceInfo: response 0x%04x, %u bytes, %u reads, %u µs",
                              s.responseCode, s.deviceInfoLength, s.deviceInfoReads, s.deviceInfoMicroseconds))
            let data = Self.bytes(s.deviceInfo, count: min(Int(s.deviceInfoLength), Int(OP1_DRIVER_DEVICE_INFO_MAX)))
            if let info = DeviceInfo(container: data) {
                out.append("Device info: \(info.manufacturer), \(info.model), version \(info.version), serial \(info.serial)")
                out.append("Operations: \(info.operations.map { String(format: "0x%04x", $0) }.joined(separator: " "))")
            }
            out.append("Data: " + data.prefix(64).map { String(format: "%02x", $0) }.joined())
        }
        return out
    }

    private static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func bytes<T>(_ tuple: T, count: Int) -> Data {
        withUnsafeBytes(of: tuple) { Data($0.prefix(count)) }
    }
}

enum DriverConnection {
    enum Result {
        case notFound
        case openFailed(kern_return_t)
        case callFailed(kern_return_t)
        case status(OP1DriverStatus)
    }

    static func readStatus() -> Result {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("OP1Driver"))
        guard service != 0 else { return .notFound }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        let opened = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard opened == KERN_SUCCESS else { return .openFailed(opened) }
        defer { IOServiceClose(connection) }
        var status = OP1DriverStatus()
        var size = MemoryLayout<OP1DriverStatus>.size
        let called = IOConnectCallStructMethod(connection, 0, nil, 0, &status, &size)
        guard called == KERN_SUCCESS else { return .callFailed(called) }
        return .status(status)
    }
}

/// The parts of a PTP DeviceInfo dataset worth logging. Only reads; nothing here is sent to the OP-1.
struct DeviceInfo {
    var operations: [UInt16] = []
    var manufacturer = "", model = "", version = "", serial = ""

    init?(container: Data) {
        var reader = Reader(data: container, offset: 12)
        guard let _ = reader.u16(), let _ = reader.u32(), let _ = reader.u16(), let _ = reader.string(),
              let _ = reader.u16(), let operations = reader.array(), let _ = reader.array(), let _ = reader.array(),
              let _ = reader.array(), let _ = reader.array(), let manufacturer = reader.string(),
              let model = reader.string(), let version = reader.string(), let serial = reader.string()
        else { return nil }
        self.operations = operations
        self.manufacturer = manufacturer
        self.model = model
        self.version = version
        self.serial = serial
    }

    private struct Reader {
        let data: Data
        var offset: Int

        mutating func u8() -> UInt8? {
            guard offset < data.count else { return nil }
            defer { offset += 1 }
            return data[data.startIndex + offset]
        }
        mutating func u16() -> UInt16? {
            guard let a = u8(), let b = u8() else { return nil }
            return UInt16(a) | UInt16(b) << 8
        }
        mutating func u32() -> UInt32? {
            guard let a = u16(), let b = u16() else { return nil }
            return UInt32(a) | UInt32(b) << 16
        }
        mutating func array() -> [UInt16]? {
            guard let count = u32(), count < 1024 else { return nil }
            var out: [UInt16] = []
            for _ in 0..<count {
                guard let v = u16() else { return nil }
                out.append(v)
            }
            return out
        }
        mutating func string() -> String? {
            guard let count = u8() else { return nil }
            var units: [UInt16] = []
            for _ in 0..<count {
                guard let unit = u16() else { return nil }
                if unit != 0 { units.append(unit) }
            }
            return String(decoding: units, as: UTF16.self)
        }
    }
}

enum ReadTestModel {
    static let times = 100
}

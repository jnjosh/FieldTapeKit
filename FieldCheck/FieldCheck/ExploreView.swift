// Explore: a plain browser of a connected OP-1, built only on FieldTapeKit's public API, the way an app would use it.
// It lists folders, shows each item's details, and copies a file, or a whole tape as a .reelarchive, to this device.
// For the read stall, a file's page can also read it over and over, whole or in pieces, and after a failure close and
// reopen the session. Those are FieldCheckKit's, and the pieces and reopening go past the public API.
// It never changes the OP-1: ADR 0003 keeps FieldCheck's writes to its own scratch content, and the owner decided on
// read-only (2026-11-14).

import FieldCheckKit
import FieldTapeKit
import SwiftUI
import System

struct ExploreView: View {
    let devices: [FieldDevice]
    /// Where copies are noted, as the rest of FieldCheck's runs are. Nil in previews.
    let log: ConnectionLog?
    @State private var selected: FieldDevice.ID?

    private var device: FieldDevice? {
        devices.first { $0.id == selected } ?? devices.first
    }

    var body: some View {
        NavigationStack {
            Group {
                if let device {
                    FolderView(device: device, path: FilePath(), log: log)
                } else {
                    ContentUnavailableView("No OP-1", systemImage: "cable.connector",
                                           description: Text(connectPrompt))
                }
            }
            .toolbar {
                if devices.count > 1 {
                    Picker("OP-1", selection: $selected) {
                        ForEach(devices) { Text($0.info.serialNumber).tag(Optional($0.id)) }
                    }
                }
            }
        }
        // A reconnect is a new device with new handles, so browsing starts again from the root.
        .id(device?.id)
    }
}

struct FolderView: View {
    let device: FieldDevice
    let path: FilePath
    let log: ConnectionLog?
    @State private var items: [FieldItem]?
    @State private var failure: String?

    var body: some View {
        List {
            if Self.isTape(path) {
                TapeSection(device: device, path: path, log: log)
            }
            if let failure {
                Text(failure).foregroundStyle(.red)
            } else if let items {
                if items.isEmpty { Text("Empty").foregroundStyle(.secondary) }
                ForEach(items) { item in
                    NavigationLink {
                        if item.isDirectory {
                            FolderView(device: device, path: item.path, log: log)
                        } else {
                            ItemView(device: device, item: item, log: log)
                        }
                    } label: {
                        ItemRow(item: item)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(path.lastComponent?.string ?? "OP-1")
        .task { await load() }
        .refreshable { await load() }
    }

    /// A folder directly in `tapes/`.
    static func isTape(_ path: FilePath) -> Bool {
        path.components.count == 2 && path.components.first?.string.lowercased() == FilePath.op1Tapes.string
    }

    private func load() async {
        do {
            items = try await device.contentsOfDirectory(at: path)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// A tape folder's tape: what FieldTapeKit makes of it, and copying it off as a `.reelarchive`.
struct TapeSection: View {
    let device: FieldDevice
    let path: FilePath
    let log: ConnectionLog?
    @State private var tape: Tape?
    @State private var progress: ProgressManager?
    @State private var archive: ReelArchive?
    @State private var failure: String?

    var body: some View {
        Section {
            if let tape {
                LabeledContent("Type", value: tape.type?.description ?? "Unknown")
                LabeledContent("Length", value: tape.duration.formatted(.time(pattern: .minuteSecond)))
                LabeledContent("Recorded tracks", value: tape.recordedTracks.isEmpty ? "None"
                    : tape.recordedTracks.map(String.init).joined(separator: ", "))
                if tape.isSound {
                    Button(progress == nil ? "Copy tape to this device" : "Copying…") {
                        Task { await copyOff(tape) }
                    }
                    .disabled(progress != nil)
                    if let progress {
                        ProgressView(value: progress.fractionCompleted)
                    }
                } else {
                    Text("Not a sound tape, so it can't be copied: " + tape.problems.joined(separator: "; "))
                        .foregroundStyle(.orange)
                }
                if let archive {
                    LabeledContent("Copied to", value: "Documents/explore/\(archive.url.lastPathComponent)")
                    ShareLink(item: archive.url)
                }
            } else {
                ProgressView()
            }
            if let failure {
                Text(failure).foregroundStyle(.red)
            }
        } header: {
            Text("Tape")
        } footer: {
            Text("Copies the tape off as a .reelarchive, one track at a time, and checks the archive by SHA-256. "
                 + "The OP-1 isn't changed.")
        }
        .task { await load() }
    }

    private func load() async {
        do {
            // Through tapes(), since a name on the OP-1 may be one TapeName wouldn't give a new tape.
            let name = path.lastComponent?.string.lowercased()
            tape = try await device.tapes().first { $0.name.string == name }
            if tape == nil { failure = "There's no tape here any more." }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func copyOff(_ tape: Tape) async {
        let manager = ProgressManager(totalCount: 1)
        progress = manager
        defer { progress = nil }
        do {
            let folder = URL.fieldCheckFiles.appending(path: "explore")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = try await device.copyTape(tape, to: folder, progress: manager.subprogress(assigningCount: 1))
            archive = copy
            failure = nil
            let bytes = (try? FileManager.default.attributesOfItem(atPath: copy.url.path)[.size] as? Int) ?? 0
            log?.record("Explore: copied tape \(tape.name) to explore/\(copy.url.lastPathComponent), \(bytes) bytes")
        } catch {
            failure = error.localizedDescription
            log?.record("Explore: couldn't copy tape \(tape.name): \(error.localizedDescription)")
        }
    }
}

struct ItemRow: View {
    let item: FieldItem

    var body: some View {
        HStack {
            Image(systemName: item.isDirectory ? "folder" : "doc")
                .foregroundStyle(item.isDirectory ? .blue : .secondary)
            Text(item.name)
            Spacer()
            if !item.isDirectory {
                Text(item.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

struct ItemView: View {
    let device: FieldDevice
    let item: FieldItem
    let log: ConnectionLog?
    @State private var copying = false
    @State private var copy: URL?
    @State private var failure: String?
    @State private var times = 20
    @State private var pause = 0
    @State private var method = RepeatedRead.Method.whole
    @State private var repeated: RepeatedRead.Outcome?
    @State private var recovery: StallRecovery.Outcome?
    @State private var confirmingRecovery = false

    var body: some View {
        List {
            Section {
                LabeledContent("Path", value: item.path.string)
                LabeledContent("Size", value: "\(item.size.formatted()) bytes")
                LabeledContent("Format", value: item.format.label)
            }
            Section {
                Button(copying ? "Copying…" : "Copy to this device") {
                    Task { await copyOff() }
                }
                .disabled(copying || log?.running != nil)
                if let copy {
                    LabeledContent("Copied to", value: "Documents/explore/\(copy.lastPathComponent)")
                    ShareLink(item: copy)
                }
                if let failure {
                    Text(failure).foregroundStyle(.red)
                }
            } footer: {
                Text("Reads the file with one GetObject, saves it under a new name if one's taken, and checks the copy by SHA-256.")
            }
            if let log {
                Section {
                    Picker("Read", selection: $method) {
                        ForEach(RepeatedRead.Method.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Reads", selection: $times) {
                        ForEach([1, 3, 5, 10, 20, 50], id: \.self) { Text($0 == 1 ? "Once" : "\($0) times").tag($0) }
                    }
                    Picker("Pause between reads", selection: $pause) {
                        ForEach([0, 2, 10], id: \.self) { Text($0 == 0 ? "None" : "\($0) s").tag($0) }
                    }
                    Button(log.running == device.id ? "Reading…" : "Read repeatedly") {
                        Task {
                            repeated = nil
                            recovery = nil
                            repeated = await log.runRepeatedRead(of: item.path, times: times, pause: .seconds(pause),
                                                                 method: method, on: device)
                        }
                    }
                    .disabled(copying || log.running != nil)
                    if let repeated {
                        LabeledContent("Worked", value: "\(repeated.succeeded)")
                        if let failure = repeated.failure {
                            Text(failure).foregroundStyle(.red)
                            Button("Close and reopen the session…") { confirmingRecovery = true }
                                .disabled(log.running != nil)
                        }
                    }
                    if let recovery {
                        Text(recovery.summary).foregroundStyle(recovery.answered ? .green : .red)
                    }
                } header: {
                    Text("Repeated read")
                } footer: {
                    Text("Only reads, and keeps nothing. Stops at the first read that fails. Validate's log has each read.")
                }
            }
        }
        .navigationTitle(item.name)
        .confirmationDialog("Close and reopen the session?", isPresented: $confirmingRecovery, titleVisibility: .visible) {
            Button("Close and reopen") {
                Task { recovery = await log?.runStallRecovery(on: device) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Asks ImageCaptureCore to close its session with the OP-1 and open it again, then lists the root. It writes "
                 + "nothing. The OP-1 may leave MTP mode, or need a restart.")
        }
    }

    private func copyOff() async {
        copying = true
        defer { copying = false }
        do {
            let folder = URL.fieldCheckFiles.appending(path: "explore")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = try await device.copyItem(at: item.path, to: folder.appending(path: item.name))
            copy = url
            failure = nil
            log?.record("Explore: copied \(item.path) to explore/\(url.lastPathComponent), \(item.size) bytes")
        } catch {
            failure = error.localizedDescription
            log?.record("Explore: couldn't copy \(item.path): \(error.localizedDescription)")
        }
    }
}

extension FieldFormat {
    var label: String {
        switch self {
        case .folder: "Folder"
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .json: "JSON"
        case .text: "Text"
        case .other(let code): String(format: "Other (0x%04X)", code)
        }
    }
}

#Preview {
    ExploreView(devices: [FieldDevice.simulated {
        SimulatedTape("2026-220#02", type: .vintage, seconds: [3])
        Directory("mixdown") { File("side_a.wav", seconds: 10) }
    }], log: nil)
}

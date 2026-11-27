import Foundation
import Testing
@testable import FieldTapeKit

/// The session against the simulated OP-1, so every command is encoded, decoded and answered for real.
@Suite struct SimulatedMTPDeviceTests {
    private let track = Data((0..<1_000).map { UInt8($0 % 251) })

    /// tapes/2026-220#02/track_1.wav, tape.json, and an empty mixdown/.
    private func populated(faults: [SimulatedMTPDevice.Fault] = []) async -> (SimulatedMTPDevice, Handles) {
        let device = SimulatedMTPDevice(capacity: 10_000, faults: faults)
        let tapes = await device.addFolder("tapes")
        let tape = await device.addFolder("2026-220#02", in: tapes)
        let trackHandle = await device.addFile("track_1.wav", data: track, in: tape)
        let json = await device.addFile("tape.json", data: Data("{}".utf8), format: PTPObjectFormat.text, in: tape)
        let mixdown = await device.addFolder("mixdown")
        return (device, Handles(tapes: tapes, tape: tape, track: trackHandle, json: json, mixdown: mixdown))
    }

    private struct Handles {
        let tapes, tape, track, json, mixdown: UInt32
    }

    private func session(_ device: SimulatedMTPDevice) -> MTPSession {
        MTPSession(transport: device, timeout: .milliseconds(100), slowAfter: .milliseconds(100))
    }

    @Test func deviceInfoLooksLikeFirmware173() async throws {
        let info = try await session(SimulatedMTPDevice()).deviceInfo()
        #expect(info.manufacturer == "teenage engineering")
        #expect(info.model == "OP-1")
        #expect(info.deviceVersion == "1.7.3")
        #expect(info.vendorExtensionID == 6)
        #expect(info.operations.count == 21)
        for operation in [PTPOperation.getDeviceInfo, .getStorageIDs, .getStorageInfo, .getObjectHandles, .getObjectInfo,
                          .getObject, .getPartialObject, .deleteObject, .sendObjectInfo, .sendObject] {
            #expect(info.operations.contains(operation.rawValue), "1.7.3 lists every operation FieldTapeKit sends")
        }
        #expect(!info.operations.contains(0x1019) && !info.operations.contains(0x101A), "no MoveObject or CopyObject")
    }

    @Test func oneStorageWithFreeSpace() async throws {
        let (device, _) = await populated()
        let session = session(device)
        #expect(try await session.storageIDs() == [0x0001_0001])
        let storage = try await session.storageInfo(0x0001_0001)
        #expect(storage.maxCapacity == 10_000)
        #expect(storage.freeSpaceInBytes == 10_000 - 1_000 - 2)
        await #expect(throws: MTPError.refused(.getStorageInfo, responseCode: 0x2008)) {
            try await session.storageInfo(0x0002_0001)
        }
    }

    @Test func listsFolderByFolder() async throws {
        let (device, handles) = await populated()
        let session = session(device)
        #expect(try await session.objectHandles(parent: PTPContainer.rootParent) == [handles.tapes, handles.mixdown])
        #expect(try await session.objectHandles(parent: handles.tapes) == [handles.tape])
        #expect(try await session.objectHandles(parent: handles.tape) == [handles.track, handles.json])
        #expect(try await session.objectHandles(parent: handles.mixdown) == [])
        #expect(try await session.objectHandles(parent: 0).count == 5, "parent 0 means every object")
    }

    @Test func refusesABadParent() async throws {
        let (device, handles) = await populated()
        let session = session(device)
        await #expect(throws: MTPError.refused(.getObjectHandles, responseCode: 0x2009)) {
            try await session.objectHandles(parent: 999)
        }
        await #expect(throws: MTPError.refused(.getObjectHandles, responseCode: 0x201A)) {
            try await session.objectHandles(parent: handles.track)
        }
    }

    @Test func objectInfoForFilesAndFolders() async throws {
        let (device, handles) = await populated()
        let session = session(device)

        let file = try await session.objectInfo(handles.track)
        #expect(file.filename == "track_1.wav")
        #expect(file.compressedSize == 1_000)
        #expect(file.parent == handles.tape)
        #expect(file.format == PTPObjectFormat.wav)
        #expect(!file.isFolder)

        let folder = try await session.objectInfo(handles.tapes)
        #expect(folder.isFolder)
        #expect(folder.parent == 0, "root-level objects have parent 0")
        await #expect(throws: MTPError.refused(.getObjectInfo, responseCode: 0x2009)) { try await session.objectInfo(999) }
    }

    @Test func readsWholeAndInRanges() async throws {
        let (device, handles) = await populated()
        let session = session(device)
        #expect(try await session.object(handles.track) == track)
        #expect(try await session.partialObject(handles.track, offset: 100, maxLength: 50) == track[100..<150])
        #expect(try await session.partialObject(handles.track, offset: 990, maxLength: 50) == track[990..<1_000],
                "fewer bytes come back at the end of the file")
        #expect(try await session.partialObject(handles.track, offset: 2_000, maxLength: 50).isEmpty)
    }

    @Test func refusesSendsWithoutWhatTheyNeed() async {
        let session = session(SimulatedMTPDevice())
        // SendObjectInfo with no dataset, and SendObject with nothing announced.
        await #expect(throws: MTPError.refused(.sendObjectInfo, responseCode: 0x201D)) { try await session.send(.sendObjectInfo, [1]) }
        await #expect(throws: MTPError.refused(.sendObject, responseCode: 0x2015)) { try await session.send(.sendObject) }
    }

    /// `write.refused-name`: the OP-1 refuses a name a folder doesn't allow, with General Error.
    @Test func refusesANameATapeDoesntAllow() async throws {
        let simulator = SimulatedMTPDevice()
        let tapes = await simulator.addFolder("tapes")
        let tape = await simulator.addFolder("2026-312#01", in: tapes)
        let dataset = PTPObjectInfo.dataset(storageID: SimulatedMTPDevice.storageID, format: PTPObjectFormat.wav,
                                            size: 44, parent: tape, filename: "track_5.wav")
        await #expect(throws: MTPError.refused(.sendObjectInfo, responseCode: 0x2002)) {
            try await session(simulator).sendObjectInfo(storage: SimulatedMTPDevice.storageID, parent: tape, dataset: dataset)
        }
    }

    // MARK: Faults

    @Test func aRequestThatAnswersLateIsWaitedFor() async throws {
        let (device, handles) = await populated(faults: [.slowAnswer(request: 1, after: .milliseconds(150))])
        let session = MTPSession(transport: device, timeout: .milliseconds(400), slowAfter: .milliseconds(50))
        #expect(try await session.object(handles.track) == track)
        #expect(await session.isDisconnected == false)
    }

    @Test func aSilentDeviceIsDisconnected() async throws {
        let (device, handles) = await populated(faults: [.silent(fromRequest: 2)])
        let session = session(device)
        #expect(try await session.object(handles.json) == Data("{}".utf8))
        await #expect(throws: MTPError.lost(.getObject)) { try await session.object(handles.track) }
        #expect(await device.requestCount == 2, "the request, and no ping")
        await #expect(throws: MTPError.disconnected) { try await session.storageIDs() }
        #expect(await device.requestCount == 2)
    }

    @Test func aSessionNotOpenRefusalIsReportedAsIs() async {
        let device = SimulatedMTPDevice(faults: [.refuse(request: 1, responseCode: 0x2003)])
        await #expect(throws: MTPError.refused(.getStorageIDs, responseCode: 0x2003)) {
            try await session(device).storageIDs()
        }
        #expect(await device.requestCount == 1, "no OpenSession follows")
    }

    // MARK: Faults for the safety rules (ADR 0002, section 8)

    @Test func aCorruptedReadIsTheRightLengthAndHappensOnce() async throws {
        let (device, handles) = await populated(faults: [.corruptRead(name: "track_1.wav")])
        let session = session(device)
        let corrupted = try await session.object(handles.track)
        #expect(corrupted.count == track.count && corrupted != track)
        #expect(corrupted.dropLast() == track.dropLast())
        #expect(try await session.object(handles.track) == track, "the next read is right")
    }

    @Test func anUnplugMidWriteLeavesHalfTheFileAndFailsEverythingAfter() async throws {
        let (device, handles) = await populated(faults: [.unplug(during: .sendObject, name: "track_2.wav")])
        let session = session(device)
        let dataset = PTPObjectInfo.dataset(storageID: SimulatedMTPDevice.storageID, format: PTPObjectFormat.wav,
                                            size: UInt32(track.count), parent: handles.tape, filename: "track_2.wav")
        _ = try await session.sendObjectInfo(storage: SimulatedMTPDevice.storageID, parent: handles.tape, dataset: dataset)
        await #expect(throws: MTPError.lost(.sendObject)) { try await session.sendObject(track) }
        #expect(await device.stored("track_2.wav", in: "2026-220#02") == track.prefix(track.count / 2))
        #expect(await device.unpluggedAt == 2)
        #expect(await session.isDisconnected)
        await #expect(throws: MTPError.disconnected) { try await session.objectHandles(parent: handles.tape) }
        #expect(await device.sentOperations.count == 2, "a disconnected session sends nothing more")
    }

    @Test func anUnplugMidReadFailsTheRead() async throws {
        let (device, handles) = await populated(faults: [.unplug(during: .getObject, name: "track_1.wav")])
        let session = session(device)
        #expect(try await session.object(handles.json) == Data("{}".utf8), "another file reads")
        await #expect(throws: MTPError.lost(.getObject)) { try await session.object(handles.track) }
    }

    @Test func aStallComesBackEmptyAndNothingAnswersAfterIt() async throws {
        let (device, handles) = await populated(faults: [.stall(during: .getObject, name: "track_1.wav", after: .milliseconds(20))])
        let raw = PTPContainer.command(.getObject, transactionID: 1, params: [handles.track])
        let stalled = try await device.transact(command: raw, dataOut: nil)
        #expect(stalled.data.isEmpty && stalled.response.isEmpty)
        #expect(await device.stalledAt == 1)
        let session = MTPSession(transport: device, timeout: .milliseconds(100), slowAfter: .milliseconds(50))
        await #expect(throws: MTPError.lost(.getStorageIDs)) { try await session.storageIDs() }
        await device.leaveAndReenterMTPMode()
        #expect(await device.stalledAt == nil, "leaving MTP mode ends it")
    }

    @Test func transfersTakeAsLongAsTheirSpeedSays() async throws {
        let (device, handles) = await populated(faults: [.transfers(readingAt: 10_000, writingAt: 5_000)])
        let session = MTPSession(transport: device, timeout: .seconds(5), slowAfter: .seconds(5))
        let clock = ContinuousClock()
        let read = try await clock.measure { _ = try await session.object(handles.track) }
        #expect(read >= .milliseconds(100), "1,000 bytes at 10,000 bytes a second")
        let listing = try await clock.measure { _ = try await session.objectHandles(parent: handles.tape) }
        // Loose, since the tests run in parallel: under load in the iOS simulator, 100 ms wasn't always enough.
        #expect(listing < .milliseconds(500), "only data phases are slowed")
        let dataset = PTPObjectInfo.dataset(storageID: SimulatedMTPDevice.storageID, format: PTPObjectFormat.wav,
                                            size: UInt32(track.count), parent: handles.tape, filename: "track_2.wav")
        _ = try await session.sendObjectInfo(storage: SimulatedMTPDevice.storageID, parent: handles.tape, dataset: dataset)
        let write = try await clock.measure { try await session.sendObject(track) }
        #expect(write >= .milliseconds(200), "1,000 bytes at 5,000 bytes a second")
    }

    @Test func recordsEveryOperationSent() async throws {
        let (device, handles) = await populated()
        let session = session(device)
        _ = try await session.deviceInfo()
        _ = try await session.objectInfo(handles.track)
        _ = try? await session.send(.getObject, [0xDEAD])
        #expect(await device.sentOperations == [PTPOperation.getDeviceInfo, .getObjectInfo, .getObject].map(\.rawValue))
    }
}

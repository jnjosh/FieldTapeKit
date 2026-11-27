import Foundation
@preconcurrency import ImageCaptureCore
import os

extension FieldDevice {
    /// Connect and disconnect events for every OP-1 in MTP mode.
    ///
    /// Each iteration starts with a `.connected` event for every OP-1 already attached. Watching starts when
    /// something iterates and stops when the last iterating task is cancelled. Several listeners share one watch.
    ///
    /// On iOS and iPadOS, OP-1s are found only through FieldTapeDriver, FieldTapeKit's USB driver, which the app embeds
    /// and the person turns on in Settings. It runs on iPads with an M-series chip. With no driver, or with it off,
    /// nothing is found, and nothing says why. On macOS, OP-1s are found with ImageCaptureCore.
    ///
    /// An OP-1 that's found but can't be opened, such as when another app holds it, is a `.couldNotOpen` event
    /// with `.deviceRefused` and the system's error as `underlying`, and watching goes on.
    ///
    /// - Throws: `FieldError` with `.notAuthorized` if the system denies access to connected devices. Neither
    ///   FieldTapeDriver nor ImageCaptureCore on macOS asks for it today. The iOS simulator has no USB devices, so
    ///   there it never yields anything.
    public static var connections: some AsyncSequence<ConnectionEvent, any Error> {
        ConnectionHub.stream { DeviceMonitor.shared.hub }
    }
}

/// Finds OP-1s and turns them into `FieldDevice`s: through FieldTapeDriver on iOS and iPadOS (`DriverMonitor`), and
/// with ImageCaptureCore on macOS, as carried over from the probe's device lifecycle.
@MainActor
final class DeviceMonitor: NSObject {
    static let shared = DeviceMonitor()

    let hub = ConnectionHub()
    private lazy var driver = DriverMonitor(hub: hub)
    private let log = Logger(subsystem: "com.jnjosh.FieldTapeKit", category: "connections")
    private lazy var browser: ICDeviceBrowser = {
        let browser = ICDeviceBrowser()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        )!
        return browser
    }()
    private var isAuthorizing = false
    private var isAuthorized = false

    /// OP-1s whose session or catalog isn't ready yet.
    private var opening: Set<ObjectIdentifier> = []
    /// What ImageCaptureCore reported about each OP-1 in `opening`, for its session once there is one.
    private var openingNotes: [ObjectIdentifier: [String]] = [:]
    private var connected: [ObjectIdentifier: (transport: ImageCaptureTransport, device: FieldDevice)] = [:]

    /// The probe always saw the catalog about 0.4 s after the session opened, and never needed this.
    private static let catalogFallback: Duration = .seconds(10)
    /// The probe's fallback for an authorization callback that never arrives.
    private static let authorizationFallback: Duration = .seconds(15)

    override private init() {
        super.init()
        hub.onWatchingChanged = { [unowned self] watching in watching ? start() : stop() }
    }

    // MARK: Watching

    private func start() {
        #if targetEnvironment(simulator)
        // The iOS 27.2 simulator's ICDeviceBrowser has no authorization method and crashes (PROBE-NOTES.md).
        log.info("The simulator has no USB devices")
        #elseif os(iOS)
        // FieldTapeDriver is the only transport on iOS and iPadOS (ADR 0004's change log, 2026-11-26), so there's no
        // ImageCaptureCore browsing and no authorization to ask for. `authorize()` stays for when it's used again.
        driver.start()
        #else
        browser.start()
        #endif
    }

    private func stop() {
        #if os(iOS) && !targetEnvironment(simulator)
        driver.stop()
        #endif
        guard browser.isBrowsing else { return }
        browser.stop()
    }

    #if os(iOS) && !targetEnvironment(simulator)
    private func authorize() {
        guard !isAuthorizing else { return }
        isAuthorizing = true
        browser.requestContentsAuthorization { contents in
            Task { @MainActor in
                self.log.info("Contents authorization: \(contents.rawValue, privacy: .public)")
                self.browser.requestControlAuthorization { control in
                    Task { @MainActor in self.authorized(control) }
                }
            }
        }
        Task {
            try? await Task.sleep(for: Self.authorizationFallback)
            guard isAuthorizing else { return }
            log.info("No authorization callback, browsing anyway")
            authorized(nil)
        }
    }

    private func authorized(_ control: ICAuthorizationStatus?) {
        guard isAuthorizing else { return }
        isAuthorizing = false
        if let control {
            log.info("Control authorization: \(control.rawValue, privacy: .public)")
        }
        if control == .denied || control == .restricted {
            hub.fail(FieldError(.notAuthorized))
            return
        }
        isAuthorized = true
        if hub.isWatching { browser.start() }
    }
    #endif

    // MARK: Device lifecycle

    /// USB vendor 0x2367 and MTP product 0x0102, or the name (`device.identity`).
    private static func isOP1(_ device: ICDevice) -> Bool {
        let op1 = USBIdentity.op1
        return (Int(device.usbVendorID) == op1.vendorID && Int(device.usbProductID) == op1.productID) || device.name == op1.name
    }

    fileprivate func added(_ device: ICDevice) {
        guard Self.isOP1(device), let camera = device as? ICCameraDevice else { return }
        let key = ObjectIdentifier(camera)
        guard !opening.contains(key), connected[key] == nil else { return }
        log.info("Found \(camera.name ?? "OP-1", privacy: .public), opening a session")
        opening.insert(key)
        openingNotes[key] = []
        camera.delegate = self
        camera.requestOpenSession()
    }

    fileprivate func sessionOpened(_ camera: ICCameraDevice, error: (any Error)?) {
        let key = ObjectIdentifier(camera)
        guard opening.contains(key) else { return }
        if let error {
            log.error("Session failed: \(String(describing: error), privacy: .public)")
            opening.remove(key)
            openingNotes[key] = nil
            hub.couldNotOpen(FieldError(.deviceRefused, underlying: error))
            return
        }
        Task {
            try? await Task.sleep(for: Self.catalogFallback)
            guard opening.contains(key) else { return }
            log.info("No catalog, connecting anyway")
            await connect(camera)
        }
    }

    /// The probe always waited for this before sending PTP.
    fileprivate func catalogReady(_ camera: ICCameraDevice) {
        noted("catalog ready: \(camera.mediaFiles?.count ?? 0) media files, \(camera.contents?.count ?? 0) top-level items",
              on: ObjectIdentifier(camera))
        Task { await connect(camera) }
    }

    private func connect(_ camera: ICCameraDevice) async {
        let key = ObjectIdentifier(camera)
        guard opening.remove(key) != nil else { return }
        defer { openingNotes[key] = nil }
        let usb = USBIdentity(vendorID: Int(camera.usbVendorID), productID: Int(camera.usbProductID), name: camera.name)
        let transport = ImageCaptureTransport(camera: camera, usb: usb)
        do {
            let device = try await FieldDevice.connect(over: transport)
            log.info("Connected: firmware \(device.info.firmware, privacy: .public)")
            // Takes the notes before each hop, so one that arrives meanwhile is logged after them, in order.
            while let notes = openingNotes[key], !notes.isEmpty {
                openingNotes[key] = []
                for note in notes { await device.session.hostNote(note) }
            }
            connected[key] = (transport, device)
            hub.connected(device)
        } catch {
            log.error("Couldn't read the OP-1's info: \(String(describing: error), privacy: .public)")
            hub.couldNotOpen(FieldError.wrapping(error) as? FieldError ?? FieldError(.deviceRefused, underlying: error))
        }
    }

    fileprivate func removed(_ device: ICDevice) {
        let key = ObjectIdentifier(device)
        opening.remove(key)
        openingNotes[key] = nil
        guard let (transport, fieldDevice) = connected.removeValue(forKey: key) else { return }
        log.info("Disconnected")
        transport.markRemoved()
        Task { await fieldDevice.markRemoved() }
        hub.disconnected(fieldDevice.id)
    }

    /// Logs something ImageCaptureCore reported by itself with the OP-1's MTP requests, as it shares their connection.
    fileprivate func noted(_ note: String, on key: ObjectIdentifier) {
        if let device = connected[key]?.device {
            Task { await device.session.hostNote(note) }
        } else {
            // Before the session, or while it's being made. Anything after the OP-1 is gone is dropped.
            openingNotes[key]?.append(note)
        }
    }
}

// ImageCaptureCore calls these on the main thread, but nothing guarantees it, so each hops to the main actor.

extension DeviceMonitor: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in added(device) }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in removed(device) }
    }
}

extension DeviceMonitor: ICCameraDeviceDelegate {
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        guard let camera = device as? ICCameraDevice else { return }
        Task { @MainActor in sessionOpened(camera, error: error) }
    }

    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        Task { @MainActor in catalogReady(device) }
    }

    nonisolated func didRemove(_ device: ICDevice) {
        Task { @MainActor in removed(device) }
    }

    // What ImageCaptureCore does by itself. Only counts, handles and sizes are logged, never names.

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        note("session closed" + Self.described(error), on: device)
    }

    nonisolated func device(_ device: ICDevice, didEncounterError error: (any Error)?) {
        note("device error" + Self.described(error), on: device)
    }

    nonisolated func device(_ device: ICDevice, didReceiveStatusInformation status: [ICDeviceStatus: Any]) {
        note("status with \(status.count) entries", on: device)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        note("items added: " + Self.described(items), on: camera)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        note("items removed: " + Self.described(items), on: camera)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {
        note("thumbnail for " + Self.described([item]) + Self.described(error), on: camera)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {
        note("metadata for " + Self.described([item]) + Self.described(error), on: camera)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {
        note("items renamed: " + Self.described(items), on: camera)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        note(PTPContainer.eventDescription(eventData), on: camera)
    }

    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        note("capabilities changed: \(camera.capabilities.count) now", on: camera)
    }

    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        note("access restriction removed", on: device)
    }

    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        note("access restricted", on: device)
    }

    private nonisolated func note(_ note: String, on device: ICDevice) {
        let key = ObjectIdentifier(device)
        Task { @MainActor in noted(note, on: key) }
    }

    private nonisolated static func described(_ error: (any Error)?) -> String {
        guard let error = error as NSError? else { return "" }
        return ", error \(error.domain) \(error.code)"
    }

    private nonisolated static func described(_ items: [ICCameraItem]) -> String {
        let shown = items.prefix(5).map { item in
            String(format: "0x%X", item.ptpObjectHandle) + ((item as? ICCameraFile).map { " (\($0.fileSize) bytes)" } ?? "")
        }
        return "\(items.count)" + (shown.isEmpty ? "" : ", " + shown.joined(separator: " ")) + (items.count > 5 ? " …" : "")
    }
}

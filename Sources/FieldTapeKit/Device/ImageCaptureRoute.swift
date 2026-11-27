import Foundation
@preconcurrency import ImageCaptureCore
import os

/// The route to OP-1s through ImageCaptureCore, carried over from the probe's device lifecycle (ADR 0001). It's
/// `FieldDevice.connections`'s route on macOS. On iOS and iPadOS it's built but not the default, since FieldTapeDriver
/// is (ADR 0004's change log, 2026-11-26), and FieldCheck can choose it (docs/plans/mtp-routes.md, step 6).
///
/// For each OP-1 it finds, it opens ImageCaptureCore's session and waits for the catalog, as the probe always did
/// before sending PTP, then reports `found`. What ImageCaptureCore reports by itself on that connection becomes `note`
/// events, and those from before `found` are kept and reported just after it, in order.
///
/// On iOS it asks for ImageCaptureCore's contents and control authorization before browsing, which shows the camera
/// prompt. A denial is `failed` with `.notAuthorized`. In the iOS simulator it finds nothing, since its device browser
/// crashes there (PROBE-NOTES.md).
@MainActor
final class ImageCaptureRoute: NSObject, MTPRoute {
    private let log = Logger(subsystem: "com.jnjosh.FieldTapeKit", category: "connections")
    private lazy var browser: ICDeviceBrowser = {
        let browser = ICDeviceBrowser()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        )!
        return browser
    }()
    private var report: (@MainActor (RouteEvent) -> Void)?
    private var isAuthorizing = false
    private var isAuthorized = false

    /// OP-1s whose session or catalog isn't ready yet, with what ImageCaptureCore reported about each meanwhile.
    private var opening: [ObjectIdentifier: [String]] = [:]
    private var transports: [ObjectIdentifier: ImageCaptureTransport] = [:]

    /// The probe always saw the catalog about 0.4 s after the session opened, and never needed this.
    private static let catalogFallback: Duration = .seconds(10)
    /// The probe's fallback for an authorization callback that never arrives.
    private static let authorizationFallback: Duration = .seconds(15)

    // MARK: Watching

    func start(_ report: @escaping @MainActor (RouteEvent) -> Void) {
        self.report = report
        #if targetEnvironment(simulator)
        // The iOS 27.2 simulator's ICDeviceBrowser has no authorization method and crashes (PROBE-NOTES.md).
        log.info("The simulator has no USB devices")
        #elseif os(iOS)
        if isAuthorized { browser.start() } else { authorize() }
        #else
        browser.start()
        #endif
    }

    /// Stops browsing. OP-1s already found stay connected.
    func stop() {
        report = nil
        #if !targetEnvironment(simulator)
        guard browser.isBrowsing else { return }
        browser.stop()
        #endif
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
            report?(.failed(FieldError(.notAuthorized)))
            return
        }
        isAuthorized = true
        if report != nil { browser.start() }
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
        guard opening[key] == nil, transports[key] == nil else { return }
        log.info("Found \(camera.name ?? "OP-1", privacy: .public), opening a session")
        opening[key] = []
        camera.delegate = self
        camera.requestOpenSession()
    }

    fileprivate func sessionOpened(_ camera: ICCameraDevice, error: (any Error)?) {
        let key = ObjectIdentifier(camera)
        guard opening[key] != nil else { return }
        if let error {
            log.error("Session failed: \(String(describing: error), privacy: .public)")
            opening[key] = nil
            report?(.couldNotOpen(FieldError(.deviceRefused, underlying: error)))
            return
        }
        Task {
            try? await Task.sleep(for: Self.catalogFallback)
            guard opening[key] != nil else { return }
            log.info("No catalog, connecting anyway")
            ready(camera)
        }
    }

    /// The probe always waited for this before sending PTP.
    fileprivate func catalogReady(_ camera: ICCameraDevice) {
        noted("catalog ready: \(camera.mediaFiles?.count ?? 0) media files, \(camera.contents?.count ?? 0) top-level items",
              on: ObjectIdentifier(camera))
        ready(camera)
    }

    /// Hands the OP-1 to the monitor, with what ImageCaptureCore said about it so far.
    private func ready(_ camera: ICCameraDevice) {
        let key = ObjectIdentifier(camera)
        guard let notes = opening.removeValue(forKey: key) else { return }
        let usb = USBIdentity(vendorID: Int(camera.usbVendorID), productID: Int(camera.usbProductID), name: camera.name)
        let transport = ImageCaptureTransport(camera: camera, usb: usb)
        transports[key] = transport
        report?(.found(RouteKey(key), transport))
        for note in notes { report?(.note(RouteKey(key), note)) }
    }

    fileprivate func removed(_ device: ICDevice) {
        let key = ObjectIdentifier(device)
        opening[key] = nil
        guard let transport = transports.removeValue(forKey: key) else { return }
        transport.markRemoved()
        report?(.removed(RouteKey(key)))
    }

    /// Something ImageCaptureCore reported by itself with the OP-1's MTP requests, as it shares their connection.
    fileprivate func noted(_ note: String, on key: ObjectIdentifier) {
        if transports[key] != nil {
            report?(.note(RouteKey(key), note))
        } else {
            // Before the session, or while it's being made. Anything after the OP-1 is gone is dropped.
            opening[key]?.append(note)
        }
    }
}

// ImageCaptureCore calls these on the main thread, but nothing guarantees it, so each hops to the main actor.

extension ImageCaptureRoute: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in added(device) }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in removed(device) }
    }
}

extension ImageCaptureRoute: ICCameraDeviceDelegate {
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

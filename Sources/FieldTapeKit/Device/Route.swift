import Foundation

extension FieldDevice {
    /// A way to reach OP-1s: FieldTapeDriver or ImageCaptureCore.
    ///
    /// ``FieldDevice/connections`` uses each platform's own, ``platform``. To use another, pass it to
    /// ``FieldDevice/connections(through:)``, and a connected device says which it came through in
    /// ``FieldDevice/route``. <doc:ChoosingARoute> says when to choose which.
    ///
    /// Routes are values, compared with `==`, and more may be added later, so don't assume these are all of them.
    public struct Route: Sendable, Hashable, CustomStringConvertible {
        enum Kind: Sendable, Hashable {
            case fieldTapeDriver
            case imageCaptureCore
            case simulated
            case other
        }

        let kind: Kind
        /// What a simulated route's OP-1 holds, when FieldCheck chose it. It doesn't count in comparisons.
        let contents: SimulatedContents?

        private init(_ kind: Kind, contents: SimulatedContents? = nil) {
            self.kind = kind
            self.contents = contents
        }

        /// FieldTapeKit's USB driver, FieldTapeDriver, which the app embeds and the person turns on in Settings. It
        /// runs only on iPads with an M-series chip. The default on iOS and iPadOS.
        public static let fieldTapeDriver = Route(.fieldTapeDriver)

        /// ImageCaptureCore's raw PTP passthrough, with no driver. It works on any iPhone, iPad or Mac, but a large
        /// read through it can stall, about one in three on an iPad, and then the OP-1 has to leave MTP mode and enter
        /// it again. On iOS and iPadOS it asks for camera access, so the app needs `NSCameraUsageDescription`. The
        /// default on macOS.
        public static let imageCaptureCore = Route(.imageCaptureCore)

        /// The route ``FieldDevice/connections`` uses here: ``fieldTapeDriver`` on iOS and iPadOS, and
        /// ``imageCaptureCore`` on macOS. In the iOS simulator, it's a simulated OP-1.
        public static var platform: Route {
            #if targetEnvironment(simulator)
            Route(.simulated)
            #elseif os(iOS)
            .fieldTapeDriver
            #else
            .imageCaptureCore
            #endif
        }

        /// One simulated 1.7.3 OP-1, as ``FieldDevice/simulated(_:)`` makes it with these contents. Package-only for
        /// now: a public one is in docs/FUTURE.md.
        package static func simulated(_ contents: SimulatedContents = SimulatedContents()) -> Route {
            Route(.simulated, contents: contents)
        }

        /// Its name: "FieldTapeDriver", "ImageCaptureCore", "the simulated OP-1", or "another transport".
        public var description: String {
            switch kind {
            case .fieldTapeDriver: TransportKind.fieldTapeDriver.rawValue
            case .imageCaptureCore: TransportKind.imageCaptureCore.rawValue
            case .simulated: TransportKind.simulated.rawValue
            case .other: TransportKind.other.rawValue
            }
        }

        /// The route a connection through this kind of transport came through.
        init(transport: TransportKind) {
            let kind: Kind = switch transport {
            case .fieldTapeDriver: .fieldTapeDriver
            case .imageCaptureCore: .imageCaptureCore
            case .simulated: .simulated
            case .other: .other
            }
            self.init(kind)
        }

        /// Whether both are the same route. A simulated route's contents don't count.
        public static func == (a: Route, b: Route) -> Bool { a.kind == b.kind }

        /// Hashes the route, without a simulated route's contents.
        public func hash(into hasher: inout Hasher) { hasher.combine(kind) }

        @MainActor
        func make() -> any MTPRoute {
            switch kind {
            case .fieldTapeDriver:
                return DriverRoute()
            case .imageCaptureCore:
                return ImageCaptureRoute()
            case .simulated, .other:
                let route = SimulatedRoute()
                let added = (contents ?? SimulatedContents()).nodes
                let device = SimulatedMTPDevice(contents: SimulatedNode.merge(added, into: SimulatedNode.layout173, path: []))
                Task { await route.plugIn(device) }
                return route
            }
        }
    }

    /// The route this connection came through, such as ``Route/fieldTapeDriver``. A device from
    /// ``FieldDevice/simulated(_:)`` came through a simulated one.
    public nonisolated var route: Route { Route(transport: transport) }
}

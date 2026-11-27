/// The MTP operations FieldTapeKit sends. Nothing outside this list can be sent: it's ADR 0002, safety rule 7.
package enum PTPOperation: UInt16, Sendable, CaseIterable {
    // The session. Only `DriverTransport` sends it, since ImageCaptureCore opens its own (Change Log, 2026-11-26).
    case openSession = 0x1002

    // Reads
    case getDeviceInfo = 0x1001
    case getStorageIDs = 0x1004
    case getStorageInfo = 0x1005
    case getObjectHandles = 0x1007
    case getObjectInfo = 0x1008
    case getObject = 0x1009
    case getPartialObject = 0x101B
    /// MTP's two reads that libmtp sends before each GetObject, which `DriverTransport` asks for (Change Log,
    /// 2026-11-26).
    case getObjectPropsSupported = 0x9801
    case getObjectPropValue = 0x9803

    // Writes
    case deleteObject = 0x100B
    case sendObjectInfo = 0x100C
    case sendObject = 0x100D
}

package enum PTPResponseCode {
    package static let ok: UInt16 = 0x2001
    /// OpenSession's answer when a session is already open, which is used as it is.
    static let sessionAlreadyOpen: UInt16 = 0x201E
    /// What the OP-1 answers when a folder doesn't allow a name.
    package static let generalError: UInt16 = 0x2002
    static let storeFull: UInt16 = 0x200C
}

enum PTPContainerType {
    static let command: UInt16 = 1
    static let data: UInt16 = 2
    static let response: UInt16 = 3
    static let event: UInt16 = 4
}

package enum PTPObjectFormat {
    package static let association: UInt16 = 0x3001
    /// What the OP-1 reports for `readme.txt` and other plain files.
    package static let undefined: UInt16 = 0x3000
    package static let text: UInt16 = 0x3004
    package static let wav: UInt16 = 0x3008
}

package enum PTPAssociationType {
    package static let genericFolder: UInt16 = 0x0001
}

enum PTPError: Error, Equatable, CustomStringConvertible {
    case truncated(offset: Int)

    var description: String {
        switch self {
        case .truncated(let offset): "dataset truncated at byte \(offset)"
        }
    }
}

/// MTP object properties FieldTapeKit asks for.
package enum PTPObjectProperty {
    package static let objectSize: UInt32 = 0xDC04
}

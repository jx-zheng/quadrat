import Foundation

/// Display names for `CoreSimulator/Devices/<UUID>` only.
///
/// A simulator device directory is a UUID, so the general opaque-name rule folds it.
/// The device's own `device.plist` has a `name` key (`iPhone 16 Pro`). One small read
/// per device, after the scan's peak sample. A missing or unreadable plist leaves
/// the UUID folded. Other hash and UUID directories are unchanged.
public enum SimulatorDeviceNames {
    public static func readName(from data: Data) -> String? {
        guard !data.isEmpty,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any],
              let name = dict["name"] as? String else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.utf8.count > 80 { return nil }
        if OpaqueName.isHashOrUUID(trimmed) { return nil }
        return trimmed
    }

    public static func apply(store: inout NodeStore, rootPath: String) {
        guard store.rootID != 0 else { return }
        var devices: [UInt32] = []
        collect(store.rootID, store: store, into: &devices)
        for folder in devices {
            store.forEachChild(folder) { device in
                label(device, store: &store, rootPath: rootPath)
            }
        }
    }

    private static func collect(_ id: UInt32, store: NodeStore, into devices: inout [UInt32]) {
        let parent = store.parent[Int(id)]
        if store.name(of: id) == "Devices", parent != 0, store.name(of: parent) == "CoreSimulator" {
            devices.append(id)
        }
        store.forEachChild(id) { child in
            collect(child, store: store, into: &devices)
        }
    }

    private static func label(_ id: UInt32, store: inout NodeStore, rootPath: String) {
        guard store.isDirectory(id) else { return }
        let uuid = store.name(of: id)
        guard OpaqueName.isHashOrUUID(uuid), store.flags(id).contains(.opaqueName) else { return }
        let path = store.path(of: id, displayRoot: rootPath) + "/device.plist"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let name = readName(from: data) else { return }
        store.setDisplayName(id, name)
    }
}

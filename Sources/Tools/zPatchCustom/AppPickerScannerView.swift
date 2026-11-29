import SwiftUI
import Darwin
import AirliftFFI

private struct ScannedAppItem: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let containerPath: String
}

private enum InstalledAppScanner {
    private static let fm = FileManager.default
    private static let primaryRoot = "/var/mobile/Containers/Data/Application"
    private static let fallbackRoot = "/private/var/mobile/Containers/Data/Application"

    private static func readableName(fromBundleID bid: String, plistName: String?, cachedName: String?) -> String {
        if let p = plistName?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            return p
        }
        if let c = cachedName?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty, c != bid {
            return c
        }
        let parts = bid.split(separator: ".").map(String.init)
        if let last = parts.last, !last.isEmpty {
            let genericLast = ["app", "ios", "mobile", "client", "official", "free", "pro", "plus"]
            if genericLast.contains(last.lowercased()), parts.count >= 2 {
                return parts[parts.count - 2].capitalized
            }
            return last.capitalized
        }
        return bid
    }

    static func quickCachedApps() -> [ScannedAppItem] {
        var result: [String: ScannedAppItem] = [:]
        let store = zPatchStore.shared
        store.ensureLoaded()

        for patch in store.patches {
            let bid = zPatchItem.normalizedBundleID(patch.bundleID)
            guard !bid.isEmpty else { continue }
            let key = bid.lowercased()
            let name = readableName(
                fromBundleID: bid,
                plistName: nil,
                cachedName: store.cachedAppName(for: bid)
            )
            let container = CSStoreEngine.normalizeVarPath(patch.cachedDestinationPath ?? "")
            result[key] = ScannedAppItem(
                id: key,
                name: name,
                bundleID: bid,
                containerPath: container
            )
        }

        return result.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func scanApps() -> [ScannedAppItem] {
        var mapByKey: [String: ScannedAppItem] = [:]
        let store = zPatchStore.shared
        store.ensureLoaded()

        for cached in quickCachedApps() {
            mapByKey[cached.id] = cached
        }

        let activeRoot: String
        if fm.fileExists(atPath: primaryRoot) {
            activeRoot = primaryRoot
        } else {
            activeRoot = fallbackRoot
        }

        _ = grantReadFast(at: activeRoot)

        var dirPaths: [String] = []
        if let names = try? fm.contentsOfDirectory(atPath: activeRoot), !names.isEmpty {
            dirPaths = names.map { (activeRoot as NSString).appendingPathComponent($0) }
        } else {
            dirPaths = fsHandlers.getDirPaths(activeRoot, forceRefresh: false)
        }

        var seenUUIDs = Set<String>()

        for rawDir in dirPaths {
            let stdDir = CSStoreEngine.normalizeVarPath((rawDir as NSString).standardizingPath)
            let uuid = (stdDir as NSString).lastPathComponent.uppercased()
            guard UUID(uuidString: uuid) != nil, !seenUUIDs.contains(uuid) else { continue }
            seenUUIDs.insert(uuid)

            var detectedBid: String?

            if let xattrBid = getBIDFromXattr(URL(fileURLWithPath: stdDir)) {
                let cleaned = zPatchItem.normalizedBundleID(xattrBid)
                if !cleaned.isEmpty {
                    detectedBid = cleaned
                }
            }

            if detectedBid == nil {
                let metaPath = (stdDir as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                if let data = try? readDataFast(at: metaPath),
                   let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                   let mcmBid = plist["MCMMetadataIdentifier"] as? String {
                    let cleaned = zPatchItem.normalizedBundleID(mcmBid)
                    if !cleaned.isEmpty {
                        detectedBid = cleaned
                    }
                }
            }

            let finalBid = detectedBid ?? uuid
            var plistAppName: String?

            if let bid = detectedBid {
                let prefsPath = (stdDir as NSString).appendingPathComponent("Library/Preferences/\(bid).plist")
                if let pData = try? readDataFast(at: prefsPath),
                   let pDict = try? PropertyListSerialization.propertyList(from: pData, options: [], format: nil) as? [String: Any] {
                    for key in ["CFBundleDisplayName", "CFBundleName", "AppName", "DisplayName"] {
                        if let val = pDict[key] as? String,
                           !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            plistAppName = val
                            break
                        }
                    }
                }
            }

            let finalName = readableName(
                fromBundleID: finalBid,
                plistName: plistAppName,
                cachedName: store.cachedAppName(for: finalBid)
            )

            let key = finalBid.lowercased()
            if let existing = mapByKey[key] {
                let bestName = (plistAppName != nil) ? finalName : existing.name
                let bestContainer = existing.containerPath.isEmpty ? stdDir : existing.containerPath
                mapByKey[key] = ScannedAppItem(
                    id: existing.id,
                    name: bestName,
                    bundleID: existing.bundleID,
                    containerPath: bestContainer
                )
            } else {
                mapByKey[key] = ScannedAppItem(
                    id: key,
                    name: finalName,
                    bundleID: finalBid,
                    containerPath: stdDir
                )
            }
        }

        return mapByKey.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    @discardableResult
    private static func grantReadFast(at path: String) -> Bool {
        let std = (path as NSString).standardizingPath
        if fm.isReadableFile(atPath: std) {
            return true
        }
        let res = wq.grantAccess(path: std, requireWrite: false, allowFsgetpathFallback: true)
        if res.0 || fm.isReadableFile(atPath: std) {
            return true
        }
        let (fd, _) = NativeWorseQuery.shared.grantViaFsgetpath(
            targetFile: std,
            requireWrite: false,
            allowRecursiveWq: false
        )
        if fd >= 0 {
            Darwin.close(Int32(truncatingIfNeeded: fd))
            return true
        }
        return false
    }

    private static func readDataFast(at path: String) throws -> Data {
        if !fm.isReadableFile(atPath: path) {
            _ = grantReadFast(at: path)
        }
        let fd = Darwin.open(path, O_RDONLY)
        if fd >= 0 {
            defer { Darwin.close(Int32(truncatingIfNeeded: fd)) }
            var st = stat()
            if fstat(fd, &st) == 0, st.st_size >= 0 {
                let total = Int(st.st_size)
                if total == 0 { return Data() }
                var buf = [UInt8](repeating: 0, count: total)
                var off = 0
                while off < total {
                    let n = buf.withUnsafeMutableBytes { raw -> Int in
                        guard let base = raw.baseAddress else { return -1 }
                        return Darwin.read(fd, base.advanced(by: off), total - off)
                    }
                    if n > 0 { off += n }
                    else if n == 0 { break }
                    else if errno == EINTR { continue }
                    else { break }
                }
                if off == total { return Data(buf) }
            }
        }
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }
}

struct AppPickerScannerView: View {
    @Binding var bundleID: String
    @Binding var relativeDestPath: String
    @Binding var sourcePath: String
    var onSavePatch: (() -> Void)? = nil
    var onSelectBundleID: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var apps: [ScannedAppItem] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false

    init(
        bundleID: Binding<String> = .constant(""),
        relativeDestPath: Binding<String> = .constant(""),
        sourcePath: Binding<String> = .constant(""),
        onSavePatch: (() -> Void)? = nil,
        onSelectBundleID: ((String) -> Void)? = nil
    ) {
        self._bundleID = bundleID
        self._relativeDestPath = relativeDestPath
        self._sourcePath = sourcePath
        self.onSavePatch = onSavePatch
        self.onSelectBundleID = onSelectBundleID
    }

    init(
        selectedBundleID: Binding<String>,
        relativeDestPath: Binding<String> = .constant(""),
        sourcePath: Binding<String> = .constant(""),
        onSavePatch: (() -> Void)? = nil,
        onSelectBundleID: ((String) -> Void)? = nil
    ) {
        self._bundleID = selectedBundleID
        self._relativeDestPath = relativeDestPath
        self._sourcePath = sourcePath
        self.onSavePatch = onSavePatch
        self.onSelectBundleID = onSelectBundleID
    }

    private var filteredApps: [ScannedAppItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter {
            $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading && apps.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Đang quét /var/mobile/Containers/Data/Application...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if filteredApps.isEmpty {
                    Text("Không tìm thấy app nào trong /var/mobile/Containers/Data/Application")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredApps) { app in
                        let isSelected = bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
                        Button {
                            bundleID = app.bundleID
                            if UUID(uuidString: app.bundleID) == nil, !app.containerPath.isEmpty {
                                zPatchStore.shared.registerContainer(bundleID: app.bundleID, containerPath: app.containerPath)
                                zPatchStore.shared.registerAppMeta(bundleID: app.bundleID, appName: app.name, icon: nil)
                            }
                            onSelectBundleID?(app.bundleID)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(app.bundleID)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                        .fontWeight(.semibold)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Tìm tên app hoặc Bundle ID")
            .navigationTitle("Chọn app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Đóng") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        reloadApps()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if apps.isEmpty {
                    apps = InstalledAppScanner.quickCachedApps()
                    reloadApps()
                }
            }
        }
    }

    private func reloadApps() {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = InstalledAppScanner.scanApps()
            DispatchQueue.main.async {
                self.apps = found
                self.isLoading = false
            }
        }
    }
}

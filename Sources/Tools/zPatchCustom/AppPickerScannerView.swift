import SwiftUI
import Darwin
import AirliftFFI

private struct ScannedAppItem: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let containerPath: String?
}

private enum InstalledAppScanner {
    private static let fm = FileManager.default

    static func scanApps() -> [ScannedAppItem] {
        var mapByBid: [String: ScannedAppItem] = [:]

        func upsert(name: String?, bundleID: String?, containerPath: String?) {
            let cleanBid = zPatchItem.normalizedBundleID(bundleID ?? "")
            guard !cleanBid.isEmpty else { return }

            let trimmedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedName.isEmpty ? cleanBid : trimmedName
            let normContainer = containerPath.flatMap { path -> String? in
                let t = path.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : CSStoreEngine.normalizeVarPath(t)
            }

            let key = cleanBid.lowercased()
            if let existing = mapByBid[key] {
                let bestName = (existing.name == existing.bundleID && displayName != cleanBid)
                    ? displayName
                    : existing.name
                let bestContainer = existing.containerPath ?? normContainer
                mapByBid[key] = ScannedAppItem(
                    id: existing.id,
                    name: bestName,
                    bundleID: existing.bundleID,
                    containerPath: bestContainer
                )
            } else {
                mapByBid[key] = ScannedAppItem(
                    id: cleanBid,
                    name: displayName,
                    bundleID: cleanBid,
                    containerPath: normContainer
                )
            }
        }

        // 1. Từ CSStoreEngine records
        for rec in CSStoreEngine.shared.allAppRecords() {
            let mirror = Mirror(reflecting: rec)
            var foundName: String?
            for child in mirror.children {
                guard let label = child.label?.lowercased() else { continue }
                if ["displayname", "appname", "name", "localizedname", "bundledisplayname", "title"].contains(label),
                   let str = child.value as? String, !str.isEmpty {
                    foundName = str
                    break
                }
            }
            upsert(
                name: foundName,
                bundleID: rec.bundleID,
                containerPath: rec.dataContainerPath.isEmpty ? nil : rec.dataContainerPath
            )
        }

        // 2. Từ các patch đã lưu / cache container
        for patch in zPatchStore.shared.patches {
            upsert(
                name: nil,
                bundleID: patch.bundleID,
                containerPath: patch.cachedDestinationPath
            )
        }

        // 3. Quét data container trên máy để bắt thêm Bundle ID + tên app
        let roots = [
            "/private/var/mobile/Containers/Data/Application",
            "/var/mobile/Containers/Data/Application",
            "/private/var/containers/Data/Application"
        ]
        var seenUUIDs = Set<String>()

        for root in roots {
            _ = grantRead(at: root)
            var dirs = fsHandlers.getDirPaths(root, forceRefresh: false)
            if dirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
                dirs = names.map { (root as NSString).appendingPathComponent($0) }
            }

            for dirPath in dirs {
                let uuid = (dirPath as NSString).lastPathComponent.uppercased()
                guard UUID(uuidString: uuid) != nil else { continue }
                if seenUUIDs.contains(uuid) { continue }
                seenUUIDs.insert(uuid)

                var detectedBid: String?
                if let xattrBid = getBIDFromXattr(URL(fileURLWithPath: dirPath)), !xattrBid.isEmpty {
                    detectedBid = xattrBid
                }

                let metaPath = (dirPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                if detectedBid == nil,
                   let data = try? readDataSafe(at: metaPath),
                   let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                   let mcmBid = plist["MCMMetadataIdentifier"] as? String, !mcmBid.isEmpty {
                    detectedBid = mcmBid
                }

                var detectedName: String?
                if let bid = detectedBid {
                    let prefsDir = (dirPath as NSString).appendingPathComponent("Library/Preferences")
                    let appPrefs = (prefsDir as NSString).appendingPathComponent("\(bid).plist")
                    if grantRead(at: appPrefs),
                       let pData = try? readDataSafe(at: appPrefs),
                       let pDict = try? PropertyListSerialization.propertyList(from: pData, options: [], format: nil) as? [String: Any] {
                        for key in ["CFBundleDisplayName", "CFBundleName", "AppName", "DisplayName"] {
                            if let s = pDict[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                detectedName = s
                                break
                            }
                        }
                    }
                }

                if let bid = detectedBid {
                    upsert(name: detectedName, bundleID: bid, containerPath: dirPath)
                }
            }
        }

        return mapByBid.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    @discardableResult
    private static func grantRead(at path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let std = (trimmed as NSString).standardizingPath
        let parent = (std as NSString).deletingLastPathComponent
        if !parent.isEmpty && parent != "/" {
            _ = wq.grantAccess(path: parent, requireWrite: false, allowFsgetpathFallback: true)
        }
        let res = wq.grantAccess(path: std, requireWrite: false, allowFsgetpathFallback: true)
        if res.0 || fm.isReadableFile(atPath: std) {
            return true
        }
        let (fd, _) = NativeWorseQuery.shared.grantViaFsgetpath(
            targetFile: std,
            requireWrite: false,
            allowRecursiveWq: true
        )
        if fd >= 0 {
            Darwin.close(Int32(truncatingIfNeeded: fd))
            return true
        }
        return false
    }

    private static func readDataSafe(at path: String) throws -> Data {
        _ = grantRead(at: path)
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
                        Text("Đang quét danh sách app...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if filteredApps.isEmpty {
                    Text("Không tìm thấy app nào")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredApps) { app in
                        let isSelected = bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
                        Button {
                            bundleID = app.bundleID
                            if let cPath = app.containerPath, !cPath.isEmpty {
                                zPatchStore.shared.registerContainer(bundleID: app.bundleID, containerPath: cPath)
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

import SwiftUI
import UniformTypeIdentifiers
import Darwin
import ZIPFoundation
import AirliftFFI

private struct InstalledAppEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let containerPath: String?
}

private struct ScannedAppFileEntry: Identifiable, Hashable {
    let id: String
    let relativePath: String
    let fullPath: String
    let fileSize: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

private enum AppListAndContainerHelper {
    private static let fm = FileManager.default

    static func scanInstalledApps() -> [InstalledAppEntry] {
        var mapByBid: [String: InstalledAppEntry] = [:]

        func upsert(name: String?, bundleID: String?, containerPath: String?) {
            let cleanBid = zPatchItem.normalizedBundleID(bundleID ?? "")
            guard !cleanBid.isEmpty else { return }

            let trimmedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedName.isEmpty ? cleanBid : trimmedName
            let normContainer = containerPath.flatMap { path -> String? in
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : CSStoreEngine.normalizeVarPath(trimmed)
            }

            let key = cleanBid.lowercased()
            if let existing = mapByBid[key] {
                let bestName = (existing.name == existing.bundleID && displayName != cleanBid)
                    ? displayName
                    : existing.name
                let bestContainer = existing.containerPath ?? normContainer
                mapByBid[key] = InstalledAppEntry(
                    id: existing.id,
                    name: bestName,
                    bundleID: existing.bundleID,
                    containerPath: bestContainer
                )
            } else {
                mapByBid[key] = InstalledAppEntry(
                    id: cleanBid,
                    name: displayName,
                    bundleID: cleanBid,
                    containerPath: normContainer
                )
            }
        }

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

        for patch in zPatchStore.shared.patches {
            upsert(
                name: nil,
                bundleID: patch.bundleID,
                containerPath: patch.cachedDestinationPath
            )
        }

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

    static func resolveContainerDirectory(for rawBundleOrUUID: String, preferredRelPath: String = "") -> String? {
        let trimmed = rawBundleOrUUID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("/") {
            let norm = ToolRunner.normalizeFullDestinationPath(trimmed)
            let comps = norm.components(separatedBy: "/")
            if let appIdx = comps.firstIndex(of: "Application"), appIdx + 1 < comps.count {
                let uuid = comps[appIdx + 1]
                if UUID(uuidString: uuid) != nil {
                    return "/private/var/mobile/Containers/Data/Application/\(uuid)"
                }
            }
        }

        if UUID(uuidString: trimmed) != nil {
            return "/private/var/mobile/Containers/Data/Application/\(trimmed.uppercased())"
        }

        let bid = zPatchItem.normalizedBundleID(trimmed)

        if let cached = zPatchStore.shared.patches.first(where: {
            zPatchItem.normalizedBundleID($0.bundleID).caseInsensitiveCompare(bid) == .orderedSame &&
            !($0.cachedDestinationPath ?? "").isEmpty
        })?.cachedDestinationPath {
            let norm = ToolRunner.normalizeFullDestinationPath(cached)
            let comps = norm.components(separatedBy: "/")
            if let appIdx = comps.firstIndex(of: "Application"), appIdx + 1 < comps.count {
                let uuid = comps[appIdx + 1]
                if UUID(uuidString: uuid) != nil {
                    return "/private/var/mobile/Containers/Data/Application/\(uuid)"
                }
            }
        }

        if let rec = CSStoreEngine.shared.allAppRecords().first(where: {
            zPatchItem.normalizedBundleID($0.bundleID).caseInsensitiveCompare(bid) == .orderedSame && !$0.dataContainerPath.isEmpty
        }) {
            return CSStoreEngine.normalizeVarPath(rec.dataContainerPath)
        }

        let roots = [
            "/private/var/mobile/Containers/Data/Application",
            "/var/mobile/Containers/Data/Application",
            "/private/var/containers/Data/Application"
        ]
        let cleanRel = ToolRunner.normalizeRelativePath(preferredRelPath)
        var fallbackPrefMatch: String?

        for root in roots {
            _ = grantRead(at: root)
            var dirs = fsHandlers.getDirPaths(root, forceRefresh: true)
            if dirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
                dirs = names.map { (root as NSString).appendingPathComponent($0) }
            }
            for dirPath in dirs {
                let uuid = (dirPath as NSString).lastPathComponent
                guard UUID(uuidString: uuid) != nil else { continue }

                if let xattrBid = getBIDFromXattr(URL(fileURLWithPath: dirPath)),
                   zPatchItem.normalizedBundleID(xattrBid).caseInsensitiveCompare(bid) == .orderedSame {
                    return dirPath
                }

                let metaPath = (dirPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                if let data = try? readDataSafe(at: metaPath),
                   let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                   let mcmBid = plist["MCMMetadataIdentifier"] as? String,
                   zPatchItem.normalizedBundleID(mcmBid).caseInsensitiveCompare(bid) == .orderedSame {
                    return dirPath
                }

                let prefPath = (dirPath as NSString).appendingPathComponent("Library/Preferences/\(bid).plist")
                if grantRead(at: prefPath),
                   (fm.fileExists(atPath: prefPath) || (try? readDataSafe(at: prefPath)) != nil) {
                    if cleanRel.isEmpty {
                        return dirPath
                    }
                    let probe = (dirPath as NSString).appendingPathComponent(cleanRel)
                    if fm.fileExists(atPath: probe) {
                        return dirPath
                    }
                    fallbackPrefMatch = dirPath
                }
            }
        }

        return fallbackPrefMatch
    }

    @discardableResult
    static func grantRead(at path: String) -> Bool {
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

    static func readDataSafe(at path: String) throws -> Data {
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

    static func scanFiles(in containerPath: String, maxDepth: Int = 5, maxFiles: Int = 600) -> [ScannedAppFileEntry] {
        let normRoot = ToolRunner.normalizeFullDestinationPath(containerPath)
        _ = grantRead(at: normRoot)

        var results: [ScannedAppFileEntry] = []
        var visitedDirs = Set<String>()

        func walk(dirPath: String, depth: Int) {
            if depth > maxDepth || results.count >= maxFiles { return }
            let stdDir = (dirPath as NSString).standardizingPath
            if visitedDirs.contains(stdDir) { return }
            visitedDirs.insert(stdDir)

            _ = grantRead(at: stdDir)
            var entries: [String] = []
            if let names = try? fm.contentsOfDirectory(atPath: stdDir) {
                entries = names
            } else {
                entries = fsHandlers.getDirPaths(stdDir, forceRefresh: false).map { ($0 as NSString).lastPathComponent }
            }

            for name in entries.sorted() {
                if results.count >= maxFiles { break }
                if name == "." || name == ".." { continue }

                let full = (stdDir as NSString).appendingPathComponent(name)
                let relRaw = full.hasPrefix(normRoot + "/")
                    ? String(full.dropFirst((normRoot + "/").count))
                    : name
                let relClean = ToolRunner.normalizeRelativePath(relRaw)

                var isDir: ObjCBool = false
                let exists = fm.fileExists(atPath: full, isDirectory: &isDir)
                var fileSize: Int64 = 0
                if let attrs = try? fm.attributesOfItem(atPath: full),
                   let sz = attrs[.size] as? NSNumber {
                    fileSize = sz.int64Value
                }

                if exists && isDir.boolValue {
                    walk(dirPath: full, depth: depth + 1)
                } else {
                    results.append(ScannedAppFileEntry(
                        id: "\(relClean)_\(fileSize)",
                        relativePath: relClean,
                        fullPath: full,
                        fileSize: fileSize
                    ))
                }
            }
        }

        walk(dirPath: normRoot, depth: 0)
        return results.sorted {
            $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending
        }
    }
}

// MARK: - 1. Chỉ quét app (chọn từ danh sách)

struct AppListPickerOnlyView: View {
    @Binding var selectedBundleID: String
    var onSelectApp: ((String, String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var apps: [InstalledAppEntry] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false

    private var filteredApps: [InstalledAppEntry] {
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
                    Text("Không có app nào khớp tìm kiếm")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredApps) { app in
                        let isSelected = selectedBundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
                        Button {
                            selectedBundleID = app.bundleID
                            if let cPath = app.containerPath, !cPath.isEmpty {
                                zPatchStore.shared.registerContainer(bundleID: app.bundleID, containerPath: cPath)
                            }
                            onSelectApp?(app.bundleID, app.name)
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
            let found = AppListAndContainerHelper.scanInstalledApps()
            DispatchQueue.main.async {
                self.apps = found
                self.isLoading = false
            }
        }
    }
}

// MARK: - 2. Tạo patch

struct CreatePatchView: View {
    @Binding var bundleID: String
    @Binding var relativeDestPath: String
    @Binding var sourcePath: String
    var onSavePatch: (() -> Void)? = nil
    var onSelectBundleID: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var showAppListSheet = false
    @State private var resolvedContainerPath: String = ""
    @State private var scannedFiles: [ScannedAppFileEntry] = []
    @State private var fileSearchText: String = ""
    @State private var isScanningFiles = false
    @State private var scanStatusText: String = "Nhập Bundle ID/UUID hoặc bấm Chọn app để quét file"

    @State private var showFileImporter = false
    @State private var showEnsImporter = false
    @State private var statusBanner: String?
    @State private var isErrorBanner = false

    private var filteredFiles: [ScannedAppFileEntry] {
        let q = fileSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return scannedFiles }
        return scannedFiles.filter { $0.relativePath.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("1. Bundle ID / UUID & Quét file đích")) {
                    HStack {
                        TextField("Bundle ID (vd: com.lemon.lvoverseas) hoặc UUID", text: $bundleID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button("Chọn app") {
                            showAppListSheet = true
                        }
                        .font(.subheadline.weight(.medium))
                    }

                    TextField("Đường dẫn file đích (vd: Library/Cookies/Cookies.binarycookies)", text: $relativeDestPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button {
                            scanContainerFiles()
                        } label: {
                            HStack(spacing: 6) {
                                if isScanningFiles {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "doc.text.magnifyingglass")
                                }
                                Text(isScanningFiles ? "Đang quét file..." : "Quét danh sách file")
                            }
                        }
                        .disabled(isScanningFiles || bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if !resolvedContainerPath.isEmpty {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }

                    Text(scanStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !scannedFiles.isEmpty {
                    Section(header: Text("Danh sách file quét được (\(filteredFiles.count))")) {
                        TextField("Lọc tên file / thư mục...", text: $fileSearchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        ForEach(filteredFiles.prefix(80)) { file in
                            Button {
                                relativeDestPath = ToolRunner.normalizeRelativePath(file.relativePath)
                                statusBanner = "Đã chọn file đích: \(relativeDestPath)"
                                isErrorBanner = false
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: relativeDestPath == file.relativePath ? "checkmark.circle.fill" : "doc.fill")
                                        .foregroundStyle(relativeDestPath == file.relativePath ? .green : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.relativePath)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                        Text(file.formattedSize)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section(header: Text("2. Chọn file nguồn hoặc Import .ens")) {
                    if !sourcePath.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("File nguồn hiện tại:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text((sourcePath as NSString).lastPathComponent)
                                .font(.subheadline.weight(.semibold))
                            Text(sourcePath)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        HStack {
                            Image(systemName: "doc.badge.plus")
                            Text("Chọn file nguồn từ máy")
                        }
                    }

                    Button {
                        showEnsImporter = true
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.down.on.square")
                            Text("Import gói .ens trực tiếp")
                        }
                    }
                }

                if let banner = statusBanner {
                    Section {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(isErrorBanner ? Color.red : Color.green)
                    }
                }

                Section {
                    Button {
                        savePatchConfig()
                    } label: {
                        HStack {
                            Spacer()
                            Text("Tạo & Lưu")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .disabled(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Tạo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Đóng") { dismiss() }
                }
            }
            .sheet(isPresented: $showAppListSheet) {
                AppListPickerOnlyView(selectedBundleID: $bundleID) { bid, _ in
                    statusBanner = "Đã chọn Bundle ID: \(bid)"
                    isErrorBanner = false
                    scanContainerFiles()
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item, .data, .archive],
                allowsMultipleSelection: false
            ) { result in
                handlePickedFile(result: result, isEnsImport: false)
            }
            .fileImporter(
                isPresented: $showEnsImporter,
                allowedContentTypes: [.item, .data, .archive],
                allowsMultipleSelection: false
            ) { result in
                handlePickedFile(result: result, isEnsImport: true)
            }
        }
    }

    private func scanContainerFiles() {
        let raw = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }

        isScanningFiles = true
        scanStatusText = "Đang tìm container & quét file..."
        let relHint = relativeDestPath

        DispatchQueue.global(qos: .userInitiated).async {
            guard let dir = AppListAndContainerHelper.resolveContainerDirectory(for: raw, preferredRelPath: relHint) else {
                DispatchQueue.main.async {
                    self.isScanningFiles = false
                    self.resolvedContainerPath = ""
                    self.scannedFiles = []
                    self.scanStatusText = "Không tìm thấy container cho \"\(raw)\" -- vẫn có thể nhập đường dẫn tay hoặc import .ens"
                }
                return
            }

            let files = AppListAndContainerHelper.scanFiles(in: dir)
            let normBid = zPatchItem.normalizedBundleID(raw)
            if !normBid.isEmpty {
                zPatchStore.shared.registerContainer(bundleID: normBid, containerPath: dir)
            }

            DispatchQueue.main.async {
                self.resolvedContainerPath = dir
                self.scannedFiles = files
                self.isScanningFiles = false
                self.scanStatusText = files.isEmpty
                    ? "Đã thấy container (\(dir)) nhưng thư mục trống hoặc bị hạn chế liệt kê"
                    : "Tìm thấy \(files.count) file trong container"
            }
        }
    }

    private func handlePickedFile(result: Result<[URL], Error>, isEnsImport: Bool) {
        switch result {
        case .success(let urls):
            guard let pickedURL = urls.first else { return }
            let scoped = pickedURL.startAccessingSecurityScopedResource()
            defer {
                if scoped { pickedURL.stopAccessingSecurityScopedResource() }
            }

            do {
                let destDir = URL.documentsDirectory.appendingPathComponent("zPatchSources", isDirectory: true)
                try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                let cleanName = pickedURL.lastPathComponent.isEmpty ? (isEnsImport ? "patch.ens" : "file.bin") : pickedURL.lastPathComponent
                let localDest = destDir.appendingPathComponent("\(UUID().uuidString)_\(cleanName)")
                if FileManager.default.fileExists(atPath: localDest.path) {
                    try FileManager.default.removeItem(at: localDest)
                }
                let data = try AppListAndContainerHelper.readDataSafe(at: pickedURL.path)
                try data.write(to: localDest, options: .atomic)
                sourcePath = localDest.path

                if isEnsImport || cleanName.lowercased().hasSuffix(".ens") {
                    let store = zPatchStore.shared
                    store.ensureLoaded()
                    switch store.importEnsAndApplyNow(from: localDest) {
                    case .success(let imported):
                        let detectedBid = zPatchItem.normalizedBundleID(imported.bundleID)
                        if !detectedBid.isEmpty && bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            bundleID = detectedBid
                        }
                        if !imported.relativeDestPath.isEmpty && relativeDestPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            relativeDestPath = ToolRunner.normalizeRelativePath(imported.relativeDestPath)
                        }
                        statusBanner = "Đã import gói .ens thành công."
                        isErrorBanner = false
                    case .failure(let err):
                        statusBanner = "Import .ens lỗi: \(err.localizedDescription)"
                        isErrorBanner = true
                    }
                } else {
                    if relativeDestPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        relativeDestPath = "Library/Cookies/\(cleanName)"
                    }
                    statusBanner = "Đã chọn file nguồn: \(cleanName)"
                    isErrorBanner = false
                }
            } catch {
                statusBanner = "Lỗi đọc file: \(error.localizedDescription)"
                isErrorBanner = true
            }

        case .failure(let err):
            statusBanner = "Lỗi chọn file: \(err.localizedDescription)"
            isErrorBanner = true
        }
    }

    private func savePatchConfig() {
        let rawBid = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normBid = rawBid.hasPrefix("/") || UUID(uuidString: rawBid) != nil
            ? rawBid
            : zPatchItem.normalizedBundleID(rawBid)
        guard !normBid.isEmpty else {
            statusBanner = "Vui lòng nhập Bundle ID hoặc UUID hợp lệ."
            isErrorBanner = true
            return
        }

        let cleanRel = ToolRunner.normalizeRelativePath(relativeDestPath)
        bundleID = normBid
        relativeDestPath = cleanRel

        let store = zPatchStore.shared
        store.ensureLoaded()

        if !resolvedContainerPath.isEmpty {
            store.registerContainer(bundleID: normBid, containerPath: resolvedContainerPath)
        }

        var updatedExisting = false
        for idx in store.patches.indices {
            if store.patches[idx].bundleID.caseInsensitiveCompare(normBid) == .orderedSame ||
               (!sourcePath.isEmpty && store.patches[idx].sourcePath == sourcePath) {
                store.patches[idx].bundleID = normBid
                if !cleanRel.isEmpty {
                    store.patches[idx].relativeDestPath = cleanRel
                }
                if !sourcePath.isEmpty {
                    store.patches[idx].sourcePath = sourcePath
                }
                store.patches[idx].isEnabled = true
                store.patches[idx].cachedDestinationPath = store.patches[idx].fastPreviewPath
                updatedExisting = true
            }
        }

        if !updatedExisting {
            let newItem = zPatchItem(
                bundleID: normBid,
                relativeDestPath: cleanRel.isEmpty ? "Library/Cookies/Cookies.binarycookies" : cleanRel,
                sourcePath: sourcePath,
                isEnabled: true
            )
            store.patches.append(newItem)
        }

        store.isTweakEnabled = true
        store.pendingApply = true
        store.savePatches()
        UserDefaults.standard.set(true, forKey: "ShowApplyTab")

        onSelectBundleID?(normBid)
        onSavePatch?()
        dismiss()
    }
}

// MARK: - Wrapper tương thích tên cũ AppPickerScannerView

struct AppPickerScannerView: View {
    @Binding var bundleID: String
    @Binding var relativeDestPath: String
    @Binding var sourcePath: String
    var onSavePatch: (() -> Void)? = nil
    var onSelectBundleID: ((String) -> Void)? = nil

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

    var body: some View {
        CreatePatchView(
            bundleID: $bundleID,
            relativeDestPath: $relativeDestPath,
            sourcePath: $sourcePath,
            onSavePatch: onSavePatch,
            onSelectBundleID: onSelectBundleID
        )
    }
}

import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct zPatchCustomView: View {
    @ObservedObject private var patchStore = zPatchStore.shared
    var onNavigateToApply: (() -> Void)? = nil

    @State private var draftEnabled: Bool = false
    @State private var isBusy: Bool = false

    @State private var showAddSheet = false
    @State private var showAppPicker = false
    @State private var showPackagePicker = false
    @State private var showImportChoiceDialog = false
    @State private var showExportChoiceDialog = false

    @State private var pendingImportFormat: String = "ens"
    @State private var exportingTarget: (patch: zPatchItem, appName: String, icon: UIImage?)? = nil

    // Trạng thái nhập mật khẩu cho gói .3105 có khóa
    @State private var showPasswordSheet = false
    @State private var passwordInput: String = ""
    @State private var passwordErrorText: String? = nil
    @State private var pendingEncryptedPackage: PendingEncrypted3105Package? = nil

    @State private var selectedAppName: String = ""
    @State private var selectedAppIcon: UIImage? = nil

    @State private var newBundleID: String = ""
    @State private var newRelativeDest: String = ""
    @State private var newSourcePath: String = ""
    @State private var showDocumentPicker = false

    @State private var showSavedPopup = false
    @State private var popupMessage = "Đã lưu thay đổi. Bạn có thể tự chuyển sang tab Apply để áp dụng."
    @State private var showErrorAlert = false
    @State private var errorMessage = ""
    @State private var editingPatch: zPatchItem? = nil

    var body: some View {
        Form {
            Section(header: Text("zPatch Custom")) {
                Toggle(L("enable_tweak"), isOn: Binding(
                    get: { draftEnabled },
                    set: { newValue in
                        draftEnabled = newValue
                        patchStore.setTweakEnabledImmediate(newValue)
                    }
                ))

                HStack(spacing: 10) {
                    Button {
                        applySaveChange()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Save Change")
                                .font(.subheadline.weight(.semibold))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .disabled(isBusy)

                    Spacer()

                    Button {
                        showImportChoiceDialog = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down")
                            Text("Import Patch")
                                .font(.caption.weight(.semibold))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                }
            }

            Section(header: Text(L("section_patch_list"))) {
                Button("Add New Patch") {
                    resetForm()
                    showAddSheet = true
                }
                .disabled(isBusy)

                if !patchStore.patches.isEmpty {
                    ForEach(patchStore.patches) { patch in
                        patchRow(patch)
                    }
                }
            }

            Section(header: Text(L("section_info"))) {
                Text("Bật/tắt Enable Tweak rồi bấm Save Change để lưu. Import Patch (.3105 / .ens) sẽ áp dụng ngay; gói .3105 có mật khẩu sẽ mở ô nhập mật khẩu trước khi vào.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .headerProminence(.increased)
        .navigationTitle("zPatch Custom")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            patchStore.ensureLoaded()
            draftEnabled = patchStore.isTweakEnabled
        }
        .sheet(isPresented: $showAddSheet) {
            addPatchSheet
        }
        .sheet(isPresented: $showPackagePicker) {
            zPatchDocumentPicker(
                onPick: { url in
                    handleImportedPackage(url, expectedFormat: pendingImportFormat)
                },
                onError: { msg in
                    GLOBAL_LOG.beginNewSession(header: "=== Import Patch ===")
                    GLOBAL_LOG.error("Chạy không thành công")
                    GLOBAL_LOG.error("Chi tiết lỗi: \(msg)")
                    errorMessage = "Chạy không thành công do: \(msg). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
                    showErrorAlert = true
                }
            )
        }
        .sheet(isPresented: $showPasswordSheet) {
            passwordPromptSheet
        }
        .confirmationDialog("Chọn định dạng Import Patch", isPresented: $showImportChoiceDialog, titleVisibility: .visible) {
            Button("Import .3105") {
                pendingImportFormat = "3105"
                showPackagePicker = true
            }
            Button("Import .ens") {
                pendingImportFormat = "ens"
                showPackagePicker = true
            }
            Button("Hủy", role: .cancel) {}
        }
        .confirmationDialog("Chọn định dạng Export Patch", isPresented: $showExportChoiceDialog, titleVisibility: .visible) {
            Button("Export .3105") {
                if let target = exportingTarget {
                    triggerExport3105(for: target.patch, appName: target.appName, icon: target.icon)
                }
            }
            Button("Export .ens") {
                if let target = exportingTarget {
                    triggerExportEns(for: target.patch, appName: target.appName, icon: target.icon)
                }
            }
            Button("Hủy", role: .cancel) {}
        }
        .alert("Thông báo", isPresented: $showSavedPopup) {
            Button("OK", role: .cancel) {
                showSavedPopup = false
            }
        } message: {
            Text(popupMessage)
        }
        .alert("Chạy không thành công", isPresented: $showErrorAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var passwordPromptSheet: some View {
        NavigationStack {
            Form {
                Section(
                    header: Text("Gói .3105 có mật khẩu"),
                    footer: Text("Nhập mật khẩu của gói \(pendingEncryptedPackage?.fileName ?? ".3105") để giải mã và nạp vào zPatch.")
                ) {
                    SecureField("Nhập mật khẩu", text: $passwordInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if let passwordErrorText, !passwordErrorText.isEmpty {
                        Text(passwordErrorText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button("Xác nhận & Giải mã") {
                        submitPasswordForEncryptedPackage()
                    }
                    .disabled(passwordInput.isEmpty)
                }
            }
            .navigationTitle("Nhập mật khẩu .3105")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        showPasswordSheet = false
                        pendingEncryptedPackage = nil
                        passwordInput = ""
                        passwordErrorText = nil
                    }
                }
            }
        }
    }

    private func submitPasswordForEncryptedPackage() {
        guard let pkg = pendingEncryptedPackage else { return }
        let entered = passwordInput

        GLOBAL_LOG.beginNewSession(header: "=== Giải mã .3105 ===")
        GLOBAL_LOG.step("Đang kiểm tra mật khẩu cho \(pkg.fileName)...")

        switch patchStore.decryptAndImportEncryptedPackage(pkg, password: entered, onLog: { line in
            GLOBAL_LOG.step(line)
        }) {
        case .success(let bundle):
            showPasswordSheet = false
            pendingEncryptedPackage = nil
            passwordInput = ""
            passwordErrorText = nil
            finishSuccessfulImport(bundle: bundle, formatLabel: ".3105", sourceFileName: pkg.fileName)
        case .failure(let err):
            let msg = "Mật khẩu không đúng hoặc không giải mã được (\(err.localizedDescription))."
            passwordErrorText = msg
            GLOBAL_LOG.error("Mật khẩu sai hoặc giải mã thất bại")
            GLOBAL_LOG.error("Chi tiết lỗi: \(err.localizedDescription)")
        }
    }

    private func finishSuccessfulImport(bundle: zPatchEnsBundle, formatLabel: String, sourceFileName: String) {
        let cleanBundle = zPatchItem.normalizedBundleID(bundle.bundleID)
        let resolvedName = bundle.appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (cleanBundle.isEmpty ? (sourceFileName as NSString).deletingPathExtension : (cleanBundle.split(separator: ".").last.map(String.init) ?? cleanBundle))
            : bundle.appName

        if !cleanBundle.isEmpty {
            patchStore.registerAppMeta(bundleID: cleanBundle, appName: resolvedName, icon: nil)
        }

        draftEnabled = patchStore.isTweakEnabled
        patchStore.reloadFromStorage()

        let msg = "Đã import & chạy ngay \(formatLabel) cho \(resolvedName) (\(cleanBundle.isEmpty ? "Chưa rõ Bundle ID" : cleanBundle))."
        isBusy = false
        popupMessage = msg
        GLOBAL_LOG.success(msg)
        showSavedPopup = true
    }

    private func sanitizeRelativeDest(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        let prefixes = [
            "Library/Cookies/Library/Cookies/",
            "Library/Preferences/Library/Preferences/",
            "Documents/Documents/"
        ]
        for p in prefixes where cleaned.hasPrefix(p) {
            cleaned.removeFirst(p.count - (p.hasSuffix("Library/Cookies/") ? "Library/Cookies/".count : 0))
            break
        }
        let parts = cleaned.components(separatedBy: "/")
        var deduped: [String] = []
        var i = 0
        while i < parts.count {
            if i + 3 < parts.count,
               parts[i] == parts[i + 2],
               parts[i + 1] == parts[i + 3] {
                deduped.append(parts[i])
                deduped.append(parts[i + 1])
                i += 4
            } else {
                deduped.append(parts[i])
                i += 1
            }
        }
        return deduped.joined(separator: "/")
    }

    private func applySaveChange() {
        guard !isBusy else { return }
        isBusy = true
        let enabledSnapshot = draftEnabled
        GLOBAL_LOG.beginNewSession(header: "=== Save Change zPatch Custom ===")
        GLOBAL_LOG.step("Đang lưu thay đổi zPatch Custom...")

        patchStore.saveChange(enableTweak: enabledSnapshot)
        UserDefaults.standard.set(true, forKey: "ShowApplyTab")
        let msg = enabledSnapshot
            ? "Đã bật và lưu thay đổi. Bạn có thể tự chuyển sang tab Apply để áp dụng."
            : "Đã tắt và lưu thay đổi. Bạn có thể tự chuyển sang tab Apply để áp dụng."

        isBusy = false
        popupMessage = msg
        GLOBAL_LOG.success(msg)
        showSavedPopup = true
    }

    private func handleImportedPackage(_ url: URL, expectedFormat: String) {
        guard !isBusy else { return }
        isBusy = true
        let ext = url.pathExtension.lowercased()
        let formatLabel = (ext == "3105" || expectedFormat == "3105") ? ".3105" : ".ens"
        GLOBAL_LOG.beginNewSession(header: "=== Import \(formatLabel) ===")
        GLOBAL_LOG.step("Đang import gói \(formatLabel): \(url.lastPathComponent)...")

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        switch patchStore.importPackageAndApplyNow(from: url, preferredFormat: expectedFormat, onLog: { line in
            GLOBAL_LOG.step(line)
        }) {
        case .success(let bundle):
            finishSuccessfulImport(bundle: bundle, formatLabel: formatLabel, sourceFileName: url.lastPathComponent)
        case .failure(let err):
            if let nsErr = err as NSError?,
               nsErr.domain == "zPatch.3105.passwordRequired",
               let pending = nsErr.userInfo["pendingPackage"] as? PendingEncrypted3105Package {
                isBusy = false
                pendingEncryptedPackage = pending
                passwordInput = ""
                passwordErrorText = nil
                showPasswordSheet = true
                return
            }

            let detail = err.localizedDescription
            isBusy = false
            errorMessage = "Chạy không thành công do: \(detail). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
            GLOBAL_LOG.error("Chạy không thành công")
            GLOBAL_LOG.error("Chi tiết lỗi: \(detail)")
            showErrorAlert = true
        }
    }

    private func requestRevertPatch(_ patch: zPatchItem) {
        guard !isBusy else { return }
        isBusy = true
        GLOBAL_LOG.beginNewSession(header: "=== Revert Patch ===")
        GLOBAL_LOG.step("Đang đánh dấu Revert cho \(patch.bundleID)...")

        patchStore.requestRevert(patch)
        let msg = "Đã chọn Revert cho \(patch.bundleID). Bạn có thể tự chuyển qua tab Apply để khôi phục về patch cũ."
        isBusy = false
        popupMessage = msg
        GLOBAL_LOG.success(msg)
        showSavedPopup = true
    }

    private func patchRow(_ patch: zPatchItem) -> some View {
        let meta = resolvedMeta(for: patch.bundleID)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { patch.isEnabled },
                    set: { _ in patchStore.togglePatch(patch) }
                ))
                .labelsHidden()
                .fixedSize()
                .disabled(isBusy)

                zPatchAppIconBadge(icon: meta.icon)

                VStack(alignment: .leading, spacing: 2) {
                    Text(meta.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    Text(patch.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Chưa có Bundle ID" : patch.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text("File nguồn: \(patch.sourcePath.isEmpty ? "Chưa chọn" : (patch.sourcePath.split(separator: "/").last.map(String.init) ?? "Đã chọn"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text("→ \(patch.fastPreviewPath)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    if patch.pendingRevert {
                        Text("Trạng thái: Đã chọn Revert -- qua tab Apply để khôi phục")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else if patch.hasInitialBackup && patch.backupPath != nil {
                        Text("Backup lần đầu: Đã lưu")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    editPatch(patch)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil")
                        Text("Edit")
                    }
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Button {
                    exportingTarget = (patch: patch, appName: meta.name, icon: meta.icon)
                    showExportChoiceDialog = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                        Text("Export Patch")
                    }
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Button {
                    requestRevertPatch(patch)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                        Text("Revert")
                    }
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(isBusy)

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    patchStore.removePatch(patch)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .disabled(isBusy)
            }
        }
        .padding(.vertical, 6)
    }

    private func triggerExportEns(for patch: zPatchItem, appName: String, icon: UIImage?) {
        GLOBAL_LOG.beginNewSession(header: "=== Export .ens ===")
        GLOBAL_LOG.step("Đang xuất file .ens cho \(patch.bundleID)...")
        Task.detached(priority: .userInitiated) {
            let result = zPatchStore.shared.exportEnsFile(for: patch, appName: appName, icon: icon)
            await MainActor.run {
                switch result {
                case .success(let url):
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        let msg = "Không tìm thấy file .ens vừa xuất."
                        GLOBAL_LOG.error("Chạy không thành công")
                        GLOBAL_LOG.error("Chi tiết lỗi: \(msg)")
                        errorMessage = "Chạy không thành công do: \(msg). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
                        showErrorAlert = true
                        return
                    }
                    GLOBAL_LOG.success("Đã xuất file .ens: \(url.lastPathComponent)")
                    presentActivityVC(for: url)
                case .failure(let err):
                    GLOBAL_LOG.error("Chạy không thành công")
                    GLOBAL_LOG.error("Chi tiết lỗi: \(err.localizedDescription)")
                    errorMessage = "Chạy không thành công do: \(err.localizedDescription). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
                    showErrorAlert = true
                }
            }
        }
    }

    private func triggerExport3105(for patch: zPatchItem, appName: String, icon: UIImage?) {
        GLOBAL_LOG.beginNewSession(header: "=== Export .3105 ===")
        GLOBAL_LOG.step("Đang xuất file .3105 cho \(patch.bundleID)...")
        Task.detached(priority: .userInitiated) {
            let result = zPatchStore.shared.export3105File(for: patch, appName: appName, icon: icon)
            await MainActor.run {
                switch result {
                case .success(let url):
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        let msg = "Không tìm thấy file .3105 vừa xuất."
                        GLOBAL_LOG.error("Chạy không thành công")
                        GLOBAL_LOG.error("Chi tiết lỗi: \(msg)")
                        errorMessage = "Chạy không thành công do: \(msg). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
                        showErrorAlert = true
                        return
                    }
                    GLOBAL_LOG.success("Đã xuất file .3105: \(url.lastPathComponent)")
                    presentActivityVC(for: url)
                case .failure(let err):
                    GLOBAL_LOG.error("Chạy không thành công")
                    GLOBAL_LOG.error("Chi tiết lỗi: \(err.localizedDescription)")
                    errorMessage = "Chạy không thành công do: \(err.localizedDescription). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
                    showErrorAlert = true
                }
            }
        }
    }

    private func presentActivityVC(for fileURL: URL) {
        DispatchQueue.main.async {
            guard let topVC = topMostViewController() else {
                errorMessage = "Chạy không thành công do: Không mở được bảng chia sẻ. Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
                showErrorAlert = true
                return
            }
            let ac = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
            if let pop = ac.popoverPresentationController {
                pop.sourceView = topVC.view
                pop.sourceRect = CGRect(
                    x: topVC.view.bounds.midX,
                    y: topVC.view.bounds.midY,
                    width: 0,
                    height: 0
                )
                pop.permittedArrowDirections = []
            }
            topVC.present(ac, animated: true)
        }
    }

    private func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
            ?? scenes.flatMap(\.windows).first?.rootViewController
        var cur = root
        while let presented = cur?.presentedViewController {
            cur = presented
        }
        return cur
    }

    private var currentHeaderTitle: String {
        let trimmedRaw = newBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedRaw.isEmpty {
            return "Chưa chọn app"
        }
        if !selectedAppName.isEmpty {
            return selectedAppName
        }
        let cleaned = zPatchItem.normalizedBundleID(trimmedRaw)
        if cleaned.contains(".") {
            return cleaned.split(separator: ".").last.map(String.init) ?? cleaned
        }
        return "Chưa chọn app"
    }

    private var addPatchSheet: some View {
        NavigationStack {
            Form {
                Section(header: Text("Đích (Tự động ghép /var/mobile/Containers/Data/Application/)")) {
                    HStack(spacing: 10) {
                        zPatchAppIconBadge(icon: selectedAppIcon)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(currentHeaderTitle)
                                .font(.subheadline.weight(.semibold))
                            Text(newBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Nhập hoặc chọn Bundle ID" : newBundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("Bundle ID (vd: com.lemon.lvoverseas)", text: $newBundleID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button {
                            showAppPicker = true
                        } label: {
                            Text("Chọn từ danh sách")
                                .font(.caption.weight(.semibold))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.bordered)
                    }

                    TextField("File đích (vd: Library/Cookies/Cookies.binarycookies)", text: $newRelativeDest)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !newBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !newRelativeDest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let cleanRel = sanitizeRelativeDest(newRelativeDest)
                        let preview = zPatchItem(
                            bundleID: newBundleID,
                            relativeDestPath: cleanRel,
                            sourcePath: newSourcePath
                        ).fastPreviewPath
                        Text(preview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Section(header: Text("File cần thay đổi")) {
                    Button {
                        showDocumentPicker = true
                    } label: {
                        HStack {
                            Text(newSourcePath.isEmpty ? "Chọn file nguồn" : (newSourcePath.split(separator: "/").last.map(String.init) ?? "Đã chọn"))
                                .foregroundStyle(newSourcePath.isEmpty ? .secondary : .primary)
                            Spacer()
                            Image(systemName: "doc.badge.plus")
                        }
                    }
                }

                Section(header: Text(L("section_actions"))) {
                    Button(editingPatch != nil ? "Update Patch" : "Save Patch") {
                        savePatch()
                    }
                    .disabled(newBundleID.trimmingCharacters(in: .whitespaces).isEmpty || newRelativeDest.trimmingCharacters(in: .whitespaces).isEmpty || newSourcePath.isEmpty)
                }
            }
            .navigationTitle(editingPatch != nil ? "Edit Patch" : "Add Patch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        showAddSheet = false
                        resetForm()
                    }
                }
            }
            .sheet(isPresented: $showAppPicker) {
                AppPickerScannerView(selectedBundleID: $newBundleID)
            }
            .onChange(of: newBundleID) { _, updatedID in
                let trimmedRaw = updatedID.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleaned = zPatchItem.normalizedBundleID(trimmedRaw)
                guard !trimmedRaw.isEmpty, !cleaned.isEmpty else {
                    selectedAppName = ""
                    selectedAppIcon = nil
                    return
                }
                if let cachedName = patchStore.cachedAppName(for: cleaned), !cachedName.isEmpty {
                    selectedAppName = cachedName
                } else if cleaned.contains(".") {
                    selectedAppName = cleaned.split(separator: ".").last.map(String.init) ?? ""
                } else {
                    selectedAppName = ""
                }
                let resolvedIcon = patchStore.cachedAppIcon(for: cleaned)
                selectedAppIcon = resolvedIcon
                if !selectedAppName.isEmpty {
                    patchStore.registerAppMeta(bundleID: cleaned, appName: selectedAppName, icon: resolvedIcon)
                }
            }
            .sheet(isPresented: $showDocumentPicker) {
                zPatchDocumentPicker(
                    onPick: { url in
                        importSourceURL(url)
                    },
                    onError: { msg in
                        errorMessage = "Chạy không thành công do: \(msg). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
                        showErrorAlert = true
                    }
                )
            }
        }
    }

    private func resolvedMeta(for bundleID: String) -> (name: String, icon: UIImage?) {
        let clean = zPatchItem.normalizedBundleID(bundleID)
        let name = patchStore.cachedAppName(for: clean)
            ?? (clean.isEmpty ? "Unknown Bundle" : (clean.split(separator: ".").last.map(String.init) ?? clean))
        let icon = patchStore.cachedAppIcon(for: clean)
        return (name: name, icon: icon)
    }

    private func importSourceURL(_ url: URL) {
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folderID = editingPatch?.id.uuidString ?? UUID().uuidString
        let patchDir = docsURL
            .appendingPathComponent("zPatchCustomFiles", isDirectory: true)
            .appendingPathComponent(folderID, isDirectory: true)
        let rawName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = rawName.isEmpty ? "imported_file.bin" : rawName
        let destURL = patchDir.appendingPathComponent(safeName)

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try FileManager.default.createDirectory(at: patchDir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !data.isEmpty else {
                throw NSError(
                    domain: "zPatchCustom",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "File nguồn rỗng (0 byte)."]
                )
            }
            try data.write(to: destURL, options: .atomic)
            newSourcePath = destURL.path
            GLOBAL_LOG.step("Đã chọn file nguồn: \(safeName) (\(data.count) bytes)")
        } catch {
            GLOBAL_LOG.error("Chạy không thành công")
            GLOBAL_LOG.error("Chi tiết lỗi: \(error.localizedDescription)")
            errorMessage = "Chạy không thành công do: \(error.localizedDescription). Hãy qua Cài đặt -> Chạy thử nghiệm / Bad Query và sao chép log rồi gửi lên nhóm Telegram."
            showErrorAlert = true
        }
    }

    private func savePatch() {
        let cleanBundle = zPatchItem.normalizedBundleID(newBundleID)
        let cleanRel = sanitizeRelativeDest(newRelativeDest)
        let srcPath = newSourcePath

        guard !cleanBundle.isEmpty, !cleanRel.isEmpty, !srcPath.isEmpty else { return }

        let nameToSave = selectedAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (cleanBundle.split(separator: ".").last.map(String.init) ?? cleanBundle)
            : selectedAppName
        patchStore.registerAppMeta(bundleID: cleanBundle, appName: nameToSave, icon: selectedAppIcon)

        let editingSnapshot = editingPatch
        showAddSheet = false
        resetForm()

        DispatchQueue.main.async {
            if var editing = editingSnapshot {
                editing.bundleID = cleanBundle
                editing.relativeDestPath = cleanRel
                editing.sourcePath = srcPath
                editing.cachedDestinationPath = editing.fastPreviewPath
                patchStore.updatePatch(editing)
                GLOBAL_LOG.success("Đã cập nhật patch cho \(cleanBundle)")
            } else {
                var item = zPatchItem(
                    bundleID: cleanBundle,
                    relativeDestPath: cleanRel,
                    sourcePath: srcPath,
                    hasInitialBackup: false,
                    isEnabled: true,
                    pendingRevert: false
                )
                item.cachedDestinationPath = item.fastPreviewPath
                patchStore.patches.append(item)
                patchStore.savePatches()
                GLOBAL_LOG.success("Đã thêm patch cho \(cleanBundle)")
            }
        }
    }

    private func editPatch(_ patch: zPatchItem) {
        let meta = resolvedMeta(for: patch.bundleID)
        editingPatch = patch
        newBundleID = patch.bundleID
        selectedAppName = meta.name
        selectedAppIcon = meta.icon
        newRelativeDest = sanitizeRelativeDest(patch.relativeDestPath)
        newSourcePath = patch.sourcePath
        showAddSheet = true
    }

    private func resetForm() {
        newBundleID = ""
        selectedAppName = ""
        selectedAppIcon = nil
        newRelativeDest = ""
        newSourcePath = ""
        editingPatch = nil
    }
}

private struct zPatchAppIconBadge: View {
    let icon: UIImage?

    var body: some View {
        Group {
            if let icon {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.tint)
            }
        }
        .frame(width: 38, height: 38)
        .background(Color(.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct zPatchDocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    var onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onError: onError)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onError: (String) -> Void

        init(onPick: @escaping (URL) -> Void, onError: @escaping (String) -> Void) {
            self.onPick = onPick
            self.onError = onError
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onError("Không có file nào được chọn.")
                return
            }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}

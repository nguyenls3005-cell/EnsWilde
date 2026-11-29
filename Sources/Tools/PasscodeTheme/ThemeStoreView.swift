import SwiftUI

struct ThemeStoreView: View {
    @StateObject private var storeModel = ThemeStoreModel()
    @ObservedObject var themeStore: PasscodeThemeStore
    @State private var showAddSheet = false

    var body: some View {
        Group {
            if let repo = storeModel.selectedRepository {
                RepoTagOverviewView(
                    title: repo.name,
                    themeStore: themeStore,
                    storeModel: storeModel,
                    backAction: { storeModel.backToRepositories() }
                )
            } else {
                RepositoriesListView(storeModel: storeModel)
            }
        }
        .navigationTitle(L("theme_store_title"))
        .toolbar {
            if storeModel.selectedRepository == nil {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAddSheet = true } label: { Image(systemName: "plus") }
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddRepoSheet(storeModel: storeModel)
        }
    }
}

// MARK: - Danh sách Repo

struct RepositoriesListView: View {
    @ObservedObject var storeModel: ThemeStoreModel

    var body: some View {
        ScrollView {
            if storeModel.isLoading && storeModel.repositories.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            } else if storeModel.repositories.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("theme_store_repos"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(storeModel.repositories.enumerated()), id: \.element.id) { index, repo in
                            RepoRow(repo: repo, storeModel: storeModel)
                                .contextMenu {
                                    Button(role: .destructive) { storeModel.removeRepo(repo) } label: {
                                        Label(
                                            repo.parentIndex != nil ? L("theme_store_delete_group") : L("theme_store_delete_repo"),
                                            systemImage: "trash"
                                        )
                                    }
                                }

                            if index < storeModel.repositories.count - 1 {
                                Divider().padding(.leading, 66)
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
    }
}

struct RepoRow: View {
    let repo: ThemeRepository
    @ObservedObject var storeModel: ThemeStoreModel
    @State private var themeCount: Int?

    var body: some View {
        Button {
            Task { await storeModel.fetchThemes(from: repo) }
        } label: {
            HStack(spacing: 12) {
                iconView
                    .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 3) {
                    Text(repo.name)
                        .foregroundColor(.primary)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if let c = themeCount {
                        Text("\(c) gói")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(L("theme_store_loading"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .task { await fetchCount() }
    }

    @ViewBuilder private var iconView: some View {
        if let s = repo.iconURL, let url = URL(string: s) {
            AsyncImage(url: url) { phase in
                if case .success(let img) = phase {
                    img.resizable()
                        .aspectRatio(contentMode: .fill)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    fallback
                }
            }
        } else {
            fallback
        }
    }

    private var fallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 18))
            .foregroundColor(.secondary)
            .frame(width: 40, height: 40)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func fetchCount() async {
        guard let url = repo.jsonURL else { return }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return }
        if let d = json as? [String: Any] {
            themeCount = (d["themes"] as? [[String: Any]] ?? d["packages"] as? [[String: Any]])?.count
        } else if let a = json as? [[String: Any]] {
            themeCount = a.count
        }
    }
}

// MARK: - Trang tổng quan Repo (Card Repo + Mục Tag chia ngăn theo category)

struct RepoTagOverviewView: View {
    let title: String
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel
    let backAction: () -> Void

    @State private var activeTagSelection: ActiveTagSelection?

    private struct ActiveTagSelection: Identifiable, Hashable {
        let id: String
        let tagTitle: String
        let items: [RemoteTheme]
    }

    var body: some View {
        ScrollView {
            if storeModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            } else if let error = storeModel.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 48))
                        .foregroundStyle(.red)
                    Text(error)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("theme_store_retry")) {
                        if let r = storeModel.selectedRepository {
                            Task { await storeModel.fetchThemes(from: r) }
                        }
                    }
                }
                .padding(.top, 60)
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 14) {
                        Group {
                            if let iconURL = storeModel.repoHeaderIconURL {
                                AsyncImage(url: iconURL) { phase in
                                    if case .success(let img) = phase {
                                        img.resizable().scaledToFill()
                                    } else {
                                        repoIconFallback
                                    }
                                }
                            } else {
                                repoIconFallback
                            }
                        }
                        .frame(width: 58, height: 58)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(title)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            if !storeModel.repoDescription.isEmpty {
                                Text(storeModel.repoDescription)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Text("\(storeModel.remoteThemes.count) gói")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Tag")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            tagRowButton(
                                title: "Tất cả gói",
                                count: storeModel.remoteThemes.count,
                                showDivider: !storeModel.tagGroups.isEmpty
                            ) {
                                activeTagSelection = ActiveTagSelection(
                                    id: "__all__",
                                    tagTitle: "Tất cả gói",
                                    items: storeModel.remoteThemes
                                )
                            }

                            ForEach(Array(storeModel.tagGroups.enumerated()), id: \.element.id) { index, group in
                                tagRowButton(
                                    title: group.title,
                                    count: group.items.count,
                                    showDivider: index < storeModel.tagGroups.count - 1
                                ) {
                                    activeTagSelection = ActiveTagSelection(
                                        id: group.id,
                                        tagTitle: group.title,
                                        items: group.items
                                    )
                                }
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: backAction) {
                    HStack(spacing: 4) { Image(systemName: "chevron.left"); Text(L("theme_store_title")) }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    if let r = storeModel.selectedRepository {
                        Task { await storeModel.fetchThemes(from: r) }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .sheet(item: $activeTagSelection) { tagSel in
            NavigationStack {
                ThemesListView(
                    title: tagSel.tagTitle,
                    repoName: title,
                    items: tagSel.items,
                    themeStore: themeStore,
                    storeModel: storeModel
                )
            }
        }
    }

    private var repoIconFallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 24))
            .foregroundStyle(.tint)
    }

    @ViewBuilder
    private func tagRowButton(title: String, count: Int, showDivider: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tint)
                        .frame(width: 34, height: 34)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(count) gói")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Divider().padding(.leading, 60)
            }
        }
    }
}

// MARK: - Danh sách gói trong từng Tag

struct ThemesListView: View {
    let title: String
    let repoName: String
    let items: [RemoteTheme]
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPackage: RemoteTheme?

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_no_themes"))
                        .foregroundColor(.secondary)
                }
                .padding(.top, 60)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, theme in
                        ThemeListRow(theme: theme) {
                            selectedPackage = theme
                        }
                        if index < items.count - 1 {
                            Divider().padding(.leading, 70)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Đóng") { dismiss() }
            }
        }
        .sheet(item: $selectedPackage) { pkg in
            NavigationStack {
                RemotePackageDetailView(
                    item: pkg,
                    repoName: repoName,
                    themeStore: themeStore,
                    storeModel: storeModel
                )
            }
        }
    }
}

private struct ThemeListRow: View {
    let theme: RemoteTheme
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                AsyncImage(url: theme.iconURL) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFill()
                    default:
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(.tertiarySystemFill))
                            .overlay(
                                Image(systemName: theme.isEnsPackage ? "wrench.and.screwdriver.fill" : "app.fill")
                                    .foregroundStyle(.secondary)
                            )
                    }
                }
                .frame(width: 44, height: 44)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !theme.subtitle.isEmpty {
                        Text(theme.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Text("\(theme.authors) · Phiên bản \(theme.displayVersion)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Trang chi tiết gói

struct RemotePackageDetailView: View {
    let item: RemoteTheme
    let repoName: String
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel

    @Environment(\.dismiss) private var dismiss
    @State private var isInstalling = false
    @State private var isInstalled = false
    @State private var showAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""

    private var alreadyDownloaded: Bool {
        if isInstalled { return true }
        if item.isEnsPackage {
            return !item.bundleID.isEmpty && zPatchStore.shared.patches.contains {
                $0.bundleID.caseInsensitiveCompare(item.bundleID) == .orderedSame
            }
        }
        return themeStore.themes.contains { $0.name == item.name }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        AsyncImage(url: item.iconURL) { phase in
                            switch phase {
                            case .success(let img):
                                img.resizable().scaledToFill()
                            default:
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(Color(.tertiarySystemFill))
                                    .overlay(
                                        Image(systemName: item.isEnsPackage ? "wrench.and.screwdriver.fill" : "app.fill")
                                            .font(.title2)
                                            .foregroundStyle(.secondary)
                                    )
                            }
                        }
                        .frame(width: 68, height: 68)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name)
                                .font(.title3.bold())
                                .foregroundStyle(.primary)

                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Text("\(item.authors) · \(repoName)")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text("🏷 \(item.displayVersion)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemFill))
                                .clipShape(Capsule())
                                .padding(.top, 2)
                        }
                    }

                    Button {
                        install()
                    } label: {
                        HStack(spacing: 6) {
                            if isInstalling {
                                ProgressView().tint(Color(.systemBackground))
                            }
                            Text(isInstalling ? L("theme_store_downloading") : (alreadyDownloaded ? "Đã cài đặt" : "Cài đặt"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(alreadyDownloaded ? Color.green.opacity(0.25) : Color.accentColor.opacity(0.55))
                        .foregroundStyle(alreadyDownloaded ? Color.green : Color.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isInstalling)

                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Gói này có thể không tương thích với phiên bản iOS của bạn.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                VStack(alignment: .leading, spacing: 12) {
                    Text("Mô tả")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    VStack(alignment: .leading, spacing: 14) {
                        if !item.detailTitle.isEmpty {
                            Text(item.detailTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !item.caption.isEmpty {
                            Text(item.caption)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !item.bundleID.isEmpty || !item.targetFile.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                if !item.bundleID.isEmpty {
                                    Text("Bundle ID: \(item.bundleID)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                if !item.targetFile.isEmpty {
                                    Text("File đích: \(ToolRunner.normalizeRelativePath(item.targetFile))")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if let previewURL = item.previewURL {
                            AsyncImage(url: previewURL) { phase in
                                switch phase {
                                case .empty:
                                    HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 220)
                                case .success(let image):
                                    image
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: .infinity)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                case .failure:
                                    EmptyView()
                                @unknown default:
                                    EmptyView()
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Đóng") { dismiss() }
            }
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button(L("alert_ok"), role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private func install() {
        isInstalling = true
        Task {
            do {
                try await storeModel.downloadAndImportTheme(item, themeStore: themeStore)
                await MainActor.run {
                    isInstalling = false
                    isInstalled = true
                    alertTitle = "Cài đặt thành công"
                    alertMessage = item.isEnsPackage
                        ? "Đã cài đặt gói \"\(item.name)\". Hãy qua tab Apply để áp dụng."
                        : "Đã tải theme \"\(item.name)\" vào kho Passcode Theme."
                    showAlert = true
                }
            } catch {
                await MainActor.run {
                    isInstalling = false
                    alertTitle = "Chạy không thành công"
                    alertMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }
}

// MARK: - Thêm Repo

struct AddRepoSheet: View {
    @ObservedObject var storeModel: ThemeStoreModel
    @Environment(\.dismiss) var dismiss
    @State private var urlText = ""
    @State private var isAdding = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://...", text: $urlText)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                        .font(.system(.body, design: .monospaced))
                } header: { Text(L("theme_store_json_url")) } footer: {
                    Text(L("theme_store_json_desc"))
                }
                if let err = errorText {
                    Section { Text(err).foregroundColor(.red).font(.footnote) }
                }
            }
            .navigationTitle(L("add_repo")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("alert_cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isAdding { ProgressView() }
                    else {
                        Button(L("button_add")) { Task { await add() } }
                            .bold().disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func add() async {
        isAdding = true; errorText = nil; defer { isAdding = false }
        do { try await storeModel.addRepo(urlString: urlText); dismiss() }
        catch { errorText = error.localizedDescription }
    }
}

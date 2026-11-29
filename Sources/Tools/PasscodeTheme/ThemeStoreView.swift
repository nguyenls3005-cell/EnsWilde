import SwiftUI
import UIKit

// MARK: - Bộ nhớ cache ảnh nhanh cho Repo & Theme

private final class StoreImageCache {
    static let shared = StoreImageCache()

    let memoryCache = NSCache<NSString, UIImage>()

    private init() {
        memoryCache.countLimit = 250
        memoryCache.totalCostLimit = 80 * 1024 * 1024
    }

    func image(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url.absoluteString as NSString)
    }

    func store(_ image: UIImage, for url: URL) {
        let cost = Int(image.size.width * image.size.height * 4)
        memoryCache.setObject(image, forKey: url.absoluteString as NSString, cost: max(cost, 1))
    }
}

private enum StoreRepoURLResolver {
    static func resolve(_ rawString: String?, relativeTo repoURL: URL?) -> URL? {
        guard let raw = rawString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let direct = URL(string: raw), direct.scheme != nil {
            return direct
        }
        guard let base = repoURL else {
            return URL(string: raw)
        }
        let baseDir = base.deletingLastPathComponent()
        let cleaned = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        return baseDir.appendingPathComponent(cleaned)
    }
}

private struct FastCachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var uiImage: UIImage?
    @State private var isLoading = false

    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        if let url, let cached = StoreImageCache.shared.image(for: url) {
            _uiImage = State(initialValue: cached)
        }
    }

    var body: some View {
        Group {
            if let uiImage {
                content(Image(uiImage: uiImage))
            } else {
                placeholder()
                    .task(id: url) {
                        await loadImage()
                    }
            }
        }
    }

    private func loadImage() async {
        guard let targetURL = url else { return }
        if let cached = StoreImageCache.shared.image(for: targetURL) {
            uiImage = cached
            return
        }
        if isLoading { return }
        isLoading = true
        defer { isLoading = false }

        var request = URLRequest(url: targetURL)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 20

        if let (data, _) = try? await URLSession.shared.data(for: request),
           let decoded = UIImage(data: data) {
            StoreImageCache.shared.store(decoded, for: targetURL)
            if !Task.isCancelled {
                uiImage = decoded
            }
        }
    }
}

// MARK: - Màn hình chính ThemeStore

struct ThemeStoreView: View {
    @StateObject private var storeModel = ThemeStoreModel()
    @ObservedObject var themeStore: PasscodeThemeStore
    @State private var showAddSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if let repo = storeModel.selectedRepository {
                    RepoTagOverviewView(
                        title: repo.name,
                        repo: repo,
                        themeStore: themeStore,
                        storeModel: storeModel,
                        backAction: { storeModel.backToRepositories() }
                    )
                } else {
                    RepositoriesListView(storeModel: storeModel)
                }
            }
            .navigationTitle(L("theme_store_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if storeModel.selectedRepository == nil {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { showAddSheet = true } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 34, height: 34)
                                .background(.ultraThinMaterial)
                                .clipShape(Circle())
                        }
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddRepoSheet(storeModel: storeModel)
            }
        }
        .tint(.orange)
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
                    .padding(.top, 80)
            } else if storeModel.repositories.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("theme_store_repos"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)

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
                                Divider()
                                    .opacity(0.45)
                                    .padding(.leading, 72)
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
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
            HStack(spacing: 13) {
                iconView
                    .frame(width: 46, height: 46)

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
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task { await fetchCount() }
    }

    @ViewBuilder private var iconView: some View {
        let resolvedURL = StoreRepoURLResolver.resolve(repo.iconURL, relativeTo: repo.jsonURL)
        FastCachedAsyncImage(url: resolvedURL) { img in
            img.resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } placeholder: {
            fallback
        }
    }

    private var fallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 18))
            .foregroundColor(.orange)
            .frame(width: 46, height: 46)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func fetchCount() async {
        guard let url = repo.jsonURL else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .returnCacheDataElseLoad
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return }
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return }
        if let d = json as? [String: Any] {
            themeCount = (d["themes"] as? [[String: Any]] ?? d["packages"] as? [[String: Any]])?.count
        } else if let a = json as? [[String: Any]] {
            themeCount = a.count
        }
    }
}

// MARK: - Trang tổng quan Repo (Push sang Tag)

struct RepoTagOverviewView: View {
    let title: String
    let repo: ThemeRepository
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel
    let backAction: () -> Void

    @State private var activeTagSelection: ActiveTagSelection?

    private struct ActiveTagSelection: Identifiable, Hashable {
        let id: String
        let tagTitle: String
        let items: [RemoteTheme]
    }

    private var headerIconURL: URL? {
        StoreRepoURLResolver.resolve(repo.iconURL, relativeTo: repo.jsonURL) ?? storeModel.repoHeaderIconURL
    }

    var body: some View {
        ScrollView {
            if storeModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
            } else if let error = storeModel.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 44))
                        .foregroundStyle(.red)
                    Text(error)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("theme_store_retry")) {
                        Task { await storeModel.fetchThemes(from: repo) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 80)
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 14) {
                        FastCachedAsyncImage(url: headerIconURL) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            repoIconFallback
                        }
                        .frame(width: 62, height: 62)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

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
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Tag")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)

                        VStack(spacing: 0) {
                            tagRowButton(
                                title: "Tất cả gói",
                                count: storeModel.remoteThemes.count,
                                systemIcon: "square.grid.2x2.fill",
                                showDivider: !storeModel.tagGroups.isEmpty
                            ) {
                                activeTagSelection = ActiveTagSelection(
                                    id: "__all__",
                                    tagTitle: "Tất cả gói",
                                    items: storeModel.remoteThemes
                                )
                            }

                            ForEach(Array(storeModel.tagGroups.enumerated()), id: \.element.id) { index, group in
                                let isEnsGroup = group.title.lowercased().contains("ens") || group.title.lowercased().contains("zpatch")
                                tagRowButton(
                                    title: group.title,
                                    count: group.items.count,
                                    systemIcon: isEnsGroup ? "wrench.and.screwdriver.fill" : "shippingbox.fill",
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
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                }
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: backAction) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text(L("theme_store_title"))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await storeModel.fetchThemes(from: repo) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial)
                        .clipShape(Circle())
                }
            }
        }
        .navigationDestination(item: $activeTagSelection) { tagSel in
            ThemesListView(
                title: tagSel.tagTitle,
                repoName: title,
                repoBaseURL: repo.jsonURL,
                items: tagSel.items,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }

    private var repoIconFallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 24))
            .foregroundStyle(.orange)
    }

    @ViewBuilder
    private func tagRowButton(title: String, count: Int, systemIcon: String, showDivider: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: systemIcon)
                        .font(.system(size: 16))
                        .foregroundStyle(.orange)
                        .frame(width: 38, height: 38)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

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
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Divider()
                    .opacity(0.45)
                    .padding(.leading, 66)
            }
        }
    }
}

// MARK: - Danh sách gói trong Tag (Push sang trang chi tiết gói)

struct ThemesListView: View {
    let title: String
    let repoName: String
    let repoBaseURL: URL?
    let items: [RemoteTheme]
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel

    @State private var selectedPackage: RemoteTheme?

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_no_themes"))
                        .foregroundColor(.secondary)
                }
                .padding(.top, 80)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, theme in
                        ThemeListRow(theme: theme, repoBaseURL: repoBaseURL) {
                            selectedPackage = theme
                        }
                        if index < items.count - 1 {
                            Divider()
                                .opacity(0.45)
                                .padding(.leading, 76)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selectedPackage) { pkg in
            RemotePackageDetailView(
                item: pkg,
                repoName: repoName,
                repoBaseURL: repoBaseURL,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }
}

private struct ThemeListRow: View {
    let theme: RemoteTheme
    let repoBaseURL: URL?
    let onTap: () -> Void

    private var artworkURL: URL? {
        let rawIcon = theme.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPreview = theme.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = rawIcon.isEmpty ? rawPreview : rawIcon
        return StoreRepoURLResolver.resolve(chosen, relativeTo: repoBaseURL)
            ?? theme.iconURL
            ?? theme.previewURL
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 13) {
                FastCachedAsyncImage(url: artworkURL) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                        .overlay(
                            Image(systemName: theme.isEnsPackage ? "wrench.and.screwdriver.fill" : "photo.fill")
                                .foregroundStyle(theme.isEnsPackage ? .orange : .secondary)
                        )
                }
                .frame(width: 48, height: 48)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(theme.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if theme.isEnsPackage {
                            Text("ENS")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.orange.opacity(0.2))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        }
                    }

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
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Trang chi tiết gói

struct RemotePackageDetailView: View {
    let item: RemoteTheme
    let repoName: String
    let repoBaseURL: URL?
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel
    @ObservedObject private var patchStore = zPatchStore.shared

    @State private var isInstalling = false
    @State private var showAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""

    private var isPackageInstalled: Bool {
        if item.isEnsPackage {
            let cleanBid = zPatchItem.normalizedBundleID(item.bundleID)
            let pkgFileName = URL(string: item.url)?.lastPathComponent.lowercased() ?? ""
            let lowerName = item.name.lowercased()

            return patchStore.patches.contains { p in
                if !cleanBid.isEmpty &&
                    zPatchItem.normalizedBundleID(p.bundleID).caseInsensitiveCompare(cleanBid) == .orderedSame {
                    return true
                }
                let srcName = (p.sourcePath as NSString).lastPathComponent.lowercased()
                if !pkgFileName.isEmpty && srcName.contains(pkgFileName) {
                    return true
                }
                if !lowerName.isEmpty && (srcName.contains(lowerName) || p.bundleID.lowercased().contains(lowerName)) {
                    return true
                }
                return false
            }
        }
        return themeStore.themes.contains { $0.name.caseInsensitiveCompare(item.name) == .orderedSame }
    }

    private var resolvedIconURL: URL? {
        let rawIcon = item.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPreview = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = rawIcon.isEmpty ? rawPreview : rawIcon
        return StoreRepoURLResolver.resolve(chosen, relativeTo: repoBaseURL) ?? item.iconURL ?? item.previewURL
    }

    private var resolvedPreviewURL: URL? {
        let rawPreview = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawIcon = item.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = rawPreview.isEmpty ? rawIcon : rawPreview
        return StoreRepoURLResolver.resolve(chosen, relativeTo: repoBaseURL) ?? item.previewURL ?? item.iconURL
    }

    private var descriptionText: String {
        if !item.caption.isEmpty { return item.caption }
        if !item.subtitle.isEmpty { return item.subtitle }
        return ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        FastCachedAsyncImage(url: resolvedIconURL) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(.tertiarySystemFill))
                                .overlay(
                                    Image(systemName: item.isEnsPackage ? "wrench.and.screwdriver.fill" : "app.fill")
                                        .font(.title2)
                                        .foregroundStyle(item.isEnsPackage ? .orange : .secondary)
                                )
                        }
                        .frame(width: 72, height: 72)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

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
                                ProgressView().tint(isPackageInstalled ? .secondary : .white)
                            }
                            Text(isInstalling ? L("theme_store_downloading") : (isPackageInstalled ? "Đã cài đặt" : "Cài đặt"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(isPackageInstalled ? Color(.tertiarySystemFill) : Color.orange)
                        .foregroundStyle(isPackageInstalled ? Color.secondary : Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isInstalling)
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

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

                        if !descriptionText.isEmpty {
                            Text(descriptionText)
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

                        if let previewURL = resolvedPreviewURL {
                            FastCachedAsyncImage(url: previewURL) { image in
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            } placeholder: {
                                HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 220)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            patchStore.ensureLoaded()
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
                    patchStore.reloadFromStorage()
                    isInstalling = false
                    alertTitle = "Đã tải gói"
                    alertMessage = item.isEnsPackage
                        ? "Đã thêm \"\(item.name)\" vào danh sách. Hãy mở zPatch để kiểm tra rồi tự bấm Apply."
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

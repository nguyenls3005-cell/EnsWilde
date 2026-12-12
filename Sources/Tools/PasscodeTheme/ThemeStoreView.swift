import SwiftUI
import UIKit

// MARK: - Sync màu accent từ UserDefaults / App

private enum StoreAccentSync {
    private static let candidateKeys = [
        "accentColor",
        "AccentColor",
        "appAccentColor",
        "selectedAccentColor",
        "themeAccentColor",
        "EnsWilde.AccentColor",
        "EnsWilde.StoreAccentHex"
    ]

    private static let namedColors: [String: Color] = [
        "orange": .orange, "cam": .orange,
        "blue": .blue, "xanh": .blue, "xanh dương": .blue,
        "red": .red, "đỏ": .red,
        "green": .green, "xanh lá": .green,
        "purple": .purple, "tím": .purple,
        "pink": .pink, "hồng": .pink,
        "indigo": .indigo, "chàm": .indigo,
        "teal": .teal, "mòng két": .teal,
        "cyan": .cyan, "lục lam": .cyan,
        "mint": .mint, "bạc hà": .mint,
        "yellow": .yellow, "vàng": .yellow
    ]

    static func resolveColor() -> Color {
        let defaults = UserDefaults.standard
        for key in candidateKeys {
            if let raw = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               let parsed = parseColor(raw) {
                return parsed
            }
            if let data = defaults.data(forKey: key),
               let uiColor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: UIColor.self, from: data) {
                return Color(uiColor: uiColor)
            }
        }
        return .accentColor
    }

    private static func parseColor(_ input: String) -> Color? {
        let lower = input.lowercased()
        if let named = namedColors[lower] {
            return named
        }

        var hex = lower.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if hex.count == 3 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
            return nil
        }

        if hex.count == 6 {
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return Color(red: r, green: g, blue: b)
        } else {
            let a = Double((value >> 24) & 0xFF) / 255.0
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
        }
    }
}

// MARK: - Cache ảnh nhanh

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
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let cost = Int(max(pixelWidth * pixelHeight * 4, 1))
        memoryCache.setObject(image, forKey: url.absoluteString as NSString, cost: cost)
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
    @State private var syncedAccent: Color = StoreAccentSync.resolveColor()

    var body: some View {
        NavigationStack {
            Group {
                if let repo = storeModel.selectedRepository {
                    RepoTagOverviewView(
                        title: repo.name,
                        repo: repo,
                        accentColor: syncedAccent,
                        themeStore: themeStore,
                        storeModel: storeModel,
                        backAction: { storeModel.backToRepositories() }
                    )
                } else {
                    RepositoriesListView(
                        storeModel: storeModel,
                        accentColor: syncedAccent
                    )
                }
            }
            .navigationTitle(L("theme_store_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if storeModel.selectedRepository == nil {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { showAddSheet = true } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 32, height: 32)
                                .background(Color(.secondarySystemGroupedBackground))
                                .clipShape(Circle())
                        }
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddRepoSheet(storeModel: storeModel)
            }
        }
        .tint(syncedAccent)
        .onAppear {
            syncedAccent = StoreAccentSync.resolveColor()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let updated = StoreAccentSync.resolveColor()
            if updated != syncedAccent {
                syncedAccent = updated
            }
        }
    }
}

// MARK: - Danh sách Repo

struct RepositoriesListView: View {
    @ObservedObject var storeModel: ThemeStoreModel
    let accentColor: Color

    private var uniqueRepositories: [ThemeRepository] {
        var seen = Set<String>()
        seen.reserveCapacity(storeModel.repositories.count)
        var result: [ThemeRepository] = []
        result.reserveCapacity(storeModel.repositories.count)
        for repo in storeModel.repositories {
            let key = "\(repo.jsonURL?.absoluteString.lowercased() ?? "")|\(repo.name.lowercased())"
            if seen.insert(key).inserted {
                result.append(repo)
            }
        }
        return result
    }

    var body: some View {
        ScrollView {
            if storeModel.isLoading && storeModel.repositories.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 70)
            } else if uniqueRepositories.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 70)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("theme_store_repos"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(uniqueRepositories.enumerated()), id: \.element.id) { index, repo in
                            RepoRow(repo: repo, storeModel: storeModel, accentColor: accentColor)
                                .contextMenu {
                                    Button(role: .destructive) { storeModel.removeRepo(repo) } label: {
                                        Label(
                                            repo.parentIndex != nil ? L("theme_store_delete_group") : L("theme_store_delete_repo"),
                                            systemImage: "trash"
                                        )
                                    }
                                }

                            if index < uniqueRepositories.count - 1 {
                                Divider()
                                    .opacity(0.35)
                                    .padding(.leading, 72)
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .padding(14)
            }
        }
        .background(Color(.systemGroupedBackground))
    }
}

struct RepoRow: View {
    let repo: ThemeRepository
    @ObservedObject var storeModel: ThemeStoreModel
    let accentColor: Color
    @State private var themeCount: Int?

    var body: some View {
        Button {
            Task { await storeModel.fetchThemes(from: repo) }
        } label: {
            HStack(spacing: 12) {
                iconView
                    .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 2) {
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
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: repo.id) { await fetchCount() }
    }

    @ViewBuilder private var iconView: some View {
        let resolvedURL = StoreRepoURLResolver.resolve(repo.iconURL, relativeTo: repo.jsonURL)
        FastCachedAsyncImage(url: resolvedURL) { img in
            img.resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } placeholder: {
            fallback
        }
    }

    private var fallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 18))
            .foregroundColor(accentColor)
            .frame(width: 48, height: 48)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func fetchCount() async {
        guard let url = repo.jsonURL else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .returnCacheDataElseLoad
        req.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) else { return }
        if let d = json as? [String: Any] {
            themeCount = (d["themes"] as? [[String: Any]] ?? d["packages"] as? [[String: Any]])?.count
        } else if let a = json as? [[String: Any]] {
            themeCount = a.count
        }
    }
}

// MARK: - Trang tổng quan Repo (push sang Tag)

struct RepoTagOverviewView: View {
    let title: String
    let repo: ThemeRepository
    let accentColor: Color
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
                    .padding(.top, 70)
            } else if let error = storeModel.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 38))
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("theme_store_retry")) {
                        Task { await storeModel.fetchThemes(from: repo) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 70)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 14) {
                        FastCachedAsyncImage(url: headerIconURL) { img in
                            img.resizable()
                                .scaledToFill()
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        } placeholder: {
                            repoIconFallback
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            if !storeModel.repoDescription.isEmpty {
                                Text(storeModel.repoDescription)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }

                            Text("\(storeModel.remoteThemes.count) gói")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Text("Tag")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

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
                            let lowerTitle = group.title.lowercased()
                            let isEnsGroup = lowerTitle.contains("ens") || lowerTitle.contains("zpatch")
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
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .padding(14)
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
                    .font(.subheadline)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await storeModel.fetchThemes(from: repo) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
        }
        .navigationDestination(item: $activeTagSelection) { tagSel in
            ThemesListView(
                title: tagSel.tagTitle,
                repoName: title,
                repoBaseURL: repo.jsonURL,
                accentColor: accentColor,
                items: tagSel.items,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }

    private var repoIconFallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 22))
            .foregroundColor(accentColor)
            .frame(width: 64, height: 64)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func tagRowButton(title: String, count: Int, systemIcon: String, showDivider: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: systemIcon)
                        .font(.system(size: 15))
                        .foregroundColor(accentColor)
                        .frame(width: 38, height: 38)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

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
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Divider()
                    .opacity(0.35)
                    .padding(.leading, 64)
            }
        }
    }
}

// MARK: - Danh sách gói trong Tag (push sang chi tiết gói)

struct ThemesListView: View {
    let title: String
    let repoName: String
    let repoBaseURL: URL?
    let accentColor: Color
    let items: [RemoteTheme]
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel

    @State private var selectedPackage: RemoteTheme?

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_no_themes"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.top, 70)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, theme in
                        ThemeListRow(theme: theme, repoBaseURL: repoBaseURL, accentColor: accentColor) {
                            selectedPackage = theme
                        }
                        if index < items.count - 1 {
                            Divider()
                                .opacity(0.35)
                                .padding(.leading, 72)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(14)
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
                accentColor: accentColor,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }
}

private struct ThemeListRow: View {
    let theme: RemoteTheme
    let repoBaseURL: URL?
    let accentColor: Color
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
            HStack(spacing: 12) {
                FastCachedAsyncImage(url: artworkURL) { img in
                    img.resizable()
                        .scaledToFill()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } placeholder: {
                    Image(systemName: theme.isEnsPackage ? "wrench.and.screwdriver.fill" : "photo.fill")
                        .font(.system(size: 18))
                        .foregroundColor(theme.isEnsPackage ? accentColor : Color.secondary)
                        .frame(width: 48, height: 48)
                }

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

                    Text("\(theme.authors) · v\(theme.displayVersion)")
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
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Trang chi tiết gói (hình to như cũ, không bọc khung nền sau lưng)

struct RemotePackageDetailView: View {
    let item: RemoteTheme
    let repoName: String
    let repoBaseURL: URL?
    let accentColor: Color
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
        StoreRepoURLResolver.resolve(item.preview, relativeTo: repoBaseURL) ?? item.previewURL
    }

    private var descriptionText: String {
        if !item.caption.isEmpty { return item.caption }
        if !item.subtitle.isEmpty { return item.subtitle }
        return ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    FastCachedAsyncImage(url: resolvedIconURL) { img in
                        img.resizable()
                            .scaledToFill()
                            .frame(width: 76, height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } placeholder: {
                        Image(systemName: item.isEnsPackage ? "wrench.and.screwdriver.fill" : "app.fill")
                            .font(.system(size: 28))
                            .foregroundColor(item.isEnsPackage ? accentColor : Color.secondary)
                            .frame(width: 76, height: 76)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                            .font(.title3.bold())
                            .foregroundStyle(.primary)

                        if !item.subtitle.isEmpty {
                            Text(item.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Text("\(item.authors) · \(repoName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("v\(item.displayVersion)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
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
                            ProgressView().tint(isPackageInstalled ? .secondary : .black)
                        }
                        Text(isInstalling ? L("theme_store_downloading") : (isPackageInstalled ? "Đã cài đặt" : "Cài đặt"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(isPackageInstalled ? Color(.tertiarySystemFill) : accentColor)
                    .foregroundStyle(isPackageInstalled ? Color.secondary : Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isInstalling)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Mô tả")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if !item.detailTitle.isEmpty {
                        Text(item.detailTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }

                    if !descriptionText.isEmpty {
                        Text(descriptionText)
                            .font(.body)
                            .foregroundStyle(.secondary)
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
                            HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 240)
                        }
                    }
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
                patchStore.reloadFromStorage()
                isInstalling = false
                alertTitle = "Đã tải gói"
                alertMessage = item.isEnsPackage
                    ? "Đã thêm \"\(item.name)\" vào danh sách. Hãy mở zPatch để kiểm tra rồi tự bấm Apply."
                    : "Đã tải theme \"\(item.name)\" vào kho Passcode Theme."
                showAlert = true
            } catch {
                isInstalling = false
                alertTitle = "Chạy không thành công"
                alertMessage = error.localizedDescription
                showAlert = true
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

import Foundation
import SwiftUI

struct AppleWalletCard: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var enabled: Bool
    var useRetina: Bool

    var cardBackgroundFileName: String {
        useRetina ? "cardBackgroundCombined@3x.png" : "cardBackgroundCombined@2x.png"
    }

    var cardFolderURL: URL {
        URL.documentsDirectory
            .appendingPathComponent("WalletCards", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    var passJSONFileURL: URL {
        cardFolderURL.appendingPathComponent("pass.json")
    }

    var hasPassJSON: Bool {
        FileManager.default.fileExists(atPath: passJSONFileURL.path)
    }

    init(id: String, name: String) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name
        self.enabled = false
        self.useRetina = false

        ensureCardFolder()
        copyDefaultImagesFromResources()
    }

    @discardableResult
    func ensureCardFolder() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: cardFolderURL.path) {
            return true
        }
        do {
            try fm.createDirectory(at: cardFolderURL, withIntermediateDirectories: true)
            return true
        } catch {
            print("Failed to create card folder (\(id)): \(error)")
            return false
        }
    }

    private func copyDefaultImagesFromResources() {
        let defaultImages = ["FrontFace", "PlaceHolder", "Preview"]
        let fm = FileManager.default
        for imageName in defaultImages {
            let destURL = cardFolderURL.appendingPathComponent(imageName)
            guard !fm.fileExists(atPath: destURL.path),
                  let imageData = Self.loadResourceImage(named: imageName) else {
                continue
            }
            try? imageData.write(to: destURL, options: .atomic)
        }
    }

    func loadAssetData(fileName: String) -> Data? {
        let fileURL = cardFolderURL.appendingPathComponent(fileName)
        return try? Data(contentsOf: fileURL, options: .mappedIfSafe)
    }

    func saveAssetData(_ data: Data?, fileName: String) {
        guard ensureCardFolder() else { return }
        let fileURL = cardFolderURL.appendingPathComponent(fileName)
        guard let data else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        try? data.write(to: fileURL, options: .atomic)
    }

    var backgroundImageData: Data? {
        get { loadAssetData(fileName: cardBackgroundFileName) }
        set { saveAssetData(newValue, fileName: cardBackgroundFileName) }
    }

    var frontFaceImageData: Data? {
        get { loadAssetData(fileName: "FrontFace") }
        set { saveAssetData(newValue, fileName: "FrontFace") }
    }

    var placeHolderImageData: Data? {
        get { loadAssetData(fileName: "PlaceHolder") }
        set { saveAssetData(newValue, fileName: "PlaceHolder") }
    }

    var previewImageData: Data? {
        get { loadAssetData(fileName: "Preview") }
        set { saveAssetData(newValue, fileName: "Preview") }
    }

    private static func loadResourceImage(named name: String) -> Data? {
        if let url = Bundle.main.url(forResource: name, withExtension: nil),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            return data
        }
        if let uiImage = UIImage(named: name),
           let pngData = uiImage.pngData() {
            return pngData
        }
        return nil
    }

    func loadPassJSON() -> Data? {
        guard hasPassJSON else { return nil }
        return try? Data(contentsOf: passJSONFileURL, options: .mappedIfSafe)
    }

    func savePassJSON(_ data: Data?) {
        guard ensureCardFolder() else { return }
        guard let data else {
            try? FileManager.default.removeItem(at: passJSONFileURL)
            return
        }
        try? data.write(to: passJSONFileURL, options: .atomic)
    }

    func getPrimaryAccountSuffix() -> String? {
        guard let data = loadPassJSON(),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["primaryAccountSuffix"] as? String
    }

    func setPrimaryAccountSuffix(_ value: String) {
        guard let data = loadPassJSON(),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        json["primaryAccountSuffix"] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let updatedData = try? JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys]
        ) else {
            return
        }
        savePassJSON(updatedData)
    }

    func deletePassJSON() {
        savePassJSON(nil)
    }
}

@MainActor
final class AppleWalletStore: ObservableObject {
    @Published var cards: [AppleWalletCard] = []
    @AppStorage("AppleWalletEnabled") var appleWalletEnabled: Bool = false

    private let cardsFileURL: URL

    init() {
        cardsFileURL = URL.documentsDirectory.appendingPathComponent("AppleWalletCards.json")
        loadCards()
    }

    func loadCards() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cardsFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: cardsFileURL, options: .mappedIfSafe)
            cards = try JSONDecoder().decode([AppleWalletCard].self, from: data)
        } catch {
            print("Failed to load wallet cards: \(error)")
        }
    }

    func saveCards() {
        do {
            let data = try JSONEncoder().encode(cards)
            try data.write(to: cardsFileURL, options: .atomic)
        } catch {
            print("Failed to save wallet cards: \(error)")
        }
    }

    func addCard(_ card: AppleWalletCard) {
        guard !card.id.isEmpty, !cards.contains(where: { $0.id == card.id }) else { return }
        cards.append(card)
        saveCards()
    }

    func updateCard(_ card: AppleWalletCard) {
        guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
        cards[index] = card
        saveCards()
    }

    func deleteCard(_ card: AppleWalletCard) {
        cards.removeAll { $0.id == card.id }
        saveCards()

        let folderURL = URL.documentsDirectory
            .appendingPathComponent("WalletCards", isDirectory: true)
            .appendingPathComponent(card.id, isDirectory: true)
        try? FileManager.default.removeItem(at: folderURL)
    }

    func enabledCards() -> [AppleWalletCard] {
        cards.filter { $0.enabled }
    }
}

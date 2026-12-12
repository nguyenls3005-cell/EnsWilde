import Foundation
import SwiftUI

// MARK: - Apple Wallet Card Model
struct AppleWalletCard: Identifiable, Codable {
    let id: String  // Card ID from passd
    var name: String
    var enabled: Bool
    var useRetina: Bool  // true = @3x, false = @2x

    var backgroundImageData: Data? {
        get { loadImageFromDocuments(fileName: cardBackgroundFileName) }
        set { saveImageToDocuments(data: newValue, fileName: cardBackgroundFileName) }
    }

    var frontFaceImageData: Data? {
        get { loadImageFromDocuments(fileName: "FrontFace") }
        set { saveImageToDocuments(data: newValue, fileName: "FrontFace") }
    }

    var placeHolderImageData: Data? {
        get { loadImageFromDocuments(fileName: "PlaceHolder") }
        set { saveImageToDocuments(data: newValue, fileName: "PlaceHolder") }
    }

    var previewImageData: Data? {
        get { loadImageFromDocuments(fileName: "Preview") }
        set { saveImageToDocuments(data: newValue, fileName: "Preview") }
    }

    var cardBackgroundFileName: String {
        useRetina ? "cardBackgroundCombined@3x.png" : "cardBackgroundCombined@2x.png"
    }

    private var cardFolderURL: URL {
        URL.documentsDirectory
            .appendingPathComponent("WalletCards")
            .appendingPathComponent(id)
    }

    init(id: String, name: String) {
        self.id = id
        self.name = name
        self.enabled = false
        self.useRetina = false

        createCardFolder()
        copyDefaultImagesFromResources()
    }

    private func createCardFolder() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: cardFolderURL.path) {
            try? fm.createDirectory(at: cardFolderURL, withIntermediateDirectories: true)
        }
    }

    private func copyDefaultImagesFromResources() {
        let defaultImages = ["FrontFace", "PlaceHolder", "Preview"]
        for imageName in defaultImages {
            let destURL = cardFolderURL.appendingPathComponent(imageName)
            if !FileManager.default.fileExists(atPath: destURL.path) {
                if let imageData = Self.loadResourceImage(named: imageName) {
                    try? imageData.write(to: destURL)
                }
            }
        }
    }

    private func loadImageFromDocuments(fileName: String) -> Data? {
        let fileURL = cardFolderURL.appendingPathComponent(fileName)
        return try? Data(contentsOf: fileURL)
    }

    private mutating func saveImageToDocuments(data: Data?, fileName: String) {
        createCardFolder()
        let fileURL = cardFolderURL.appendingPathComponent(fileName)
        guard let data = data else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        try? data.write(to: fileURL)
    }

    private static func loadResourceImage(named name: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: nil) else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    // MARK: - pass.json Support
    var passJSONFileURL: URL {
        cardFolderURL.appendingPathComponent("pass.json")
    }

    var hasPassJSON: Bool {
        FileManager.default.fileExists(atPath: passJSONFileURL.path)
    }

    func loadPassJSON() -> Data? {
        guard hasPassJSON else { return nil }
        return try? Data(contentsOf: passJSONFileURL)
    }

    mutating func savePassJSON(_ data: Data?) {
        createCardFolder()
        guard let data = data else {
            try? FileManager.default.removeItem(at: passJSONFileURL)
            return
        }
        try? data.write(to: passJSONFileURL)
    }

    func getPrimaryAccountSuffix() -> String? {
        guard let data = loadPassJSON(),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["primaryAccountSuffix"] as? String
    }

    mutating func setPrimaryAccountSuffix(_ value: String) {
        guard let data = loadPassJSON(),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        json["primaryAccountSuffix"] = value
        guard let updatedData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        savePassJSON(updatedData)
    }

    mutating func deletePassJSON() {
        savePassJSON(nil)
    }
}

// MARK: - Apple Wallet Store
final class AppleWalletStore: ObservableObject {
    @Published var cards: [AppleWalletCard] = []
    @AppStorage("AppleWalletEnabled") var appleWalletEnabled: Bool = false

    private let cardsFileURL: URL

    init() {
        cardsFileURL = URL.documentsDirectory.appendingPathComponent("AppleWalletCards.json")
        loadCards()
    }

    func loadCards() {
        guard FileManager.default.fileExists(atPath: cardsFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: cardsFileURL)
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
        if !cards.contains(where: { $0.id == card.id }) {
            cards.append(card)
            saveCards()
        }
    }

    func updateCard(_ card: AppleWalletCard) {
        if let index = cards.firstIndex(where: { $0.id == card.id }) {
            cards[index] = card
            saveCards()
        }
    }

    func deleteCard(_ card: AppleWalletCard) {
        cards.removeAll { $0.id == card.id }
        saveCards()

        let cardFolderURL = URL.documentsDirectory
            .appendingPathComponent("WalletCards")
            .appendingPathComponent(card.id)
        try? FileManager.default.removeItem(at: cardFolderURL)
    }

    func enabledCards() -> [AppleWalletCard] {
        cards.filter { $0.enabled }
    }
}

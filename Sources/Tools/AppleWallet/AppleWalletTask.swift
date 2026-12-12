import Foundation

enum AppleWalletTask {
    static func run(store: ToolStore, walletStore: AppleWalletStore, onLogUpdate: @escaping (String) -> Void) async throws {
        let enabledCards = walletStore.enabledCards()
        guard !enabledCards.isEmpty else { throw ToolTaskError.generic("No enabled wallet cards to apply") }

        onLogUpdate("Đang kết nối hotd0g...")
        DisableCallRecordingSoundViewModel.ensureHotd0gConnected(onLog: onLogUpdate)

        let tempFolderName = "Hotd0gWallet_\(UUID().uuidString)"
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(tempFolderName)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cardsDir = tempDir.appendingPathComponent("Cards")
        try FileManager.default.createDirectory(at: cardsDir, withIntermediateDirectories: true)

        for card in enabledCards {
            let pkpassDir = cardsDir.appendingPathComponent(card.id).appendingPathExtension("pkpass")
            let cacheDir = cardsDir.appendingPathComponent(card.id).appendingPathExtension("cache")

            try FileManager.default.createDirectory(at: pkpassDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

            if let bgData = card.backgroundImageData {
                try bgData.write(to: pkpassDir.appendingPathComponent(card.cardBackgroundFileName))
            }

            let unifiedImage = card.frontFaceImageData ?? card.previewImageData ?? card.backgroundImageData
            if let imgData = unifiedImage {
                try imgData.write(to: cacheDir.appendingPathComponent("FrontFace"))
                try imgData.write(to: cacheDir.appendingPathComponent("PlaceHolder"))
                try imgData.write(to: cacheDir.appendingPathComponent("Preview"))
            }

            if let passJSON = card.loadPassJSON() {
                try passJSON.write(to: pkpassDir.appendingPathComponent("pass.json"))
            }
        }

        onLogUpdate("Đang ghi dữ liệu thẻ qua hotd0g...")
        let targetParentDir = "/var/mobile/Library/Passes"
        let destRootDir = (targetParentDir as NSString).appendingPathComponent("Cards")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = DisableCallRecordingSoundViewModel.grantPathWithHotd0g(targetParentDir)
                _ = DisableCallRecordingSoundViewModel.grantPathWithHotd0g(destRootDir)

                let fm = FileManager.default
                guard let enumerator = fm.enumerator(at: cardsDir, includingPropertiesForKeys: [.isRegularFileKey]) else {
                    continuation.resume(throwing: ToolTaskError.generic("hotd0g Error: Không duyệt được thư mục thẻ tạm."))
                    return
                }

                for case let fileURL as URL in enumerator {
                    let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                    guard vals?.isRegularFile == true else { continue }

                    let relPath = fileURL.path.replacingOccurrences(of: cardsDir.path + "/", with: "")
                    let destFile = (destRootDir as NSString).appendingPathComponent(relPath)

                    guard let payload = try? Data(contentsOf: fileURL) else {
                        continuation.resume(throwing: ToolTaskError.generic("hotd0g Error: Không đọc được \(relPath)"))
                        return
                    }

                    _ = DisableCallRecordingSoundViewModel.grantPathWithHotd0g(destFile)
                    if !DisableCallRecordingSoundViewModel.writeBytesWithHotd0g(payload, to: destFile) {
                        continuation.resume(throwing: ToolTaskError.generic("hotd0g Error: Ghi thất bại \(destFile)"))
                        return
                    }
                    onLogUpdate("[hotd0g] Đã ghi \(relPath)")
                }

                continuation.resume()
            }
        }

        onLogUpdate("✅ Wallet applied via hotd0g.")
    }
}

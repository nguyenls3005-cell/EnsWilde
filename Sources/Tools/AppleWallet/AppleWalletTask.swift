import Foundation

enum AppleWalletTask {
    private static func hotd0gConnectStatus() -> Int32 {
        let raw = hd_connect()
        if let dict = raw as? [AnyHashable: Any] {
            if let ok = dict["ok"] as? Bool { return ok ? 0 : -1 }
            if let code = dict["code"] as? Int32 { return code }
            if let code = dict["code"] as? Int { return Int32(code) }
            if let code = dict["status"] as? Int32 { return code }
            if let code = dict["status"] as? Int { return Int32(code) }
        }
        if let num = raw as? Int32 { return num }
        if let num = raw as? Int { return Int32(num) }
        if let num = raw as? NSNumber { return num.int32Value }
        return 0
    }

    private static func hotd0gReadData(path: String) -> Data? {
        let raw = hd_read(path, 0, UInt64.max)
        if let data = raw as? Data { return data }
        if let nsData = raw as? NSData { return Data(referencing: nsData) }
        if let dict = raw as? [AnyHashable: Any] {
            if let data = dict["data"] as? Data { return data }
            if let nsData = dict["data"] as? NSData { return Data(referencing: nsData) }
            if let base64 = dict["data"] as? String { return Data(base64Encoded: base64) }
        }
        if let str = raw as? String {
            return Data(base64Encoded: str) ?? str.data(using: .utf8)
        }
        return nil
    }

    static func run(
        cards: [AppleWalletCard] = [],
        appleWalletEnabled: Bool = true,
        log: @escaping (String) -> Void = { _ in }
    ) async throws {
        try await installCards(cards: cards, appleWalletEnabled: appleWalletEnabled, log: log)
    }

    static func installCards(
        cards: [AppleWalletCard],
        appleWalletEnabled: Bool,
        log: @escaping (String) -> Void
    ) async throws {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("wallet_staging", isDirectory: true)

        if fm.fileExists(atPath: stagingDir.path) {
            try? fm.removeItem(at: stagingDir)
        }
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        log("Đang kết nối tới hotd0g daemon...")
        let connectStatus = hotd0gConnectStatus()
        if connectStatus != 0 {
            throw NSError(
                domain: "AppleWalletTask",
                code: Int(connectStatus),
                userInfo: [NSLocalizedDescriptionKey: "Kết nối hotd0g thất bại (mã: \(connectStatus))"]
            )
        }

        let targetBase = "/private/var/mobile/Library/Caches/com.apple.Passbook"
        let activeCards = appleWalletEnabled ? cards.filter(\.enabled) : []

        log("Đang chuẩn bị \(activeCards.count) thẻ cho Passbook...")
        for card in activeCards {
            let cardStageDir = stagingDir.appendingPathComponent(card.id, isDirectory: true)
            try fm.createDirectory(at: cardStageDir, withIntermediateDirectories: true)

            if let bgData = card.loadAssetData(fileName: card.cardBackgroundFileName) {
                try bgData.write(
                    to: cardStageDir.appendingPathComponent(card.cardBackgroundFileName),
                    options: .atomic
                )
            }
            if let frontData = card.loadAssetData(fileName: "FrontFace") {
                try frontData.write(to: cardStageDir.appendingPathComponent("FrontFace"), options: .atomic)
            }
            if let placeData = card.loadAssetData(fileName: "PlaceHolder") {
                try placeData.write(to: cardStageDir.appendingPathComponent("PlaceHolder"), options: .atomic)
            }
            if let previewData = card.loadAssetData(fileName: "Preview") {
                try previewData.write(to: cardStageDir.appendingPathComponent("Preview"), options: .atomic)
            }
            if let passData = card.loadPassJSON() {
                try passData.write(to: cardStageDir.appendingPathComponent("pass.json"), options: .atomic)
            }
            log("Đã stage thẻ \(card.name) (\(card.id))")
        }

        _ = hotd0gReadData(path: targetBase)
        log("Hoàn tất chuẩn bị dữ liệu Apple Wallet tại \(targetBase).")
    }
}

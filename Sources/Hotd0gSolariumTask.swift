import Foundation
import Darwin

enum Hotd0gSolariumTask {
    static let globalPlistURL = URL(fileURLWithPath: "/var/preferences/FeatureFlags/Global.plist")
    static let backupPlistURL = URL.documentsDirectory.appendingPathComponent("GlobalFeatureFlags_Solarium_Backup.plist")

    private static func ensureAccess() throws {
        let dir = globalPlistURL.deletingLastPathComponent().path
        if wq.hasActiveAccess(path: dir) { return }
        let (ok, handle, msg) = wq.grantAccess(path: dir)
        guard ok, handle > 0 else {
            throw NSError(domain: "Hotd0gSolarium", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private static func writeViaHotd0g(data: Data, to targetURL: URL) throws {
        let tmpURL = URL.documentsDirectory.appendingPathComponent("GlobalFeatureFlags_Solarium_Pending.plist")
        try data.write(to: tmpURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let targetDir = targetURL.deletingLastPathComponent().path
        _ = wq.grantAccess(path: targetDir)
        _ = wq.grantAccess(path: targetURL.path)

        let res = hotd0g.writeFile(from: tmpURL.path, to: targetURL.path)
        if !res.0 {
            throw NSError(domain: "Hotd0gSolarium", code: -2, userInfo: [NSLocalizedDescriptionKey: res.1])
        }
    }

    @discardableResult
    private static func removeSolariumKeys(in object: Any) -> Int {
        var removedCount = 0

        if let dict = object as? NSMutableDictionary {
            let keysToRemove = dict.allKeys.compactMap { $0 as? String }.filter {
                $0.range(of: "solarium", options: .caseInsensitive) != nil
            }
            for key in keysToRemove {
                dict.removeObject(forKey: key)
                removedCount += 1
            }

            for (_, value) in dict {
                removedCount += removeSolariumKeys(in: value)
            }
        } else if let array = object as? NSMutableArray {
            for item in array {
                removedCount += removeSolariumKeys(in: item)
            }
        }

        return removedCount
    }

    static func deleteSolariumKeys(onLogUpdate: @escaping (String) -> Void) async throws {
        try ensureAccess()

        let fm = FileManager.default
        guard fm.fileExists(atPath: globalPlistURL.path) else {
            let errMsg = "Không tìm thấy file /var/preferences/FeatureFlags/Global.plist."
            await MainActor.run { GLOBAL_LOG.error(errMsg) }
            throw NSError(domain: "Hotd0gSolarium", code: -3, userInfo: [NSLocalizedDescriptionKey: errMsg])
        }

        await MainActor.run {
            GLOBAL_LOG.step("Đang đọc và sao lưu Global.plist...")
            onLogUpdate("Đang đọc và sao lưu Global.plist...")
        }

        let currentData = try Data(contentsOf: globalPlistURL)
        if !currentData.isEmpty && !fm.fileExists(atPath: backupPlistURL.path) {
            try? currentData.write(to: backupPlistURL, options: .atomic)
        }

        guard let rootDict = try PropertyListSerialization.propertyList(
            from: currentData,
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? NSMutableDictionary else {
            let errMsg = "Không đọc được cấu trúc plist của Global.plist."
            await MainActor.run { GLOBAL_LOG.error(errMsg) }
            throw NSError(domain: "Hotd0gSolarium", code: -4, userInfo: [NSLocalizedDescriptionKey: errMsg])
        }

        let removedCount = removeSolariumKeys(in: rootDict)
        await MainActor.run {
            let info = "Đã xoá \(removedCount) key liên quan tới Solarium."
            GLOBAL_LOG.step(info)
            onLogUpdate(info)
        }

        guard PropertyListSerialization.propertyList(rootDict, isValidFor: .binary) else {
            let errMsg = "Plist sau khi xoá Solarium không hợp lệ."
            await MainActor.run { GLOBAL_LOG.error(errMsg) }
            throw NSError(domain: "Hotd0gSolarium", code: -5, userInfo: [NSLocalizedDescriptionKey: errMsg])
        }

        let outData = try PropertyListSerialization.data(fromPropertyList: rootDict, format: .binary, options: 0)

        await MainActor.run {
            GLOBAL_LOG.step("Đang ghi Global.plist đã xoá Solarium bằng hotd0g...")
            onLogUpdate("Đang ghi Global.plist đã xoá Solarium bằng hotd0g...")
        }

        try writeViaHotd0g(data: outData, to: globalPlistURL)

        let readback = try Data(contentsOf: globalPlistURL)
        guard readback == outData else {
            let errMsg = "Đọc lại Global.plist không khớp dữ liệu sau khi xoá Solarium."
            await MainActor.run { GLOBAL_LOG.error(errMsg) }
            throw NSError(domain: "Hotd0gSolarium", code: -6, userInfo: [NSLocalizedDescriptionKey: errMsg])
        }

        let doneMsg = "Hoàn tất xoá Solarium trong Global.plist. Hãy respring để áp dụng."
        await MainActor.run {
            GLOBAL_LOG.success(doneMsg)
            onLogUpdate(doneMsg)
        }
    }

    static func restoreBackup(onLogUpdate: @escaping (String) -> Void) async throws {
        try ensureAccess()

        let fm = FileManager.default
        guard fm.fileExists(atPath: backupPlistURL.path) else {
            let errMsg = "Không tìm thấy file backup GlobalFeatureFlags_Solarium_Backup.plist."
            await MainActor.run { GLOBAL_LOG.error(errMsg) }
            throw NSError(domain: "Hotd0gSolarium", code: -7, userInfo: [NSLocalizedDescriptionKey: errMsg])
        }

        await MainActor.run {
            GLOBAL_LOG.step("Đang khôi phục Global.plist từ bản sao lưu bằng hotd0g...")
            onLogUpdate("Đang khôi phục Global.plist từ bản sao lưu bằng hotd0g...")
        }

        let backupData = try Data(contentsOf: backupPlistURL)
        try writeViaHotd0g(data: backupData, to: globalPlistURL)

        let doneMsg = "Đã khôi phục Global.plist từ bản sao lưu. Hãy respring để áp dụng."
        await MainActor.run {
            GLOBAL_LOG.success(doneMsg)
            onLogUpdate(doneMsg)
        }
    }
}

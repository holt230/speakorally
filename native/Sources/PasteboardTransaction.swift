import AppKit
import Foundation

/// Recognize only an owned token at the recorded revision. Persist metadata, never clipboard contents.
private enum DictationPasteboardOwner {
    struct Marker { let token: String; let changeCount: Int }
    static let tokenType = NSPasteboard.PasteboardType("com.speakorally.paste-transaction")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let lock = NSLock()
    private static var markers: [String: Marker] = [:]
    private static let preferenceKey = "speakorally.ownedPasteboardMarker"

    static func token(on board: NSPasteboard) -> String? {
        lock.lock()
        var marker = markers[board.name.rawValue]
        lock.unlock()
        if marker == nil, board.name == .general,
           let saved = UserDefaults.standard.dictionary(forKey: preferenceKey),
           let token = saved["token"] as? String, UUID(uuidString: token) != nil,
           let changeCount = saved["changeCount"] as? Int {
            marker = Marker(token: token, changeCount: changeCount)
        }
        guard let marker, board.changeCount == marker.changeCount,
              board.string(forType: tokenType) == marker.token,
              let items = board.pasteboardItems, items.count == 1,
              items[0].types.contains(.string), items[0].types.contains(tokenType),
              items[0].types.contains(transientType) else { return nil }
        return marker.token
    }

    static func remember(_ token: String?, on board: NSPasteboard) {
        let revision = board.changeCount
        lock.lock()
        if let token { markers[board.name.rawValue] = Marker(token: token, changeCount: revision) }
        else { markers.removeValue(forKey: board.name.rawValue) }
        lock.unlock()
        if board.name == .general {
            if let token { UserDefaults.standard.set(["token": token, "changeCount": revision], forKey: preferenceKey) }
            else { UserDefaults.standard.removeObject(forKey: preferenceKey) }
        }
    }
}

/// A short-lived, bounded backup. Never logs or persists clipboard contents.
struct PasteboardSnapshot {
    private struct Representation {
        let type: NSPasteboard.PasteboardType
        let data: Data
    }
    private let items: [[Representation]]
    private let previousOwner: String?
    let changeCount: Int

    static func capture(_ pasteboard: NSPasteboard) -> PasteboardSnapshot? {
        let initialCount = pasteboard.changeCount
        let previousOwner = DictationPasteboardOwner.token(on: pasteboard)
        guard let sourceItems = pasteboard.pasteboardItems else {
            guard (pasteboard.types ?? []).isEmpty, pasteboard.changeCount == initialCount else { return nil }
            return PasteboardSnapshot(items: [], previousOwner: nil, changeCount: initialCount)
        }
        guard sourceItems.count <= 16 else { return nil }
        var totalBytes = 0
        var items: [[Representation]] = []
        for item in sourceItems {
            guard !item.types.isEmpty, item.types.count <= 32 else { return nil }
            var representations: [Representation] = []
            for type in item.types {
                let name = type.rawValue.lowercased()
                // Promised files and password-manager/transient clips cannot be
                // reliably recreated without changing their ownership or lifetime.
                let ownTransient = previousOwner != nil && type == DictationPasteboardOwner.transientType
                guard (!name.contains("transient") || ownTransient),
                      !["concealed", "password", "onepassword", "promised", "file-url", "filenames"].contains(where: name.contains),
                      let data = item.data(forType: type) else { return nil }
                totalBytes += data.count
                guard totalBytes <= 8 * 1024 * 1024 else { return nil }
                representations.append(Representation(type: type, data: data))
            }
            items.append(representations)
        }
        guard pasteboard.changeCount == initialCount else { return nil }
        return PasteboardSnapshot(items: items, previousOwner: previousOwner, changeCount: initialCount)
    }

    func restore(_ pasteboard: NSPasteboard, expectedChangeCount: Int) -> PasteboardRestore {
        // Prepare every representation before clearing anything.
        var rebuilt: [NSPasteboardItem] = []
        for original in items {
            let item = NSPasteboardItem()
            for representation in original {
                guard item.setData(representation.data, forType: representation.type) else { return .failed }
            }
            rebuilt.append(item)
        }
        guard pasteboard.changeCount == expectedChangeCount else { return .changed }
        pasteboard.clearContents()
        guard rebuilt.isEmpty || pasteboard.writeObjects(rebuilt) else { return .failed }
        DictationPasteboardOwner.remember(previousOwner, on: pasteboard)
        return .restored
    }
}

enum PasteboardRestore: Equatable { case restored, changed, failed }

struct PasteboardFailure: Error {
    let message: String
}

/// The token and change count prevent restoring over a newer user copy.
struct PasteboardTransaction {
    private static let tokenType = DictationPasteboardOwner.tokenType
    private static let transientType = DictationPasteboardOwner.transientType
    private let pasteboard: NSPasteboard
    private let snapshot: PasteboardSnapshot
    private let token: String
    private let temporaryChangeCount: Int

    static func begin(_ pasteboard: NSPasteboard, text: String) -> Result<PasteboardTransaction, PasteboardFailure> {
        guard let snapshot = PasteboardSnapshot.capture(pasteboard) else {
            return .failure(PasteboardFailure(message: "原剪贴板无法安全备份，未自动填入。"))
        }
        let token = UUID().uuidString
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
              item.setString(token, forType: tokenType),
              item.setData(Data(), forType: transientType) else {
            return .failure(PasteboardFailure(message: "无法准备粘贴内容，未自动填入。"))
        }
        guard pasteboard.changeCount == snapshot.changeCount else {
            return .failure(PasteboardFailure(message: "剪贴板内容已变化，未自动填入。"))
        }
        pasteboard.clearContents()
        let clearedCount = pasteboard.changeCount
        guard pasteboard.writeObjects([item]) else {
            let restoration = snapshot.restore(pasteboard, expectedChangeCount: clearedCount)
            let note = restoration == .restored ? "" : "原剪贴板可能未恢复，请检查。"
            return .failure(PasteboardFailure(message: "无法写入临时剪贴板，未自动填入。\(note)"))
        }
        let transaction = PasteboardTransaction(pasteboard: pasteboard, snapshot: snapshot,
                                                 token: token, temporaryChangeCount: pasteboard.changeCount)
        guard transaction.isOwned else {
            return .failure(PasteboardFailure(message: "剪贴板已被其他操作更新，未自动填入。"))
        }
        DictationPasteboardOwner.remember(token, on: pasteboard)
        return .success(transaction)
    }

    var isOwned: Bool {
        pasteboard.changeCount == temporaryChangeCount && pasteboard.string(forType: Self.tokenType) == token
    }

    func restoreIfOwned() -> PasteboardRestore {
        guard isOwned else { return .changed }
        return snapshot.restore(pasteboard, expectedChangeCount: temporaryChangeCount)
    }

    #if SPEAKORALLY_DEVELOPMENT
    static func markOwnedForTesting(_ board: NSPasteboard) -> Bool {
        guard let token = board.string(forType: tokenType), UUID(uuidString: token) != nil else { return false }
        DictationPasteboardOwner.remember(token, on: board)
        return true
    }
    #endif
}

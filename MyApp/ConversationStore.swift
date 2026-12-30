import Foundation

/// 保存する1つの会話
struct Conversation: Identifiable, Codable {
    var id = UUID()
    var title: String
    var updatedAt = Date()
    var messages: [ChatMessage]

    /// 最初の質問から、一覧に表示するタイトルを作る（長いときは30文字で切る）
    static func makeTitle(from messages: [ChatMessage]) -> String {
        guard let first = messages.first(where: { $0.isUser }) else { return "新しいチャット" }
        let text = first.text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return "画像についての質問" }
        return text.count > 30 ? String(text.prefix(30)) + "…" : text
    }
}

/// 会話を「Application Support/Conversations/<会話のID>.json」に1件ずつ保存する
struct ConversationStore {
    private let directory: URL

    init() {
        let base = URL.applicationSupportDirectory
        directory = base.appending(path: "Conversations", directoryHint: .isDirectory)
        // 保存先のフォルダがなければ作る
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// 保存済みの会話をすべて読み込み、新しい順に並べる
    func loadAll() -> [Conversation] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Conversation.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 会話を JSON にしてファイルに書き込む（同じ ID のファイルは上書き）
    func save(_ conversation: Conversation) {
        do {
            let data = try JSONEncoder().encode(conversation)
            try data.write(to: fileURL(for: conversation.id), options: .atomic)
        } catch {
            print("会話の保存に失敗: \(error)")
        }
    }

    /// 会話のファイルを削除する
    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: fileURL(for: id))
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }
}

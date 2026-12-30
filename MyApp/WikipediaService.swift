import Foundation

/// Wikipedia の使い方
nonisolated enum WikipediaMode: String, CaseIterable, Identifiable, Sendable {
    case off         // 使わない
    case appSearch   // A: 毎回アプリが検索する
    case modelTool   // B: AI が必要なときに検索する

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Wikipedia を使わない"
        case .appSearch: "毎回 Wikipedia で調べる"
        case .modelTool: "AI が必要なときに調べる"
        }
    }
}

/// 取得した記事の要約（Codable：会話と一緒に保存するため）
nonisolated struct WikiArticle: Identifiable, Hashable, Sendable, Codable {
    let title: String
    let extract: String
    let url: URL
    var id: URL { url }
}

/// 日本語版 Wikipedia の検索
nonisolated struct WikipediaService: Sendable {
    /// 1記事あたりの最大文字数（小さいモデルのコンテキストを圧迫しないよう短めに）
    var maxExtractLength = 600

    /// キーワードで検索し、上位の記事の冒頭要約を返す
    func search(_ query: String, limit: Int = 2) async throws -> [WikiArticle] {
        var components = URLComponents(string: "https://ja.wikipedia.org/w/api.php")!
        components.queryItems = [
            .init(name: "action", value: "query"),
            .init(name: "format", value: "json"),
            .init(name: "formatversion", value: "2"),
            // 全文検索の結果をそのまま記事として取得する
            .init(name: "generator", value: "search"),
            .init(name: "gsrsearch", value: query),
            .init(name: "gsrlimit", value: String(limit)),
            // 冒頭の要約（プレーンテキスト）と記事の URL を取得する
            .init(name: "prop", value: "extracts|info"),
            .init(name: "exintro", value: "1"),
            .init(name: "explaintext", value: "1"),
            .init(name: "exlimit", value: "5"),
            .init(name: "inprop", value: "url"),
        ]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        // Wikipedia API は User-Agent の指定を求めている
        request.setValue("MyChatApp/1.0 (on-device chat app)", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return (decoded.query?.pages ?? [])
            .sorted { ($0.index ?? 0) < ($1.index ?? 0) }   // 検索順に並べる
            .compactMap { page in
                guard let extract = page.extract, !extract.isEmpty,
                      let url = URL(string: page.fullurl ?? "") else { return nil }
                return WikiArticle(title: page.title,
                                   extract: String(extract.prefix(maxExtractLength)),
                                   url: url)
            }
    }

    /// モデルに渡すための参考情報テキスト
    static func contextText(for articles: [WikiArticle]) -> String {
        articles.enumerated()
            .map { index, article in "[\(index + 1)] \(article.title)\n\(article.extract)" }
            .joined(separator: "\n\n")
    }

    // API のレスポンスのうち、使う部分だけを定義する
    private struct Response: Decodable { let query: Query? }
    private struct Query: Decodable { let pages: [Page] }
    private struct Page: Decodable {
        let title: String
        let index: Int?
        let extract: String?
        let fullurl: String?
    }
}

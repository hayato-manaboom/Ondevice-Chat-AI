import SwiftUI
import os           // OSAllocatedUnfairLock（検索回数を数える）
import PhotosUI     // 写真ライブラリ
import CoreImage    // 画像を MLX に渡す
import MLX
import MLXLMCommon
import MLXVLM
import MLXHuggingFace
import HuggingFace
import Tokenizers

// MARK: - メッセージ

/// チャットの1つのメッセージ。Codable にして、JSON ファイルに保存できるようにしている
struct ChatMessage: Identifiable, Codable {
    var id = UUID()   // ファイルから読み戻すときに ID も復元できるよう、var にしている
    let isUser: Bool
    var text: String
    var imageData: Data? = nil   // 添付した画像（縮小済み）
    var thinking: String? = nil  // 回答の前に考えた内容
    var sources: [WikiArticle] = []   // 回答に使った Wikipedia の記事
}

// MARK: - ViewModel

@MainActor
@Observable
final class ChatViewModel {
    var messages: [ChatMessage] = []
    var inputText = ""
    var statusText = "モデルを読み込み中…"
    var isReady = false
    var isGenerating = false
    var attachedImageData: Data?   // 送信前の添付画像

    // 思考モードのオン・オフ。アプリを再起動しても設定が残るよう UserDefaults に保存する
    var isThinkingEnabled: Bool = UserDefaults.standard.bool(forKey: "thinkingEnabled") {
        didSet { UserDefaults.standard.set(isThinkingEnabled, forKey: "thinkingEnabled") }
    }

    // Wikipedia の使い方（初期設定はオフ＝完全オフライン）
    var wikipediaMode: WikipediaMode = .off

    // 保存した会話の一覧（新しい順）と、表示中の会話の ID
    //   currentConversationID が nil のときは、まだ一度も送信していない新しいチャット
    var conversations: [Conversation] = []
    var currentConversationID: UUID?

    // 会話を切り替えるたびに ChatSession を作り直すので、読み込んだモデルを覚えておく
    private var container: ModelContainer?
    private let store = ConversationStore()

    private var session: ChatSession?
    // 今のセッションに画像が含まれているか（画像を重ねて送ったときに、セッションを作り直すため）
    private var sessionHasImage = false
    // 生成中の処理。バックグラウンドに回ったときに止めるため、保持しておく
    private var generationTask: Task<Void, Never>?
    private let wikipedia = WikipediaService()

    /// モード B で、モデルに渡す検索ツールの定義（JSON Schema 形式）
    private static let wikipediaTool: ToolSpec = [
        "type": "function",
        "function": [
            "name": "search_wikipedia",
            "description": "日本語版Wikipediaで用語・人物・出来事・地名などを検索し、記事の要約を返す。最新の事実や固有名詞など、知らない・自信がない情報を調べるときに使う。",
            "parameters": [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "検索キーワード（例: エントロピー）",
                    ] as [String: any Sendable],
                ] as [String: any Sendable],
                "required": ["query"],
            ] as [String: any Sendable],
        ] as [String: any Sendable],
    ]

    init() {
        conversations = store.loadAll()   // 保存した会話を読み込む
        Task { await loadModel() }
    }

    /// アプリに同梱したモデルを読み込む
    func loadModel() async {
        do {
            // フォルダ参照ならサブフォルダ、そうでなければ config.json がある場所を使う
            let modelURL: URL? = Bundle.main.url(forResource: "gemma-4-e2b-it-4bit", withExtension: nil)
                ?? Bundle.main.url(forResource: "config", withExtension: "json")?.deletingLastPathComponent()
            guard let modelURL else {
                statusText = "エラー: モデルが見つかりません"
                return
            }

            #if os(iOS)
            // iPhone はメモリが少ないので、GPU のバッファキャッシュを小さく抑える
            Memory.cacheLimit = 20 * 1024 * 1024
            #endif

            // ローカルのフォルダを指定すると、ネットワークにアクセスせずに読み込む
            let configuration = ModelConfiguration(directory: modelURL)

            // MLX 内部（C++）のエラーでアプリが落ちないよう、Swift のエラーとして受け取る
            let container = try await withError {
                try await VLMModelFactory.shared.loadContainer(
                    from: #hubDownloader(),
                    using: #huggingFaceTokenizerLoader(),
                    configuration: configuration
                )
            }

            // モデルを保持しておき、ChatSession は makeSession で作る
            //   （読み込み中に保存した会話を開いていた場合は、その履歴から始める）
            self.container = container
            session = makeSession(history: messages)
            statusText = "準備完了"
            isReady = true
        } catch {
            statusText = "読み込みエラー: \(error)"
        }
    }

    /// 添付画像を縮小してからセットする
    func attachImage(_ data: Data) async {
        attachedImageData = await ImageDownsampler.downsample(data)
    }

    /// 入力を送信し、回答を1トークンずつ画面に流す
    func send() {
        let prompt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let imageData = attachedImageData
        // 画像だけでも送れるようにする
        guard isReady, !isGenerating, !prompt.isEmpty || imageData != nil else { return }

        // ChatSession は過去の画像も履歴として持ち続け、質問のたびにすべて処理し直す。
        // 同じチャットで画像を重ねるとメモリ不足で落ちるので、新しい画像を送るときは
        // それまでの会話を文字だけの履歴にしてセッションを作り直す（モデルが見る画像は常に最新の1枚）
        if imageData != nil, sessionHasImage {
            session = makeSession(history: messages)
        }
        guard let session else { return }
        if imageData != nil {
            sessionHasImage = true
        }

        // 新しいチャットで最初に送ったときに、会話の ID を決める
        if currentConversationID == nil {
            currentConversationID = UUID()
        }

        messages.append(ChatMessage(isUser: true, text: prompt, imageData: imageData))
        messages.append(ChatMessage(isUser: false, text: ""))
        let index = messages.count - 1
        inputText = ""
        attachedImageData = nil
        isGenerating = true

        // 画像を MLX に渡せる形にする
        var images: [UserInput.Image] = []
        if let imageData, let ciImage = CIImage(data: imageData) {
            images.append(.ciImage(ciImage))
        }
        let question = prompt.isEmpty ? "この画像について説明してください。" : prompt

        // 思考モードのオン・オフをチャットテンプレートに渡す
        //   true のとき、テンプレートがプロンプトの先頭に <|think|> を入れる
        session.additionalContext = ["enable_thinking": isThinkingEnabled]

        // モード B ならツールを登録する（それ以外のモードでは解除する）
        let mode = wikipediaMode
        configureTools(for: mode)

        // あとから止められるように、生成の処理を generationTask に保持しておく
        generationTask = Task {
            do {
                var effectivePrompt = question

                // モード A なら、送信前にアプリが検索して参考情報を付ける
                if mode == .appSearch, !prompt.isEmpty {
                    let articles = (try? await wikipedia.search(prompt)) ?? []
                    messages[index].sources = articles
                    if !articles.isEmpty {
                        effectivePrompt = """
                        以下は Wikipedia から取得した参考情報です。質問に関係があれば参考にして答えてください。関係がなければ無視してください。

                        \(WikipediaService.contextText(for: articles))

                        質問: \(question)
                        """
                    }
                }

                // 思考（reasoning）と回答（chunk）を分けて受け取る
                // モード B のツール呼び出しも、このループの中で自動的に処理される
                for try await event in session.streamDetails(to: effectivePrompt, images: images) {
                    if let reasoning = event.reasoning {
                        // 回答の前に考えている内容
                        messages[index].thinking = (messages[index].thinking ?? "") + reasoning
                    } else if let chunk = event.chunk {
                        // 回答本文
                        messages[index].text += chunk
                    }
                }
            } catch {
                // 止めたときは、途中までの回答をエラーで上書きしない
                if !Task.isCancelled {
                    messages[index].text = "エラー: \(error.localizedDescription)"
                }
            }
            isGenerating = false
            saveCurrentConversation()   // 回答が終わるたびに保存する
        }
    }

    /// モード B のときだけ、検索ツールをセッションに登録する
    private func configureTools(for mode: WikipediaMode) {
        guard let session else { return }
        guard mode == .modelTool else {
            session.tools = nil
            session.toolDispatch = nil
            session.instructions = nil
            return
        }

        // ツールの定義をモデルに渡す
        session.tools = [Self.wikipediaTool]

        // 小さいモデルはツールの説明だけでは呼ばないことが多いので、使う場面をはっきり指示する
        session.instructions = """
        知らない用語・人物・出来事・数値・固有名詞について少しでも自信がない場合は、推測で答えず、必ず search_wikipedia ツールで調べてから答えてください。
        一般的な計算や基本的な説明だけで答えられる場合は、ツールを使わなくて構いません。
        """

        // モデルがツールを呼んだときの処理。戻り値の文字列が、ツールの結果としてモデルに渡される
        let wikipedia = self.wikipedia
        let callCount = OSAllocatedUnfairLock(initialState: 0)
        session.toolDispatch = { call in
            guard call.function.name == "search_wikipedia" else {
                return "未対応のツールです: \(call.function.name)"
            }
            // 小さいモデルは検索を繰り返し続けることがあるので、1回の回答で3回までにする
            let count = callCount.withLock { $0 += 1; return $0 }
            guard count <= 3 else {
                return "検索回数の上限に達しました。これ以上ツールを使わず、ここまでの情報で回答してください。"
            }
            // モデルが指定した検索キーワードを取り出す
            let query: String = if case .string(let q) = call.function.arguments["query"] { q } else { "" }
            let articles = (try? await wikipedia.search(query)) ?? []
            return articles.isEmpty
                ? "「\(query)」に一致する Wikipedia 記事は見つかりませんでした。"
                : WikipediaService.contextText(for: articles)
        }
    }

    // MARK: バックグラウンドに回ったときの処理

    /// アプリが前面から外れたときに呼ぶ
    /// iPhone では、バックグラウンドのアプリは GPU を使えない。生成を続けたままだと
    /// 「Insufficient Permission (to submit GPU work from background)」で強制終了されるので、生成を止める
    func enterBackground() {
        #if os(iOS)
        generationTask?.cancel()   // 生成を止める（途中までの回答は残り、保存される）
        Memory.clearCache()        // 使っていない GPU のメモリを解放して、OS に終了されにくくする
        #endif
    }

    // MARK: 会話の保存と切り替え

    /// 新しいチャットを始める
    func newChat() {
        guard !isGenerating else { return }
        messages.removeAll()
        currentConversationID = nil
        session = makeSession(history: [])
    }

    /// 保存した会話を開き、その続きから話せるようにする
    func openConversation(_ id: UUID) {
        guard !isGenerating, id != currentConversationID,
              let conversation = conversations.first(where: { $0.id == id }) else { return }
        messages = conversation.messages
        currentConversationID = conversation.id
        session = makeSession(history: conversation.messages)
    }

    /// 会話を削除する。表示中の会話なら、新しいチャットに戻す
    func deleteConversation(_ id: UUID) {
        guard !isGenerating else { return }
        if id == currentConversationID {
            newChat()
        }
        conversations.removeAll { $0.id == id }
        store.delete(id)
    }

    /// 表示中の会話をファイルに保存し、一覧の先頭に移動する
    private func saveCurrentConversation() {
        guard let id = currentConversationID, !messages.isEmpty else { return }
        var conversation = conversations.first(where: { $0.id == id })
            ?? Conversation(id: id, title: Conversation.makeTitle(from: messages), messages: [])
        conversation.messages = messages
        conversation.updatedAt = Date()

        conversations.removeAll { $0.id == id }
        conversations.insert(conversation, at: 0)
        store.save(conversation)
    }

    /// 会話の履歴を渡して ChatSession を作る
    /// 画像はメモリを多く使うので、履歴には文字だけを渡す
    private func makeSession(history: [ChatMessage]) -> ChatSession? {
        guard let container else { return nil }
        sessionHasImage = false
        let chatHistory: [Chat.Message] = history.compactMap { message in
            if message.isUser {
                if !message.text.isEmpty { return .user(message.text) }
                // 画像だけを送った質問も、会話の流れが分かるように文字で残す
                return message.imageData != nil ? .user("（画像を送りました）") : nil
            }
            return message.text.isEmpty ? nil : .assistant(message.text)
        }
        return ChatSession(container, history: chatHistory)
    }
}

// MARK: - 画面

struct ContentView: View {
    // ViewModel はアプリ全体で1つだけ持ち、MyApp から受け取る
    @Bindable var viewModel: ChatViewModel
    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var showCamera = false
    // iPhone で、最初にチャット画面（一覧ではなく）を表示する
    @State private var compactColumn = NavigationSplitViewColumn.detail
    // アプリが前面にあるか、バックグラウンドに回ったかを知る
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // 左に会話の一覧、右にチャットを並べる（iPhone では画面を切り替えて表示）
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            ConversationList(viewModel: viewModel) {
                compactColumn = .detail   // 会話を選んだら、iPhone ではチャット画面に戻る
            }
        } detail: {
            chatView
        }
        // 前面から外れたら、生成を止める
        //   .background の通知はバックグラウンドに回ったあとに届くので、その直前の .inactive の時点で止める
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                viewModel.enterBackground()
            }
        }
    }

    // チャット画面
    private var chatView: some View {
        VStack(spacing: 0) {
            Text(viewModel.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.messages) { message in
                        MessageRow(message: message)
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)

            // 添付中の画像のプレビュー
            if let data = viewModel.attachedImageData {
                HStack {
                    ImageThumbnail(data: data, height: 80)
                    Button("削除", systemImage: "xmark.circle.fill") {
                        viewModel.attachedImageData = nil
                    }
                    .labelStyle(.iconOnly)
                    Spacer()
                }
                .padding(.horizontal)
            }

            HStack {
                // 写真ライブラリから選ぶ
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Image(systemName: "photo")
                }
                // ファイルから選ぶ
                Button("ファイル", systemImage: "folder") { showFileImporter = true }
                    .labelStyle(.iconOnly)
                #if os(iOS)
                // カメラで撮る（カメラがある端末だけ）
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("カメラ", systemImage: "camera") { showCamera = true }
                        .labelStyle(.iconOnly)
                }
                #endif

                // Wikipedia の使い方を選ぶメニュー
                //   選んだモードの名前を入力欄の横に出すと窮屈になるので、アイコンだけを表示する
                //   （オンのときはアイコンが色付きになる。どのモードかはメニューを開くとチェックで分かる）
                Menu {
                    Picker("Wikipedia", selection: $viewModel.wikipediaMode) {
                        ForEach(WikipediaMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: "globe")
                        .foregroundStyle(viewModel.wikipediaMode == .off ? Color.secondary : Color.accentColor)
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Wikipedia の使い方")

                // 思考モードのオン・オフ（オンのときボタンが強調表示される）
                Toggle(isOn: $viewModel.isThinkingEnabled) {
                    Image(systemName: "brain")
                }
                .toggleStyle(.button)
                .help("思考モード")

                TextField("メッセージを入力", text: $viewModel.inputText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { viewModel.send() }
                Button("送信") { viewModel.send() }
                    .disabled(!viewModel.isReady || viewModel.isGenerating)
            }
            .padding()
        }
        // 新しいチャットを始めるボタン
        .toolbar {
            Button("新しいチャット", systemImage: "square.and.pencil") {
                viewModel.newChat()
            }
            .disabled(viewModel.messages.isEmpty || viewModel.isGenerating)
        }
        // 写真ライブラリで選ばれたら、データを読み込んで縮小する
        .onChange(of: photoItem) {
            guard let item = photoItem else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await viewModel.attachImage(data)
                }
                photoItem = nil
            }
        }
        // ファイルから選ぶ
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            // サンドボックスの外のファイルなので、読む間だけアクセス権をもらう
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            Task { await viewModel.attachImage(data) }
        }
        // ドラッグ＆ドロップ（Mac や iPad で便利）
        .dropDestination(for: Data.self) { items, _ in
            guard let data = items.first else { return false }
            Task { await viewModel.attachImage(data) }
            return true
        }
        #if os(iOS)
        // カメラを画面全体で表示する
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { data in
                Task { await viewModel.attachImage(data) }
            }
            .ignoresSafeArea()
        }
        #endif
    }
}

// MARK: - 1つのメッセージ

struct MessageRow: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.isUser { Spacer(minLength: 40) }

            if message.isUser {
                VStack(alignment: .trailing, spacing: 6) {
                    // 送った画像を表示する
                    if let data = message.imageData {
                        ImageThumbnail(data: data, height: 160)
                    }
                    if !message.text.isEmpty {
                        // ユーザーの入力はそのまま表示する
                        Text(message.text)
                            .padding(10)
                            .background(Color.accentColor.opacity(0.2), in: .rect(cornerRadius: 12))
                            .textSelection(.enabled)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    // 考えた内容を折りたたんで表示する
                    if let thinking = message.thinking, !thinking.isEmpty {
                        DisclosureGroup(message.text.isEmpty ? "考えています…" : "思考プロセス") {
                            Text(thinking)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    // AI の回答は Markdown と数式を変換して表示する
                    // 考えている最中（回答がまだ空）は表示しない
                    if !message.text.isEmpty || (message.thinking ?? "").isEmpty {
                        MarkdownView(text: message.text.isEmpty ? "…" : message.text)
                    }
                    // 回答に使った記事へのリンク（出典）
                    ForEach(message.sources) { article in
                        Link(article.title, destination: article.url)
                            .font(.caption)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 12))
            }

            if !message.isUser { Spacer(minLength: 40) }
        }
    }
}

// MARK: - 画像のサムネイル（iOS と macOS の両方に対応）

struct ImageThumbnail: View {
    let data: Data
    let height: CGFloat

    var body: some View {
        #if canImport(UIKit)
        if let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(height: height)
                .clipShape(.rect(cornerRadius: 10))
        }
        #else
        if let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(height: height)
                .clipShape(.rect(cornerRadius: 10))
        }
        #endif
    }
}

// MARK: - カメラ（iPhone のみ）

#if os(iOS)
/// カメラで写真を撮影し、JPEG データとして返す
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(parent: CameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.8) {
                parent.onCapture(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif

// MARK: - 保存した会話の一覧

struct ConversationList: View {
    let viewModel: ChatViewModel
    /// 会話を選んだときの処理（iPhone でチャット画面に戻る）
    let onSelect: () -> Void

    var body: some View {
        // 選ばれている行を、表示中の会話の ID と結び付ける
        List(selection: Binding(
            get: { viewModel.currentConversationID },
            set: { id in
                // iPhone で「‹ 履歴」を押して一覧に戻ると、選択が解除されて nil が届く。
                // このときはチャット画面に戻さない（戻すと、一覧がすぐに閉じてしまう）
                guard let id else { return }
                viewModel.openConversation(id)
                onSelect()
            }
        )) {
            // 一覧の一番上に「新しいチャット」を置く（iPhone でも履歴の画面から始められる）
            Button {
                viewModel.newChat()
                onSelect()   // iPhone では、そのままチャット画面に移る
            } label: {
                Label("新しいチャット", systemImage: "square.and.pencil")
            }

            ForEach(viewModel.conversations) { conversation in
                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.title)
                        .lineLimit(1)
                    Text(conversation.updatedAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .tag(conversation.id)
                // Mac は右クリック、iPhone は長押しで削除
                .contextMenu {
                    Button("削除", systemImage: "trash", role: .destructive) {
                        viewModel.deleteConversation(conversation.id)
                    }
                }
                // iPhone は左にスワイプでも削除できる
                .swipeActions {
                    Button("削除", systemImage: "trash", role: .destructive) {
                        viewModel.deleteConversation(conversation.id)
                    }
                }
            }
        }
        .disabled(viewModel.isGenerating)   // 回答の生成中は切り替えられないようにする
        .overlay {
            if viewModel.conversations.isEmpty {
                ContentUnavailableView(
                    "保存された会話はありません",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("チャットは自動で保存されます")
                )
                .allowsHitTesting(false)   // 上の「新しいチャット」ボタンを押せるように、タップを素通りさせる
            }
        }
        .navigationTitle("履歴")
    }
}

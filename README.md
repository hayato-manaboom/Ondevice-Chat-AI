# Ondevice Chat AI

Google の AI モデル **Gemma 4** をアプリに同梱し、**インターネットにつながなくても iPhone / Mac の中だけで動く** AI チャットアプリです。会話の内容が端末の外に出ることはなく、API 料金もかかりません。

モデルは Hugging Face で公開されている [mlx-community/gemma-4-e2b-it-4bit](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit)（Apple シリコン向けに 4bit 量子化された E2B モデル、約 3.5GB）を使い、[mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) で端末上で推論します。

## できること

- **チャット**：回答は1文字ずつ表示されます
- **Markdown と数式の表示**：見出し・箇条書き・表・太字と、LaTeX の数式（`$\frac{1}{2}$` など）を読みやすく表示します
- **画像の読み込み**：写真ライブラリ・カメラ（iPhone）・ファイル・ドラッグ＆ドロップで画像を渡して質問できます
- **思考モード**：🧠 をオンにすると、回答の前に考えてから答えます
- **Wikipedia で外部検索**：🌐 から3つのモードを選べます
  - オフ（初期設定）：完全オフライン
  - 毎回 Wikipedia で調べる：送信前にアプリが検索し、参考情報として渡します
  - AI が必要なときに調べる：AI が必要だと判断したときだけ検索します（Tool Calling）
- **会話の保存**：会話は自動で保存され、履歴から開くと続きから話せます

## 動作環境

- Xcode 27.2
- iOS 27.2 / macOS 27.2 以降
- iPhone 15 Pro Max・iOS 27 で動作確認
- Apple シリコンの Mac でも動きます
- **iOS シミュレーターでは動きません**（MLX が必要とする GPU の機能がシミュレーターにないため）。Mac か iPhone の実機で実行してください

## 使い方

### ① モデルをダウンロードする

モデル（約 3.5GB）は GitHub に置けないため、このリポジトリには含まれていません。リポジトリのフォルダで次のコマンドを実行し、Python でダウンロードします。

```sh
# CLI をインストール
python3 -m pip install -U "huggingface_hub[cli]"

# リポジトリをまとめてダウンロード
hf download mlx-community/gemma-4-e2b-it-4bit \
  --local-dir MyApp/Resources/gemma-4-e2b-it-4bit
```

次のように8つのファイルが入っていれば OK です。

```
MyApp/
└── Resources/
    └── gemma-4-e2b-it-4bit/
        ├── config.json                    … モデルの設計図
        ├── generation_config.json         … 文章生成のデフォルト設定
        ├── processor_config.json          … 画像・動画・音声の前処理設定
        ├── model.safetensors              … 重み本体（3.3GB）
        ├── model.safetensors.index.json   … 重みの目次
        ├── tokenizer.json                 … 語彙と分割ルール（31MB）
        ├── tokenizer_config.json          … 特殊トークンの定義
        └── chat_template.jinja            … 会話をプロンプトに変換するテンプレート
```

### ② プロジェクトを開いて署名を設定する

1. `Untitled Project.xcodeproj` を Xcode で開く（パッケージは自動でダウンロードされます）
2. 左のナビゲータで、一番上のプロジェクト（青いアイコン）をクリックする
3. TARGETS の下の **MyApp** を選び、**Signing & Capabilities** タブを開く
4. **Team** で自分の Apple アカウントを選ぶ
5. **Bundle Identifier** を、世界で重複しない名前に変える（例：`com.自分の名前.OndeviceChatAI`）

Bundle Identifier が初期値（`com.example.OndeviceChatAI`）のままだと登録できず、次のエラーでビルドできません。

```
Failed Registering Bundle Identifier
Provisioning profile "iOS Team Provisioning Profile: *" doesn't include the Increased Memory Limit capability.
```

### ③ 実行する

1. Xcode の上部で、実行先に **My Mac** か、ケーブルでつないだ **iPhone** を選ぶ
2. **⌘R** でビルドして実行する
3. 画面上部が「準備完了」になったら、メッセージを送ってみる

初回のビルドはライブラリの準備に数分かかります。iPhone へのインストールでは、3.4GB のモデルも転送するので、さらに数分かかります。

## 設定済みの項目

このリポジトリでは、次の設定をすでに入れてあります。自分で新しく作る場合は、同じ設定が必要です。

- **パッケージ**：`mlx-swift-lm`（MLXVLM、MLXLMCommon、MLXHuggingFace）と `swift-transformers`（Tokenizers）
- **Increased Memory Limit**：iPhone でメモリの上限を引き上げる設定。これがないと、モデルの読み込み中に `EXC_RESOURCE (RESOURCE_TYPE_MEMORY ...)` で落ちます
- **カメラの使用目的**（Privacy - Camera Usage Description）：これがないと、カメラのボタンを押した瞬間に落ちます
- **Mac での通信の許可**（`ENABLE_OUTGOING_NETWORK_CONNECTIONS`）：Wikipedia の検索に必要です

## ファイル構成

```
MyApp/
├── MyApp.swift              … アプリの入り口
├── ContentView.swift        … 画面と ViewModel（読み込み・送信・画像・思考モード・Wikipedia・会話の保存）
├── LaTeXFormatter.swift     … LaTeX の数式を Unicode の文字に変換
├── MarkdownView.swift       … 日本語の太字が崩れない Markdown 表示
├── ImageDownsampler.swift   … 画像を長辺 1024px に縮小（iPhone でメモリ不足を防ぐ）
├── WikipediaService.swift   … 日本語版 Wikipedia の検索
├── ConversationStore.swift  … 会話を JSON ファイルで保存・読み込み・削除
├── MyApp.entitlements       … Increased Memory Limit
└── Resources/               … モデルを置く場所（Git の管理外）
```

## 工夫している点

- **画像は長辺 1024px に縮小**してからモデルに渡します。iPhone の写真をそのまま使うと、メモリの上限を超えて落ちるためです
- **同じチャットで画像を重ねて送ると**、それまでの会話を文字だけの履歴にしてセッションを作り直します。ライブラリは過去の画像も毎回処理し直すため、画像が増えるとメモリ不足で落ちるからです（モデルが見る画像は常に最新の1枚です）
- **アプリが前面から外れたら回答の生成を止めます**。iPhone ではバックグラウンドのアプリが GPU を使えず、生成を続けると強制終了されるためです。途中までの回答は残り、保存されます
- **モデルは1回だけ読み込みます**。Mac や iPad で複数のウインドウを開いても、モデルを二重に読み込まないようにしています
- **会話の履歴には文字だけを渡します**。保存した会話を開き直すとき、過去の画像までモデルに渡すとメモリを大きく使うためです

## 困ったときは

- **「Unable to resolve module dependency: 'MLX'」と出る**：パッケージがアプリにつながっていません。TARGETS → MyApp → General の Frameworks, Libraries, and Embedded Content に、上の4つがあるか確認し、Product → Clean Build Folder をしてからビルドし直してください
- **「エラー: モデルが見つかりません」と表示される**：① のモデルが `MyApp/Resources/gemma-4-e2b-it-4bit/` にあるか確認してください
- **読み込み中にエラーになる**：ダウンロードが途中で切れている可能性があります。`model.safetensors` が約 3.3GB あるか確認してください
- **シミュレーターで「Dispatch Threads with Non-Uniform Threadgroup Size is not supported」と出る**：シミュレーターでは動きません。実機で実行してください

## 既知の課題

- モデルの読み込み中（起動直後）にアプリをバックグラウンドに回すと、iPhone では落ちることがあります
- 画像について続けて質問した場合でも、新しい画像を送ると、それより前の画像はモデルから見えなくなります（文字の会話は覚えています）

## ライセンス

- このリポジトリのコードは [MIT License](LICENSE) です。誰でも自由に使用・改変・再配布できます
- モデル（Gemma 4）は含まれていません。モデルの利用には [Gemma Terms of Use](https://ai.google.dev/gemma/terms) が適用されます

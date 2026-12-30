import SwiftUI

@main
struct MyApp: App {
    // モデルは約 3.4GB あるので、ウインドウをいくつ開いても1回だけ読み込むよう、
    // ViewModel はアプリ全体で1つだけ持つ（Mac や iPad では複数のウインドウを開けるため）
    @State private var viewModel = ChatViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
        }
    }
}

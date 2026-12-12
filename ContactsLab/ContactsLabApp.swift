import SwiftUI

@main
struct ContactsLabApp: App {
    /// Одна вью-модель на всё приложение: она живёт вместе с процессом,
    /// поэтому переживает поворот экрана и переходы между экранами.
    @State private var viewModel = ContactsViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
        }
    }
}

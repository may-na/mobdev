import SwiftUI

struct ChatImage: View {
    @EnvironmentObject var store: ChatStore
    let path: String
    let full: Bool
    @State private var picture: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFit().accessibilityLabel(L("Картинка"))
            } else if failed {
                VStack {
                    Text(L("Не удалось загрузить картинку"))
                    if full { Button(L("Повторить")) { attempt += 1 } }
                }
            } else { ProgressView().accessibilityLabel(L("Загрузка картинки")) }
        }
        .task(id: attempt) {
            failed = false
            do { picture = try await store.image(path, full: full) }
            catch { failed = true }
        }
    }
}

struct PhotoViewer: View {
    @Environment(\.dismiss) var dismiss
    let path: String
    @State private var zoom: CGFloat = 1
    @GestureState private var gestureZoom: CGFloat = 1
    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    ChatImage(path: path, full: true)
                        .frame(width: geo.size.width * min(5, max(1, zoom * gestureZoom)),
                               height: geo.size.height * min(5, max(1, zoom * gestureZoom)))
                }
                .simultaneousGesture(MagnifyGesture()
                    .updating($gestureZoom) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = min(5, max(1, zoom * $0.magnification)) })
            }
            .navigationTitle(L("Картинка")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Закрыть")) { dismiss() } } }
        }
    }
}

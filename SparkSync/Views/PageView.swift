import SwiftUI

struct PageView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var confirmDelete = false
    @State private var savedToPhotos = false

    private var page: Page? { library.pages.first { $0.id == id } }

    var body: some View {
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geometry.size.width * min(max(zoom * pinch, 1), 5))
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .gesture(MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { zoom = min(max(zoom * $0.magnification, 1), 5) })
        .navigationTitle(page?.date.formatted(date: .abbreviated, time: .shortened) ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let page {
                ToolbarItemGroup(placement: .bottomBar) {
                    ShareLink(item: library.pdfURL(page))
                    Spacer()
                    Button("Save to Photos", systemImage: "square.and.arrow.down") {
                        Task {
                            guard await PhotoSaver.requestAccess() else {
                                library.problem = "Allow Yazçiz! to add photos in the iPhone's Settings."
                                return
                            }
                            if await library.saveToPhotos(page) { savedToPhotos = true }
                        }
                    }
                    .sensoryFeedback(.success, trigger: savedToPhotos) { _, new in new }
                    Spacer()
                    Button("Rotate", systemImage: "rotate.right") { library.rotate(page) }
                    Spacer()
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .confirmationDialog("Delete this page?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Page", role: .destructive) {
                if let page { library.delete(page) }
                dismiss()
            }
        } message: {
            Text("It's no longer on the Spark, so this can't be undone.")
        }
        .alert("Saved to Photos", isPresented: $savedToPhotos) { Button("OK") {} }
        .task(id: page) {
            guard let page else { return }
            let store = library.store
            image = await Task.detached {
                InkRenderer.image(store.strokes(of: page), layout: PageLayout(quarterTurns: page.quarterTurns), width: 2200)
            }.value
        }
    }
}

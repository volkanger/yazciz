import SwiftUI

@main
struct SparkSyncApp: App {
    @State private var library: Library
    @State private var spark: SparkCentral

    init() {
        let library = Library()
        let spark = SparkCentral()
        spark.onPage = { try library.add($0) }
        _library = State(initialValue: library)
        _spark = State(initialValue: spark)
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .environment(spark)
        }
    }
}

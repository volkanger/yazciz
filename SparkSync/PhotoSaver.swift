import Photos

/// Adds images to the Photos library. Needs add-only access, so Yazçiz! can't see any photos.
/// Not tied to the main actor: Photos runs the change block on its own queue.
enum PhotoSaver {
    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    static func save(png: Data, date: Date) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = date
            request.addResource(with: .photo, data: png, options: nil)
        }
    }
}

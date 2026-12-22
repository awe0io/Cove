import Photos

/// 原文件原样存进系统相册，不转码。只要“添加”权限，读不到用户的照片。
enum PhotoSaver {
    enum Failure: Error { case denied }

    static func save(_ url: URL, isVideo: Bool) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Failure.denied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
        }
    }
}

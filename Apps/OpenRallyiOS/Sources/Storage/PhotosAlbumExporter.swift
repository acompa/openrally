import Foundation
import Photos

public enum PhotosAlbumExportError: LocalizedError, Sendable {
    case permissionDenied
    case fileMissing(String)
    case albumCreationFailed
    case assetCreationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Photos permission is required to save videos to the OpenRally album."
        case let .fileMissing(path):
            return "Video file not found at \(path)."
        case .albumCreationFailed:
            return "Could not create or locate the OpenRally Photos album."
        case let .assetCreationFailed(message):
            return "Failed to save video to Photos: \(message)"
        }
    }
}

/// Real `PHPhotoLibrary` exporter creating/finding the `OpenRally` album and persisting raw & sliced videos.
public actor PhotosAlbumExporter {
    public static let albumTitle = "OpenRally"

    public init() {}

    public func ensureAuthorization() async throws {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch current {
        case .authorized, .limited:
            return
        case .notDetermined:
            let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard granted == .authorized || granted == .limited else {
                throw PhotosAlbumExportError.permissionDenied
            }
        default:
            throw PhotosAlbumExportError.permissionDenied
        }
    }

    /// Saves a `.mov` / `.mp4` file into the dedicated `OpenRally` Photos album and returns its asset identifier.
    @discardableResult
    public func saveVideo(at fileURL: URL) async throws -> String {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw PhotosAlbumExportError.fileMissing(fileURL.lastPathComponent)
        }

        try await ensureAuthorization()
        let album = try await findOrCreateAlbum(named: Self.albumTitle)
        let albumLocalIdentifier = album.localIdentifier

        return try await withCheckedThrowingContinuation { continuation in
            final class IdentifierBox: @unchecked Sendable {
                var value: String?
            }
            let idBox = IdentifierBox()

            PHPhotoLibrary.shared().performChanges({
                guard let assetRequest = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL),
                      let placeholder = assetRequest.placeholderForCreatedAsset
                else {
                    return
                }
                idBox.value = placeholder.localIdentifier

                let fetchResult = PHAssetCollection.fetchAssetCollections(
                    withLocalIdentifiers: [albumLocalIdentifier],
                    options: nil
                )
                if let collection = fetchResult.firstObject,
                   let albumChangeRequest = PHAssetCollectionChangeRequest(for: collection)
                {
                    albumChangeRequest.addAssets([placeholder] as NSArray)
                }
            }, completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: PhotosAlbumExportError.assetCreationFailed(error.localizedDescription))
                } else if success, let assetID = idBox.value {
                    continuation.resume(returning: assetID)
                } else {
                    continuation.resume(throwing: PhotosAlbumExportError.assetCreationFailed("Unknown Photos error."))
                }
            })
        }
    }

    private func findOrCreateAlbum(named title: String) async throws -> PHAssetCollection {
        if let existing = fetchAlbum(named: title) {
            return existing
        }

        let createdIdentifier: String = try await withCheckedThrowingContinuation { continuation in
            final class IdentifierBox: @unchecked Sendable {
                var value: String?
            }
            let idBox = IdentifierBox()

            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                idBox.value = request.placeholderForCreatedAssetCollection.localIdentifier
            }, completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: PhotosAlbumExportError.assetCreationFailed(error.localizedDescription))
                } else if success, let id = idBox.value {
                    continuation.resume(returning: id)
                } else {
                    continuation.resume(throwing: PhotosAlbumExportError.albumCreationFailed)
                }
            })
        }

        let result = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [createdIdentifier], options: nil)
        guard let collection = result.firstObject else {
            throw PhotosAlbumExportError.albumCreationFailed
        }
        return collection
    }

    private func fetchAlbum(named title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }
}

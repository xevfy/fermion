import Foundation
import UIKit
import Postbox
import SwiftSignalKit
import TelegramCore
import Photos
import Display
import UniformTypeIdentifiers
import DeviceAccess
import AccountContext
import LegacyComponents

public enum FetchMediaDataState {
    case progress(Float)
    case data(EngineMediaResource.ResourceData)
}

public func fetchMediaData(context: AccountContext, userLocation: MediaResourceUserLocation, customUserContentType: MediaResourceUserContentType? = nil, mediaReference: AnyMediaReference, forceVideo: Bool = false) -> Signal<(FetchMediaDataState, Bool), NoError> {
    return fetchMediaDataWithErrors(context: context, userLocation: userLocation, customUserContentType: customUserContentType, mediaReference: mediaReference, forceVideo: forceVideo)
    |> `catch` { _ in .complete() }
}

private func fetchMediaDataWithErrors(context: AccountContext, userLocation: MediaResourceUserLocation, customUserContentType: MediaResourceUserContentType?, mediaReference: AnyMediaReference, forceVideo: Bool = false) -> Signal<(FetchMediaDataState, Bool), FetchResourceError> {
    var resource: TelegramMediaResource?
    var isImage = true
    var fileExtension: String?
    var userContentType: MediaResourceUserContentType = .other
    if let image = mediaReference.media as? TelegramMediaImage {
        userContentType = .image
        if let video = image.videoRepresentations.last, forceVideo {
            resource = video.resource
            isImage = false
        } else if let representation = largestImageRepresentation(image.representations) {
            resource = representation.resource
        }
    } else if let file = mediaReference.media as? TelegramMediaFile {
        userContentType = MediaResourceUserContentType(file: file)
        resource = file.resource
        if file.isVideo || file.mimeType.hasPrefix("video/") {
            isImage = false
        }
        let maybeExtension = ((file.fileName ?? "") as NSString).pathExtension
        if !maybeExtension.isEmpty {
            fileExtension = maybeExtension
        }
    } else if let webpage = mediaReference.media as? TelegramMediaWebpage, case let .Loaded(content) = webpage.content {
        if let file = content.file {
            resource = file.resource
            if file.isVideo {
                isImage = false
            }
        } else if let image = content.image {
            if let representation = largestImageRepresentation(image.representations) {
                resource = representation.resource
            }
        }
    }
    if let customUserContentType {
        userContentType = customUserContentType
    }

    if let resource = resource {
        let engineResource = EngineMediaResource(resource)
        let fetchedData: Signal<FetchMediaDataState, FetchResourceError> = Signal { subscriber in
            let fetched = context.engine.resources.fetch(
                reference: mediaReference.resourceReference(resource),
                userLocation: userLocation,
                userContentType: userContentType
            ).start(error: { error in
                subscriber.putError(error)
            })
            let status = context.engine.resources.status(resource: engineResource).start(next: { status in
                switch status {
                    case .Local:
                        subscriber.putNext(.progress(1.0))
                    case .Remote:
                        subscriber.putNext(.progress(0.0))
                    case let .Fetching(_, progress):
                        subscriber.putNext(.progress(progress))
                    case let .Paused(progress):
                        subscriber.putNext(.progress(progress))
                }
            })
            let data = context.engine.resources.data(
                resource: engineResource,
                pathExtension: fileExtension,
                waitUntilFetchStatus: true
            ).start(next: { next in
                subscriber.putNext(.data(next))
            }, completed: {
                subscriber.putCompletion()
            })
            return ActionDisposable {
                fetched.dispose()
                status.dispose()
                data.dispose()
            }
        }
        return fetchedData
        |> map { data in
            return (data, isImage)
        }
    } else {
        return .fail(.generic)
    }
}

private enum CameraRollPreparation {
    case progress(Float)
    case ready(main: EngineMediaResource.ResourceData, pairedVideo: EngineMediaResource.ResourceData?, isImage: Bool)
}

/// A value of 1 is emitted only after Photos confirms the write.
public func saveToCameraRoll(context: AccountContext, userLocation: MediaResourceUserLocation, customUserContentType: MediaResourceUserContentType? = nil, mediaReference: AnyMediaReference, video: AnyMediaReference? = nil, canWrite: (() -> Signal<Bool, NoError>)? = nil) -> Signal<Float, NoError> {
    let mediaData = fetchMediaDataWithErrors(context: context, userLocation: userLocation, customUserContentType: customUserContentType, mediaReference: mediaReference)
    let videoData: Signal<FetchMediaDataState?, FetchResourceError>
    if let video {
        videoData = fetchMediaDataWithErrors(context: context, userLocation: userLocation, customUserContentType: customUserContentType, mediaReference: video)
        |> map { state, _ in
            return state
        }
        |> map(Optional.init)
    } else {
        videoData = .single(nil)
    }

    return combineLatest(
        queue: Queue.mainQueue(),
        mediaData,
        videoData
    )
    |> mapToSignal { media, videoState -> Signal<CameraRollPreparation, FetchResourceError> in
        let (state, isImage) = media
        let pairedVideo: EngineMediaResource.ResourceData?
        if let videoState {
            switch videoState {
            case let .progress(value):
                return .single(.progress(value * 0.95))
            case let .data(data):
                guard data.isComplete else {
                    return .complete()
                }
                pairedVideo = data
            }
        } else {
            pairedVideo = nil
        }
        switch state {
        case let .progress(value):
            return .single(.progress(pairedVideo == nil ? value : 0.95 + 0.05 * value))
        case let .data(data):
            guard data.isComplete else {
                return .complete()
            }
            return .single(.ready(main: data, pairedVideo: pairedVideo, isImage: isImage))
        }
    }
    |> take(until: { preparation in
        let isReady: Bool
        if case .ready = preparation {
            isReady = true
        } else {
            isReady = false
        }
        return SignalTakeAction(passthrough: true, complete: isReady)
    })
    |> `catch` { _ -> Signal<CameraRollPreparation, NoError> in .complete() }
    |> mapToSignal { preparation -> Signal<Float, NoError> in
        switch preparation {
        case let .progress(value):
            return .single(min(0.99, value))
        case let .ready(main, pairedVideo, isImage):
            return writeMediaToCameraRoll(context: context, main: main, pairedVideo: pairedVideo, isImage: isImage, canWrite: canWrite)
        }
    }
}

private func writeMediaToCameraRoll(context: AccountContext, main: EngineMediaResource.ResourceData, pairedVideo: EngineMediaResource.ResourceData?, isImage: Bool, canWrite: (() -> Signal<Bool, NoError>)?) -> Signal<Float, NoError> {
    return Signal { subscriber in
        let cancelled = Atomic(value: false)
        let validation = MetaDisposable()
        let finish: (Bool) -> Void = { success in
            if success {
                subscriber.putNext(1.0)
            }
            subscriber.putCompletion()
        }
        DeviceAccess.authorizeAccess(to: .mediaLibrary(.save), presentationData: context.sharedContext.currentPresentationData.with { $0 }, present: { c, a in
            if !cancelled.with({ $0 }) {
                context.sharedContext.presentGlobalController(c, a)
            }
        }, openSettings: context.sharedContext.applicationBindings.openSettings, { authorized in
            guard authorized else {
                Queue.mainQueue().justDispatch { finish(false) }
                return
            }
            guard !cancelled.with({ $0 }) else { return }
            validation.set(((canWrite?() ?? .single(true))
            |> take(1)).start(next: { allowed in
                guard allowed else {
                    finish(false)
                    return
                }
                Queue.concurrentDefaultQueue().async {
                    commitCameraRollAsset(main: main, pairedVideo: pairedVideo, isImage: isImage, isCancelled: { cancelled.with { $0 } }, completion: finish)
                }
            }))
        })
        return ActionDisposable {
            let _ = cancelled.swap(true)
            validation.dispose()
        }
    }
}

private func commitCameraRollAsset(main: EngineMediaResource.ResourceData, pairedVideo: EngineMediaResource.ResourceData?, isImage: Bool, isCancelled: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
    guard !isCancelled() else {
        completion(false)
        return
    }

    var photoData: Data?
    if isImage {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: main.path), options: .mappedIfSafe) else {
            completion(false)
            return
        }
        photoData = data
    }

    if let photoData, pairedVideo == nil {
        PHPhotoLibrary.shared().performChanges({
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: photoData, options: nil)
        }, completionHandler: { success, _ in completion(success) })
        return
    }

    let videoFile = TempBox.shared.tempFile(fileName: "video.mp4")
    let sourcePath = pairedVideo?.path ?? main.path
    if (try? FileManager.default.linkItem(atPath: sourcePath, toPath: videoFile.path)) == nil {
        do {
            try FileManager.default.copyItem(atPath: sourcePath, toPath: videoFile.path)
        } catch {
            TempBox.shared.dispose(videoFile)
            completion(false)
            return
        }
    }
    let videoURL = URL(fileURLWithPath: videoFile.path)
    if let photoData {
        let id = UUID().uuidString
        guard let taggedPhoto = addAssetIdentifierToJPEG(photoData, assetIdentifier: id) else {
            TempBox.shared.dispose(videoFile)
            completion(false)
            return
        }
        let taggedVideo = TempBox.shared.tempFile(fileName: "paired.mov")
        let taggedVideoURL = URL(fileURLWithPath: taggedVideo.path)
        addAssetIdentifierToVideo(inputURL: videoURL, outputURL: taggedVideoURL, assetIdentifier: id) { success in
            TempBox.shared.dispose(videoFile)
            guard success, !isCancelled() else {
                TempBox.shared.dispose(taggedVideo)
                completion(false)
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: taggedPhoto, options: nil)
                request.addResource(with: .pairedVideo, fileURL: taggedVideoURL, options: nil)
            }, completionHandler: { success, _ in
                TempBox.shared.dispose(taggedVideo)
                completion(success)
            })
        }
    } else {
        guard !isCancelled() else {
            TempBox.shared.dispose(videoFile)
            completion(false)
            return
        }
        PHPhotoLibrary.shared().performChanges({
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: videoURL, options: nil)
        }, completionHandler: { success, _ in
            TempBox.shared.dispose(videoFile)
            completion(success)
        })
    }
}

public func copyToPasteboard(context: AccountContext, userLocation: MediaResourceUserLocation, mediaReference: AnyMediaReference) -> Signal<Void, NoError> {
    return fetchMediaData(context: context, userLocation: userLocation, mediaReference: mediaReference)
    |> mapToSignal { state, isImage -> Signal<Void, NoError> in
        if case let .data(data) = state, data.isComplete {
            return Signal<Void, NoError> { subscriber in
                let pasteboard = UIPasteboard.general

                if mediaReference.media is TelegramMediaImage {
                    if let fileData = try? Data(contentsOf: URL(fileURLWithPath: data.path), options: .mappedIfSafe) {
                        pasteboard.setData(fileData, forPasteboardType: UTType.jpeg.identifier)
                    }
                }
                subscriber.putNext(Void())
                subscriber.putCompletion()

                return EmptyDisposable
            }
        } else {
            return .complete()
        }
    }
    |> mapToSignal { _ -> Signal<Void, NoError> in return .complete() }
}

private func addAssetIdentifierToJPEG(_ imageData: Data, assetIdentifier: String) -> Data? {
    guard let source = CGImageSourceCreateWithData(imageData as CFData, nil), let uti = CGImageSourceGetType(source), let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
    }

    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(mutableData, uti, 1, nil) else {
        return nil
    }

    var metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]

    var maker = metadata[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] ?? [:]
    maker["17"] = assetIdentifier
    metadata[kCGImagePropertyMakerAppleDictionary as String] = maker

    CGImageDestinationAddImage(destination, cgImage, metadata as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        return nil
    }

    return mutableData as Data
}

private func addAssetIdentifierToVideo(inputURL: URL, outputURL: URL, assetIdentifier: String, completion: @escaping (Bool) -> Void) {
    let asset = AVAsset(url: inputURL)

    guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
        completion(false)
        return
    }

    let identifierItem = AVMutableMetadataItem()
    identifierItem.keySpace = .quickTimeMetadata
    identifierItem.key = AVMetadataKey.quickTimeMetadataKeyContentIdentifier as NSString
    identifierItem.value = assetIdentifier as NSString

    let stillImageTimeItem = AVMutableMetadataItem()
    let keyStillImageTime = "com.apple.quicktime.still-image-time"
    let keySpaceQuickTimeMetadata = "mdta"
    stillImageTimeItem.key = keyStillImageTime as (NSCopying & NSObjectProtocol)?
    stillImageTimeItem.keySpace = AVMetadataKeySpace(rawValue: keySpaceQuickTimeMetadata)
    stillImageTimeItem.value = 0 as (NSCopying & NSObjectProtocol)?
    stillImageTimeItem.dataType = "com.apple.metadata.datatype.int8"

    exportSession.outputURL = outputURL
    exportSession.outputFileType = .mov
    exportSession.metadata = [identifierItem, stillImageTimeItem]
    exportSession.shouldOptimizeForNetworkUse = true

    exportSession.exportAsynchronously {
        completion(exportSession.status == .completed)
    }
}

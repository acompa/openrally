import CoreGraphics
@preconcurrency import CoreML
import CoreVideo
import Foundation
import OpenRallyCore

/// Typed error surface for `CoreMLWASBTracker` so missing weights report cleanly during ablation.
public enum CoreMLWASBTrackerError: LocalizedError, Sendable {
    case modelNotInstalled(searchedPaths: [String])
    case modelLoadFailed(String)
    case invalidModelInputs(found: [String])
    case invalidModelOutput(String)
    case pixelBufferCreationFailed

    public var errorDescription: String? {
        switch self {
        case let .modelNotInstalled(paths):
            let formatted = paths.joined(separator: ", ")
            return "BallTracker.mlpackage is not installed yet. Export via ml/convert_wasb.py and place in Documents/Models/ or app bundle. Searched: \(formatted)"
        case let .modelLoadFailed(reason):
            return "Failed to load BallTracker CoreML model: \(reason)"
        case let .invalidModelInputs(found):
            return "Expected 3 image inputs (frame_0/1/2 or frame_prev/curr/next), found: \(found.joined(separator: ", "))"
        case let .invalidModelOutput(reason):
            return "Unexpected heatmap output from BallTracker CoreML model: \(reason)"
        case .pixelBufferCreationFailed:
            return "Failed to allocate 288x512 CVPixelBuffer for CoreML WASB inference."
        }
    }
}

/// On-device CoreML WASB-SBDT neural ball tracker targeting Apple Neural Engine (`computeUnits = .all`).
/// Prepares 3 separate `288x512` `CVPixelBuffer` inputs (`frame_0`, `frame_1`, `frame_2` or
/// `frame_prev`, `frame_curr`, `frame_next`) and decodes output heatmaps via `OpenRallyCore.WASBHeatmapDecoder`.
public struct CoreMLWASBTracker: BallTrackingEngine, Sendable {
    public let backendID: BallTrackingBackendID = .wasbCoreML
    public let inputWidth: Int
    public let inputHeight: Int
    public let modelSearchPaths: [URL]
    public let decoderConfig: WASBHeatmapDecoderConfig

    public init(
        modelSearchPaths: [URL],
        inputWidth: Int = 512,
        inputHeight: Int = 288,
        decoderConfig: WASBHeatmapDecoderConfig = WASBHeatmapDecoderConfig(
            confidenceThreshold: 0.45,
            applySigmoid: false,
            useSubpixelRefinement: true
        )
    ) {
        self.modelSearchPaths = modelSearchPaths
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.decoderConfig = decoderConfig
    }

    public var installedModelURL: URL? {
        modelSearchPaths.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func track(
        frames: [TrackingFrameInput],
        courtROI: CourtROI?
    ) async throws -> TrackingBatchResult {
        guard let modelURL = installedModelURL else {
            throw CoreMLWASBTrackerError.modelNotInstalled(
                searchedPaths: modelSearchPaths.map(\.path)
            )
        }

        let clock = ContinuousClock()
        let start = clock.now

        let model = try await loadCompiledModel(from: modelURL)
        let inputNames = try resolveThreeFrameInputNames(for: model)
        let outputName = try resolveHeatmapOutputName(for: model)

        // Respect metadata flag from `ml/convert_wasb.py` if present.
        var resolvedDecoderConfig = decoderConfig
        if let customMeta = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String],
           let sigmoidApplied = customMeta["openrally.sigmoid_applied"]
        {
            resolvedDecoderConfig.applySigmoid = (sigmoidApplied.lowercased() == "false")
        }
        let decoder = WASBHeatmapDecoder(config: resolvedDecoderConfig)

        guard !frames.isEmpty else {
            return TrackingBatchResult(
                backendID: backendID,
                observations: [],
                framesProcessed: 0,
                elapsedMilliseconds: 0
            )
        }

        var observations: [BallObservation] = []
        observations.reserveCapacity(frames.count)

        for idx in 0..<frames.count {
            try Task.checkCancellation()

            let prevFrame = frames[max(0, idx - 1)]
            let currFrame = frames[idx]
            let nextFrame = frames[min(frames.count - 1, idx + 1)]

            let pb0 = try makeResizedPixelBuffer(from: prevFrame)
            let pb1 = try makeResizedPixelBuffer(from: currFrame)
            let pb2 = try makeResizedPixelBuffer(from: nextFrame)

            let provider = try MLDictionaryFeatureProvider(dictionary: [
                inputNames[0]: MLFeatureValue(pixelBuffer: pb0),
                inputNames[1]: MLFeatureValue(pixelBuffer: pb1),
                inputNames[2]: MLFeatureValue(pixelBuffer: pb2),
            ])

            let prediction = try await model.prediction(from: provider)
            guard let multiArray = prediction.featureValue(for: outputName)?.multiArrayValue else {
                throw CoreMLWASBTrackerError.invalidModelOutput("Missing MLMultiArray for output '\(outputName)'.")
            }

            let (heatmap, mapWidth, mapHeight) = try extractCenterHeatmap(from: multiArray)
            if let obs = decoder.decodeObservation(
                heatmap: heatmap,
                width: mapWidth,
                height: mapHeight,
                frameIndex: currFrame.frameIndex,
                timestampSeconds: currFrame.timestampSeconds,
                courtROI: courtROI
            ) {
                observations.append(obs)
            }
        }

        let elapsed = start.duration(to: clock.now)
        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        return TrackingBatchResult(
            backendID: backendID,
            observations: observations,
            framesProcessed: frames.count,
            elapsedMilliseconds: elapsedMs
        )
    }

    // MARK: - Model Loading & I/O Resolution

    private func loadCompiledModel(from url: URL) async throws -> MLModel {
        let config = MLModelConfiguration()
        config.computeUnits = .all // Prioritize Apple Neural Engine (ANE)

        do {
            let compiledURL: URL
            if url.pathExtension.lowercased() == "mlmodelc" {
                compiledURL = url
            } else {
                compiledURL = try await MLModel.compileModel(at: url)
            }
            return try MLModel(contentsOf: compiledURL, configuration: config)
        } catch {
            throw CoreMLWASBTrackerError.modelLoadFailed(error.localizedDescription)
        }
    }

    private func resolveThreeFrameInputNames(for model: MLModel) throws -> [String] {
        let inputs = model.modelDescription.inputDescriptionsByName
        let candidateSets: [[String]] = [
            ["frame_0", "frame_1", "frame_2"],
            ["frame_prev", "frame_curr", "frame_next"],
        ]
        for names in candidateSets {
            if names.allSatisfy({ inputs[$0] != nil }) {
                return names
            }
        }
        let imageInputs = inputs
            .filter { $0.value.type == .image }
            .map(\.key)
            .sorted()
        if imageInputs.count == 3 {
            return imageInputs
        }
        throw CoreMLWASBTrackerError.invalidModelInputs(found: Array(inputs.keys).sorted())
    }

    private func resolveHeatmapOutputName(for model: MLModel) throws -> String {
        let outputs = model.modelDescription.outputDescriptionsByName
        if outputs["heatmaps"] != nil {
            return "heatmaps"
        }
        if outputs["heatmap"] != nil {
            return "heatmap"
        }
        if let firstMultiArray = outputs.first(where: { $0.value.type == .multiArray })?.key {
            return firstMultiArray
        }
        throw CoreMLWASBTrackerError.invalidModelOutput("No multiArray heatmap output found.")
    }

    // MARK: - PixelBuffer & Heatmap Conversion

    private func makeResizedPixelBuffer(from frame: TrackingFrameInput) throws -> CVPixelBuffer {
        var pixelBufferOut: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            inputWidth,
            inputHeight,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBufferOut
        )
        guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
            throw CoreMLWASBTrackerError.pixelBufferCreationFailed
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: frame.pixelData as CFData) else {
            throw CoreMLWASBTrackerError.pixelBufferCreationFailed
        }

        let srcBitmapInfo: CGBitmapInfo
        switch frame.pixelFormat {
        case .bgra8:
            srcBitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        case .rgba8:
            srcBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        case .rgb8:
            srcBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        }

        guard let srcImage = CGImage(
            width: frame.width,
            height: frame.height,
            bitsPerComponent: 8,
            bitsPerPixel: frame.pixelFormat.bytesPerPixel * 8,
            bytesPerRow: frame.bytesPerRow,
            space: colorSpace,
            bitmapInfo: srcBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw CoreMLWASBTrackerError.pixelBufferCreationFailed
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let ctx = CGContext(
                  data: base,
                  width: inputWidth,
                  height: inputHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
              )
        else {
            throw CoreMLWASBTrackerError.pixelBufferCreationFailed
        }

        ctx.interpolationQuality = .medium
        ctx.draw(srcImage, in: CGRect(x: 0, y: 0, width: inputWidth, height: inputHeight))
        return pixelBuffer
    }

    private func extractCenterHeatmap(from array: MLMultiArray) throws -> (values: [Float], width: Int, height: Int) {
        let shape = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)

        let mapHeight: Int
        let mapWidth: Int
        let channelOffset: Int
        let rowStride: Int
        let colStride: Int

        switch shape.count {
        case 4:
            // [N, C, H, W] -> pick middle channel (index 1 for 3-frame WASB stack, else 0)
            let channels = shape[1]
            let targetChannel = channels >= 3 ? 1 : 0
            mapHeight = shape[2]
            mapWidth = shape[3]
            channelOffset = targetChannel * strides[1]
            rowStride = strides[2]
            colStride = strides[3]
        case 3:
            // [C, H, W]
            let channels = shape[0]
            let targetChannel = channels >= 3 ? 1 : 0
            mapHeight = shape[1]
            mapWidth = shape[2]
            channelOffset = targetChannel * strides[0]
            rowStride = strides[1]
            colStride = strides[2]
        case 2:
            // [H, W]
            mapHeight = shape[0]
            mapWidth = shape[1]
            channelOffset = 0
            rowStride = strides[0]
            colStride = strides[1]
        default:
            throw CoreMLWASBTrackerError.invalidModelOutput("Unsupported MLMultiArray rank \(shape.count): \(shape)")
        }

        var values = [Float](repeating: 0, count: mapHeight * mapWidth)

        switch array.dataType {
        case .float32:
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
            for r in 0..<mapHeight {
                let rowBase = channelOffset + r * rowStride
                let outBase = r * mapWidth
                for c in 0..<mapWidth {
                    values[outBase + c] = ptr[rowBase + c * colStride]
                }
            }
        case .float16:
            let ptr = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for r in 0..<mapHeight {
                let rowBase = channelOffset + r * rowStride
                let outBase = r * mapWidth
                for c in 0..<mapWidth {
                    values[outBase + c] = Float(ptr[rowBase + c * colStride])
                }
            }
        case .double:
            let ptr = array.dataPointer.assumingMemoryBound(to: Double.self)
            for r in 0..<mapHeight {
                let rowBase = channelOffset + r * rowStride
                let outBase = r * mapWidth
                for c in 0..<mapWidth {
                    values[outBase + c] = Float(ptr[rowBase + c * colStride])
                }
            }
        default:
            for r in 0..<mapHeight {
                let rowBase = channelOffset + r * rowStride
                let outBase = r * mapWidth
                for c in 0..<mapWidth {
                    values[outBase + c] = array[rowBase + c * colStride].floatValue
                }
            }
        }

        return (values, mapWidth, mapHeight)
    }
}

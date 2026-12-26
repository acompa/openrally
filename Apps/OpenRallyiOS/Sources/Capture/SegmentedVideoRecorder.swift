@preconcurrency import AVFoundation
import Foundation
import Observation
import OpenRallyCore
import SwiftUI

/// User-configurable video capture resolution presets.
public enum CaptureResolutionPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case hd1080p = "1080p"
    case uhd4K = "4K"

    public var id: String { rawValue }

    public var dimensions: (width: Int, height: Int) {
        switch self {
        case .hd1080p: return (1920, 1080)
        case .uhd4K: return (3840, 2160)
        }
    }

    public var displayName: String {
        switch self {
        case .hd1080p: return "1080p HD"
        case .uhd4K: return "4K UHD"
        }
    }
}

/// Persistent capture settings stored in Settings and mapped to `CaptureConfigRecord`.
public struct CaptureSettings: Codable, Sendable, Hashable {
    public var resolution: CaptureResolutionPreset
    public var fps: Int
    public var enable10BitHDR: Bool
    public var segmentDurationSeconds: Double
    public var autoSaveRawToPhotos: Bool

    public init(
        resolution: CaptureResolutionPreset = .hd1080p,
        fps: Int = 60,
        enable10BitHDR: Bool = false,
        segmentDurationSeconds: Double = 60.0,
        autoSaveRawToPhotos: Bool = true
    ) {
        self.resolution = resolution
        self.fps = fps
        self.enable10BitHDR = enable10BitHDR
        self.segmentDurationSeconds = max(10.0, segmentDurationSeconds)
        self.autoSaveRawToPhotos = autoSaveRawToPhotos
    }

    public var configRecord: CaptureConfigRecord {
        let dims = resolution.dimensions
        return CaptureConfigRecord(
            width: dims.width,
            height: dims.height,
            fps: Double(fps),
            codec: enable10BitHDR ? "hevc-10bit-hdr" : "hevc",
            segmentDurationSeconds: segmentDurationSeconds
        )
    }
}

/// High-level recording lifecycle state.
public enum RecordingState: Sendable, Equatable {
    case idle
    case starting
    case recording
    case stopping
    case error(String)

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }
}

/// Thread-safe camera capture + crash-safe 60-second segmented `AVAssetWriter` engine.
@MainActor
@Observable
public final class SegmentedVideoRecorder {
    public private(set) var state: RecordingState = .idle
    public private(set) var elapsedSeconds: Double = 0.0
    public private(set) var currentSegmentIndex: Int = 0
    public private(set) var finalizedSegments: [VideoSegmentRecord] = []
    public private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    public private(set) var isSessionRunning: Bool = false
    public private(set) var cameraPermissionGranted: Bool = false

    #if !targetEnvironment(simulator)
    public let previewSession = AVCaptureSession()
    private var engine: CaptureWriterEngine?
    #endif

    private var timerTask: Task<Void, Never>?
    private var thermalObserver: (any NSObjectProtocol)?
    private var recordingStartTime: Date?
    private var activeMatchID: UUID?
    private var activeSegmentsDirectory: URL?
    private var onSegmentFinalized: (@MainActor (VideoSegmentRecord) -> Void)?

    public init() {
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let current = ProcessInfo.processInfo.thermalState
            Task { @MainActor [weak self] in
                self?.thermalState = current
            }
        }
    }

    public func preparePreview(settings: CaptureSettings) async {
        #if targetEnvironment(simulator)
        cameraPermissionGranted = true
        isSessionRunning = true
        #else
        let granted = await requestPermissions()
        cameraPermissionGranted = granted
        guard granted else {
            state = .error("Camera and microphone access are required to record matches.")
            return
        }

        if engine == nil {
            engine = CaptureWriterEngine(session: previewSession)
        }
        guard let engine else { return }

        do {
            try await engine.configureSession(settings: settings)
            engine.startPreview()
            isSessionRunning = true
        } catch {
            state = .error(error.localizedDescription)
        }
        #endif
    }

    public func stopPreview() {
        #if !targetEnvironment(simulator)
        engine?.stopPreview()
        #endif
        isSessionRunning = false
    }

    /// Starts crash-safe segmented `.mov` capture into `segmentsDirectory`, invoking `onSegmentFinalized`
    /// every time a segment closes cleanly so `MatchSidecar` can be persisted atomically.
    public func startRecording(
        matchID: UUID,
        segmentsDirectory: URL,
        settings: CaptureSettings,
        onSegmentFinalized: @escaping @MainActor (VideoSegmentRecord) -> Void
    ) async throws -> TimeInterval {
        guard !state.isRecording else {
            return recordingStartTime?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        }

        state = .starting
        finalizedSegments = []
        currentSegmentIndex = 0
        elapsedSeconds = 0
        activeMatchID = matchID
        activeSegmentsDirectory = segmentsDirectory
        self.onSegmentFinalized = onSegmentFinalized

        try FileManager.default.createDirectory(at: segmentsDirectory, withIntermediateDirectories: true)

        let startDate = Date()
        recordingStartTime = startDate

        #if targetEnvironment(simulator)
        state = .recording
        startElapsedTimer(segmentDuration: settings.segmentDurationSeconds)
        return startDate.timeIntervalSince1970
        #else
        if !isSessionRunning {
            await preparePreview(settings: settings)
        }
        guard cameraPermissionGranted, let engine else {
            state = .error("Camera permission denied.")
            throw RecorderError.permissionDenied
        }

        try await engine.startRecording(
            segmentsDirectory: segmentsDirectory,
            settings: settings,
            onSegmentFinalized: { [weak self] record in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.finalizedSegments.append(record)
                    self.currentSegmentIndex = record.index + 1
                    self.onSegmentFinalized?(record)
                }
            }
        )

        state = .recording
        startElapsedTimer(segmentDuration: settings.segmentDurationSeconds)
        return startDate.timeIntervalSince1970
        #endif
    }

    /// Stops recording, finalizes the active tail segment, and returns all finalized `VideoSegmentRecord`s.
    public func stopRecording() async -> [VideoSegmentRecord] {
        guard state.isRecording || state == .starting else {
            return finalizedSegments
        }

        state = .stopping
        timerTask?.cancel()
        timerTask = nil

        #if targetEnvironment(simulator)
        // On Simulator, generate a real short synthetic match clip into seg_0000.mov so the full pipeline works.
        if let segDir = activeSegmentsDirectory {
            let segURL = segDir.appendingPathComponent("seg_0000.mov")
            if let generated = try? await SyntheticTennisClipGenerator().generateClip(
                outputURL: segURL,
                matchID: activeMatchID ?? UUID(),
                recordingStartPhoneTimestamp: recordingStartTime?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
            ) {
                let record = VideoSegmentRecord(
                    index: 0,
                    filename: segURL.lastPathComponent,
                    startOffsetSeconds: 0.0,
                    durationSeconds: generated.durationSeconds,
                    byteSize: generated.byteSize,
                    finalized: true
                )
                finalizedSegments = [record]
                onSegmentFinalized?(record)
            }
        }
        state = .idle
        return finalizedSegments
        #else
        if let engine {
            if let finalRecord = await engine.stopRecording() {
                finalizedSegments.append(finalRecord)
                onSegmentFinalized?(finalRecord)
            }
        }
        state = .idle
        return finalizedSegments
        #endif
    }

    private func startElapsedTimer(segmentDuration: Double) {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let start = self.recordingStartTime else { break }
                let elapsed = Date().timeIntervalSince(start)
                self.elapsedSeconds = elapsed
                #if targetEnvironment(simulator)
                self.currentSegmentIndex = Int(elapsed / max(1.0, segmentDuration))
                #endif
            }
        }
    }

    #if !targetEnvironment(simulator)
    private func requestPermissions() async -> Bool {
        let videoGranted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            videoGranted = true
        case .notDetermined:
            videoGranted = await AVCaptureDevice.requestAccess(for: .video)
        default:
            videoGranted = false
        }

        let audioGranted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            audioGranted = true
        case .notDetermined:
            audioGranted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            audioGranted = false
        }

        return videoGranted && audioGranted
    }
    #endif
}

public enum RecorderError: LocalizedError, Sendable {
    case permissionDenied
    case noCameraAvailable
    case writerInitializationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Camera and microphone permissions are required."
        case .noCameraAvailable:
            return "No rear wide-angle camera was found on this device."
        case let .writerInitializationFailed(reason):
            return "Could not initialize segmented video writer: \(reason)"
        }
    }
}

// MARK: - Hardware Capture & Segmented Writer Engine (Device Only)

#if !targetEnvironment(simulator)
private final class CaptureWriterEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session: AVCaptureSession
    private let sessionQueue = DispatchQueue(label: "com.openrally.capture.session", qos: .userInitiated)
    private let writerQueue = DispatchQueue(label: "com.openrally.capture.writer", qos: .userInitiated)

    private var isConfigured = false
    private var isWriting = false
    private var segmentsDirectory: URL?
    private var settings = CaptureSettings()
    private var onSegmentFinalized: (@Sendable (VideoSegmentRecord) -> Void)?

    private var activeWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var segmentIndex = 0
    private var cumulativeOffsetSeconds = 0.0
    private var segmentStartPTS: CMTime?
    private var lastVideoPTS: CMTime?
    private var currentSegmentURL: URL?

    init(session: AVCaptureSession) {
        self.session = session
        super.init()
    }

    func configureSession(settings: CaptureSettings) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async {
                do {
                    try self.configureSessionOnQueue(settings: settings)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func startPreview() {
        sessionQueue.async {
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stopPreview() {
        sessionQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func startRecording(
        segmentsDirectory: URL,
        settings: CaptureSettings,
        onSegmentFinalized: @escaping @Sendable (VideoSegmentRecord) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writerQueue.async {
                self.segmentsDirectory = segmentsDirectory
                self.settings = settings
                self.onSegmentFinalized = onSegmentFinalized
                self.segmentIndex = 0
                self.cumulativeOffsetSeconds = 0.0
                self.segmentStartPTS = nil
                self.lastVideoPTS = nil

                do {
                    try self.openNewSegmentWriterOnQueue()
                    self.isWriting = true
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stopRecording() async -> VideoSegmentRecord? {
        await withCheckedContinuation { continuation in
            writerQueue.async {
                self.isWriting = false
                guard let writer = self.activeWriter,
                      let url = self.currentSegmentURL
                else {
                    continuation.resume(returning: nil)
                    return
                }

                let idx = self.segmentIndex
                let startOffset = self.cumulativeOffsetSeconds
                let duration: Double
                if let start = self.segmentStartPTS, let end = self.lastVideoPTS {
                    duration = max(0.0, CMTimeGetSeconds(CMTimeSubtract(end, start)))
                } else {
                    duration = 0.0
                }

                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                self.activeWriter = nil
                self.videoInput = nil
                self.audioInput = nil
                self.segmentStartPTS = nil
                self.lastVideoPTS = nil
                self.currentSegmentURL = nil

                if writer.status == .writing {
                    writer.finishWriting {
                        let record = Self.makeFinalizedRecord(
                            index: idx,
                            url: url,
                            startOffset: startOffset,
                            duration: duration
                        )
                        continuation.resume(returning: record)
                    }
                } else {
                    try? FileManager.default.removeItem(at: url)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func configureSessionOnQueue(settings: CaptureSettings) throws {
        if isConfigured {
            return
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = settings.resolution == .uhd4K ? .hd4K3840x2160 : .hd1920x1080

        guard let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        else {
            throw RecorderError.noCameraAvailable
        }

        let videoDeviceInput = try AVCaptureDeviceInput(device: videoDevice)
        if session.canAddInput(videoDeviceInput) {
            session.addInput(videoDeviceInput)
        }

        // Configure target frame rate (e.g. 60fps) if supported by the active format.
        try? videoDevice.lockForConfiguration()
        let desiredFPS = Double(settings.fps)
        if let matchingFormat = videoDevice.formats.first(where: { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let targetDims = settings.resolution.dimensions
            let supportsFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= desiredFPS && $0.maxFrameRate >= desiredFPS
            }
            return Int(dims.width) == targetDims.width && Int(dims.height) == targetDims.height && supportsFPS
        }) {
            videoDevice.activeFormat = matchingFormat
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(settings.fps))
            videoDevice.activeVideoMinFrameDuration = frameDuration
            videoDevice.activeVideoMaxFrameDuration = frameDuration
        }
        videoDevice.unlockForConfiguration()

        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioDeviceInput = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioDeviceInput)
        {
            session.addInput(audioDeviceInput)
        }

        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        videoOutput.setSampleBufferDelegate(self, queue: writerQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }

        let audioOutput = AVCaptureAudioDataOutput()
        audioOutput.setSampleBufferDelegate(self, queue: writerQueue)
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }

        isConfigured = true
    }

    private func openNewSegmentWriterOnQueue() throws {
        guard let dir = segmentsDirectory else {
            throw RecorderError.writerInitializationFailed("Missing segments directory.")
        }

        let filename = String(format: "seg_%04d.mov", segmentIndex)
        let url = dir.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let dims = settings.resolution.dimensions
        let bitrate = settings.resolution == .uhd4K ? 28_000_000 : 12_000_000

        var compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: settings.fps,
            AVVideoMaxKeyFrameIntervalKey: settings.fps * 2,
        ]
        if settings.enable10BitHDR {
            compressionProps[AVVideoProfileLevelKey] = "HEVC_Main10_AutoLevel"
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: dims.width,
            AVVideoHeightKey: dims.height,
            AVVideoCompressionPropertiesKey: compressionProps,
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        if writer.canAdd(vInput) {
            writer.add(vInput)
        }

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
        ]
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        aInput.expectsMediaDataInRealTime = true
        if writer.canAdd(aInput) {
            writer.add(aInput)
        }

        self.activeWriter = writer
        self.videoInput = vInput
        self.audioInput = aInput
        self.currentSegmentURL = url
        self.segmentStartPTS = nil
    }

    private func rotateSegmentIfNeededOnQueue(currentPTS: CMTime) {
        guard let startPTS = segmentStartPTS else { return }
        let elapsed = CMTimeGetSeconds(CMTimeSubtract(currentPTS, startPTS))
        guard elapsed >= settings.segmentDurationSeconds else { return }

        guard let finishedWriter = activeWriter,
              let finishedURL = currentSegmentURL
        else { return }

        let finishedIndex = segmentIndex
        let finishedStartOffset = cumulativeOffsetSeconds
        let callback = onSegmentFinalized

        videoInput?.markAsFinished()
        audioInput?.markAsFinished()

        cumulativeOffsetSeconds += elapsed
        segmentIndex += 1

        // Open the next 60-second writer immediately so zero frames are dropped.
        do {
            try openNewSegmentWriterOnQueue()
        } catch {
            isWriting = false
        }

        finishedWriter.finishWriting {
            if let record = Self.makeFinalizedRecord(
                index: finishedIndex,
                url: finishedURL,
                startOffset: finishedStartOffset,
                duration: elapsed
            ) {
                callback?(record)
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard isWriting,
              CMSampleBufferDataIsReady(sampleBuffer),
              let writer = activeWriter
        else {
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if output is AVCaptureVideoDataOutput {
            rotateSegmentIfNeededOnQueue(currentPTS: pts)

            guard let currentWriter = activeWriter else { return }
            if currentWriter.status == .unknown {
                currentWriter.startWriting()
                currentWriter.startSession(atSourceTime: pts)
                segmentStartPTS = pts
            }
            if currentWriter.status == .writing, let vInput = videoInput, vInput.isReadyForMoreMediaData {
                vInput.append(sampleBuffer)
                lastVideoPTS = pts
            }
        } else if output is AVCaptureAudioDataOutput {
            if writer.status == .writing, segmentStartPTS != nil, let aInput = audioInput, aInput.isReadyForMoreMediaData {
                aInput.append(sampleBuffer)
            }
        }
    }

    private static func makeFinalizedRecord(
        index: Int,
        url: URL,
        startOffset: Double,
        duration: Double
    ) -> VideoSegmentRecord? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard byteSize > 0 else { return nil }
        return VideoSegmentRecord(
            index: index,
            filename: url.lastPathComponent,
            startOffsetSeconds: startOffset,
            durationSeconds: max(0.0, duration),
            byteSize: byteSize,
            finalized: true
        )
    }
}
#endif

// MARK: - SwiftUI Camera Preview View

/// Live `AVCaptureVideoPreviewLayer` view with clean Simulator court viewfinder fallback.
public struct CameraPreviewView: View {
    public let recorder: SegmentedVideoRecorder
    public let palette: OpenRallyPalette

    public init(recorder: SegmentedVideoRecorder, palette: OpenRallyPalette) {
        self.recorder = recorder
        self.palette = palette
    }

    public var body: some View {
        #if targetEnvironment(simulator)
        simulatorPreview
        #else
        HardwareCameraPreviewRepresentable(session: recorder.previewSession)
            .background(Color.black)
        #endif
    }

    private var simulatorPreview: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.14, blue: 0.12),
                    Color(red: 0.06, green: 0.08, blue: 0.07),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Subtle court trapezoid wireframe matching CourtROI.defaultFenceCourt
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let roi = CourtROI.defaultFenceCourt
                Path { path in
                    path.move(to: CGPoint(x: roi.topLeft.x * w, y: roi.topLeft.y * h))
                    path.addLine(to: CGPoint(x: roi.topRight.x * w, y: roi.topRight.y * h))
                    path.addLine(to: CGPoint(x: roi.bottomRight.x * w, y: roi.bottomRight.y * h))
                    path.addLine(to: CGPoint(x: roi.bottomLeft.x * w, y: roi.bottomLeft.y * h))
                    path.closeSubpath()

                    // Net line across mid-court
                    let midY = ((roi.topLeft.y + roi.bottomLeft.y) * 0.45) * h
                    path.move(to: CGPoint(x: w * 0.15, y: midY))
                    path.addLine(to: CGPoint(x: w * 0.85, y: midY))
                }
                .stroke(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            }

            VStack(spacing: 10) {
                OpenRallyLogoMark(size: 56, style: .whiteOnDeepIconBadge)
                Text("Simulator Camera Preview")
                    .font(OpenRallyFont.headline())
                    .foregroundStyle(Color(token: OpenRallyColors.darkTextPrimary))
                Text("Tap Record or Generate Demo Match to test slicing, tracking, and review end-to-end.")
                    .font(OpenRallyFont.caption())
                    .foregroundStyle(Color(token: OpenRallyColors.darkTextSecondary))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
        }
    }
}

#if !targetEnvironment(simulator)
private struct HardwareCameraPreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }

    final class PreviewContainerView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // Safe because layerClass is explicitly AVCaptureVideoPreviewLayer.
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
#endif

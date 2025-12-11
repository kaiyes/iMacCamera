import AVFoundation
import CoreImage
import AppKit

enum RecordingFormat: String, CaseIterable {
    case mov = "MOV"
    case mp4 = "MP4"

    var fileType: AVFileType {
        switch self {
        case .mov: return .mov
        case .mp4: return .mp4
        }
    }

    var fileExtension: String {
        switch self {
        case .mov: return "mov"
        case .mp4: return "mp4"
        }
    }
}

class CameraManager: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var zoomLevel: CGFloat = 1.0
    @Published var panX: CGFloat = 0.5 // 0-1, center is 0.5
    @Published var panY: CGFloat = 0.5 // 0-1, center is 0.5
    @Published var currentFrame: CGImage?
    @Published var recordingDuration: TimeInterval = 0
    @Published var availableCameras: [AVCaptureDevice] = []
    @Published var selectedCamera: AVCaptureDevice?
    @Published var availableAudioDevices: [AVCaptureDevice] = []
    @Published var selectedAudioDevice: AVCaptureDevice?
    @Published var isAudioEnabled = true
    @Published var audioLevel: Float = 0.0
    @Published var saveLocation: URL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
    @Published var recordingFormat: RecordingFormat = .mov

    private var saveLocationBookmark: Data?
    private var isAccessingSecurityScopedResource = false

    private var captureSession: AVCaptureSession?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var audioOutput: AVCaptureAudioDataOutput?
    private var assetWriter: AVAssetWriter?
    private var assetWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var recordingStartTime: CMTime?
    private var isWriterReady = false
    private var recordingTimer: Timer?
    private var outputURL: URL?
    private var currentAudioInput: AVCaptureDeviceInput?

    private let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private let recordingQueue = DispatchQueue(label: "camera.recording.queue")
    private let audioQueue = DispatchQueue(label: "camera.audio.queue")

    private var videoWidth: Int = 1920
    private var videoHeight: Int = 1080

    override init() {
        super.init()
        loadAvailableCameras()
        loadAvailableAudioDevices()
        loadSavedBookmark()
    }

    // MARK: - Save Location Management

    func setSaveLocation(_ url: URL) {
        // Create a security-scoped bookmark for the selected folder
        do {
            let bookmark = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            saveLocationBookmark = bookmark
            UserDefaults.standard.set(bookmark, forKey: "saveLocationBookmark")
            saveLocation = url
        } catch {
            print("Error creating bookmark: \(error)")
            saveLocation = url
        }
    }

    private func loadSavedBookmark() {
        guard let bookmarkData = UserDefaults.standard.data(forKey: "saveLocationBookmark") else {
            return
        }

        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            if isStale {
                // Bookmark is stale, need to recreate it
                setSaveLocation(url)
            } else {
                saveLocationBookmark = bookmarkData
                saveLocation = url
            }
        } catch {
            print("Error resolving bookmark: \(error)")
        }
    }

    private func accessSecurityScopedResource<T>(_ block: () throws -> T) rethrows -> T {
        let accessing = saveLocation.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                saveLocation.stopAccessingSecurityScopedResource()
            }
        }
        return try block()
    }

    func loadAvailableCameras() {
        let discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .externalUnknown],
            mediaType: .video,
            position: .unspecified
        )
        availableCameras = discoverySession.devices
        if selectedCamera == nil {
            selectedCamera = availableCameras.first
        }
    }

    func loadAvailableAudioDevices() {
        let discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInMicrophone, .externalUnknown],
            mediaType: .audio,
            position: .unspecified
        )
        availableAudioDevices = discoverySession.devices
        if selectedAudioDevice == nil {
            selectedAudioDevice = AVCaptureDevice.default(for: .audio)
        }
    }

    func selectAudioDevice(_ device: AVCaptureDevice?) {
        sessionQueue.async { [weak self] in
            guard let self = self, let session = self.captureSession else { return }

            session.beginConfiguration()

            // Remove existing audio input
            if let currentInput = self.currentAudioInput {
                session.removeInput(currentInput)
                self.currentAudioInput = nil
            }

            // Add new audio input if device is provided and audio is enabled
            if let device = device, self.isAudioEnabled {
                do {
                    let audioInput = try AVCaptureDeviceInput(device: device)
                    if session.canAddInput(audioInput) {
                        session.addInput(audioInput)
                        self.currentAudioInput = audioInput
                    }
                } catch {
                    print("Error adding audio input: \(error)")
                }
            }

            session.commitConfiguration()

            DispatchQueue.main.async {
                self.selectedAudioDevice = device
            }
        }
    }

    func toggleAudio(_ enabled: Bool) {
        isAudioEnabled = enabled
        if enabled {
            selectAudioDevice(selectedAudioDevice)
        } else {
            selectAudioDevice(nil)
        }
    }

    func startSession() {
        sessionQueue.async { [weak self] in
            self?.setupCaptureSession()
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            self?.captureSession?.stopRunning()
        }
    }

    func selectCamera(_ device: AVCaptureDevice) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            self.captureSession?.stopRunning()

            DispatchQueue.main.async {
                self.selectedCamera = device
            }

            self.setupCaptureSession()
        }
    }

    private func setupCaptureSession() {
        let session = AVCaptureSession()
        session.sessionPreset = .high

        guard let camera = selectedCamera ?? AVCaptureDevice.default(for: .video) else {
            print("No camera available")
            return
        }

        do {
            // Video input
            let input = try AVCaptureDeviceInput(device: camera)
            if session.canAddInput(input) {
                session.addInput(input)
            }

            // Video output
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            output.setSampleBufferDelegate(self, queue: sessionQueue)

            if session.canAddOutput(output) {
                session.addOutput(output)
            }

            // Audio input
            if isAudioEnabled, let audioDevice = selectedAudioDevice ?? AVCaptureDevice.default(for: .audio) {
                do {
                    let audioInput = try AVCaptureDeviceInput(device: audioDevice)
                    if session.canAddInput(audioInput) {
                        session.addInput(audioInput)
                        self.currentAudioInput = audioInput
                    }

                    DispatchQueue.main.async {
                        self.selectedAudioDevice = audioDevice
                    }
                } catch {
                    print("Error setting up audio input: \(error)")
                }
            }

            // Audio output
            let audioOutput = AVCaptureAudioDataOutput()
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
            if session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
            }

            self.videoOutput = output
            self.audioOutput = audioOutput
            self.captureSession = session

            session.startRunning()

            DispatchQueue.main.async {
                self.selectedCamera = camera
            }
        } catch {
            print("Error setting up camera: \(error)")
        }
    }

    func startRecording() {
        guard !isRecording else { return }

        // Start accessing security-scoped resource
        isAccessingSecurityScopedResource = saveLocation.startAccessingSecurityScopedResource()

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let fileName = "Recording_\(dateFormatter.string(from: Date())).\(recordingFormat.fileExtension)"
        outputURL = saveLocation.appendingPathComponent(fileName)

        guard let url = outputURL else {
            if isAccessingSecurityScopedResource {
                saveLocation.stopAccessingSecurityScopedResource()
                isAccessingSecurityScopedResource = false
            }
            return
        }

        // Remove existing file if needed
        try? FileManager.default.removeItem(at: url)

        let format = recordingFormat
        recordingQueue.async { [weak self] in
            guard let self = self else { return }

            do {
                let writer = try AVAssetWriter(outputURL: url, fileType: format.fileType)

                // Video settings
                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: self.videoWidth,
                    AVVideoHeightKey: self.videoHeight,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 10_000_000,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                    ]
                ]

                let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                writerInput.expectsMediaDataInRealTime = true

                let sourcePixelBufferAttributes: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: self.videoWidth,
                    kCVPixelBufferHeightKey as String: self.videoHeight
                ]

                let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: writerInput,
                    sourcePixelBufferAttributes: sourcePixelBufferAttributes
                )

                if writer.canAdd(writerInput) {
                    writer.add(writerInput)
                }

                // Audio settings
                if self.isAudioEnabled && self.currentAudioInput != nil {
                    let audioSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44100,
                        AVNumberOfChannelsKey: 2,
                        AVEncoderBitRateKey: 128000
                    ]

                    let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                    audioInput.expectsMediaDataInRealTime = true

                    if writer.canAdd(audioInput) {
                        writer.add(audioInput)
                        self.audioWriterInput = audioInput
                    }
                }

                self.assetWriter = writer
                self.assetWriterInput = writerInput
                self.pixelBufferAdaptor = adaptor
                self.recordingStartTime = nil
                self.isWriterReady = false

                writer.startWriting()

                DispatchQueue.main.async {
                    self.isRecording = true
                    self.recordingDuration = 0
                    self.startRecordingTimer()
                }
            } catch {
                print("Error creating asset writer: \(error)")
            }
        }
    }

    func stopRecording() {
        guard isRecording else { return }

        DispatchQueue.main.async {
            self.isRecording = false
            self.stopRecordingTimer()
        }

        recordingQueue.async { [weak self] in
            guard let self = self,
                  let writer = self.assetWriter,
                  let input = self.assetWriterInput else { return }

            input.markAsFinished()
            self.audioWriterInput?.markAsFinished()

            writer.finishWriting { [weak self] in
                guard let self = self else { return }

                if writer.status == .completed {
                    DispatchQueue.main.async {
                        if let url = self.outputURL {
                            NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
                        }
                    }
                } else if let error = writer.error {
                    print("Error finishing recording: \(error)")
                }

                // Stop accessing security-scoped resource
                if self.isAccessingSecurityScopedResource {
                    self.saveLocation.stopAccessingSecurityScopedResource()
                    self.isAccessingSecurityScopedResource = false
                }

                self.assetWriter = nil
                self.assetWriterInput = nil
                self.audioWriterInput = nil
                self.pixelBufferAdaptor = nil
                self.recordingStartTime = nil
                self.isWriterReady = false
            }
        }
    }

    private func startRecordingTimer() {
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.recordingDuration += 0.1
        }
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    func setZoom(_ level: CGFloat) {
        zoomLevel = max(1.0, min(5.0, level))
    }

    func setPan(x: CGFloat, y: CGFloat) {
        panX = max(0, min(1, x))
        panY = max(0, min(1, y))
    }

    private func applyCropAndZoom(to pixelBuffer: CVPixelBuffer) -> CGImage? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext()

        let originalWidth = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let originalHeight = CGFloat(CVPixelBufferGetHeight(pixelBuffer))

        // Calculate crop region based on zoom and pan
        let cropWidth = originalWidth / zoomLevel
        let cropHeight = originalHeight / zoomLevel

        // Calculate crop origin based on pan position
        let maxOffsetX = originalWidth - cropWidth
        let maxOffsetY = originalHeight - cropHeight

        let cropX = maxOffsetX * panX
        let cropY = maxOffsetY * (1 - panY) // Invert Y for natural panning

        let cropRect = CGRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight)

        // Crop the image
        let croppedImage = ciImage.cropped(to: cropRect)

        // Scale back to original size for consistent output
        let scaleX = originalWidth / cropWidth
        let scaleY = originalHeight / cropHeight
        let scaledImage = croppedImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        // Translate to origin
        let translatedImage = scaledImage.transformed(by: CGAffineTransform(translationX: -cropX * scaleX, y: -cropY * scaleY))

        let outputRect = CGRect(x: 0, y: 0, width: originalWidth, height: originalHeight)

        return context.createCGImage(translatedImage, from: outputRect)
    }

    private func createPixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
        let width = cgImage.width
        let height = cgImage.height

        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]

        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        return buffer
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Handle audio samples
        if output is AVCaptureAudioDataOutput {
            handleAudioSampleBuffer(sampleBuffer)
            return
        }

        // Handle video samples
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Store video dimensions
        videoWidth = CVPixelBufferGetWidth(pixelBuffer)
        videoHeight = CVPixelBufferGetHeight(pixelBuffer)

        // Apply zoom and crop
        guard let processedImage = applyCropAndZoom(to: pixelBuffer) else { return }

        // Update preview
        DispatchQueue.main.async {
            self.currentFrame = processedImage
        }

        // Handle video recording
        if isRecording {
            recordingQueue.async { [weak self] in
                guard let self = self,
                      let writer = self.assetWriter,
                      let input = self.assetWriterInput,
                      let adaptor = self.pixelBufferAdaptor else { return }

                let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

                if !self.isWriterReady {
                    writer.startSession(atSourceTime: presentationTime)
                    self.recordingStartTime = presentationTime
                    self.isWriterReady = true
                }

                guard let startTime = self.recordingStartTime else { return }

                let relativeTime = CMTimeSubtract(presentationTime, startTime)

                if input.isReadyForMoreMediaData {
                    if let outputBuffer = self.createPixelBuffer(from: processedImage) {
                        adaptor.append(outputBuffer, withPresentationTime: relativeTime)
                    }
                }
            }
        }
    }

    private func handleAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        // Calculate audio level for UI meter
        if let channelData = getAudioLevels(from: sampleBuffer) {
            DispatchQueue.main.async {
                self.audioLevel = channelData
            }
        }

        // Write audio to recording
        guard isRecording, isWriterReady else { return }

        recordingQueue.async { [weak self] in
            guard let self = self,
                  let audioInput = self.audioWriterInput,
                  let startTime = self.recordingStartTime else { return }

            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let relativeTime = CMTimeSubtract(presentationTime, startTime)

            // Only write if time is positive (after recording started)
            guard CMTimeCompare(relativeTime, .zero) >= 0 else { return }

            if audioInput.isReadyForMoreMediaData {
                audioInput.append(sampleBuffer)
            }
        }
    }

    private func getAudioLevels(from sampleBuffer: CMSampleBuffer) -> Float? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }

        var length: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &dataPointer)

        guard let data = dataPointer else { return nil }

        let samples = UnsafeBufferPointer(start: UnsafeRawPointer(data).assumingMemoryBound(to: Int16.self), count: length / 2)

        var sum: Float = 0
        for sample in samples {
            sum += abs(Float(sample))
        }

        let average = sum / Float(samples.count)
        let normalized = average / Float(Int16.max)

        return min(1.0, normalized * 3) // Amplify for better visual feedback
    }
}

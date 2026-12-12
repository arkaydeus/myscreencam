import AVFoundation
import CoreMedia
import MyScreenCamCore

/// Which camera to open and the format to aim for.
public struct CameraConfiguration: Sendable, Hashable {
    /// `AVCaptureDevice.uniqueID`.
    public var deviceID: String
    public var width: Int
    public var height: Int
    public var frameRate: Int

    public init(deviceID: String, width: Int = 1280, height: Int = 720, frameRate: Int = 30) {
        self.deviceID = deviceID
        self.width = width
        self.height = height
        self.frameRate = frameRate
    }
}

/// The format a ``CameraCapture`` actually runs at.
public struct CameraFormatInfo: Sendable, Equatable {
    public var deviceID: String
    public var name: String
    public var width: Int
    public var height: Int
    public var frameRate: Int
}

/// One `AVCaptureSession` for a camera that serves both the pre-recording preview and recording.
///
/// - Preview: build an `AVCaptureVideoPreviewLayer(session: camera.session)` (zero-copy) and call
///   ``startRunning()``.
/// - Recording: ``setSampleHandler(_:)`` receives `420v` IOSurface-backed sample buffers on a serial queue
///   (QoS `.userInteractive`), with presentation times already converted to the **host clock** so they line up
///   with ScreenCaptureKit and event timestamps. Late frames are discarded rather than queued.
public final class CameraCapture: NSObject, @unchecked Sendable {
    public typealias SampleHandler = @Sendable (CMSampleBuffer) -> Void

    /// The capture session, for `AVCaptureVideoPreviewLayer`. Don't reconfigure it.
    public let session: AVCaptureSession
    public let configuration: CameraConfiguration
    /// The format chosen for the device.
    public let format: CameraFormatInfo

    private let device: AVCaptureDevice
    private let output: AVCaptureVideoDataOutput
    /// The device format and frame duration ``applyFormat(device:configuration:)`` chose, re-asserted on start.
    private let choice: CameraFormatChoice<AVCaptureDevice.Format>
    private let sessionQueue = DispatchQueue(label: "com.myscreencam.capture.camera.session", qos: .userInitiated)
    private let outputQueue = DispatchQueue(label: "com.myscreencam.capture.camera.output", qos: .userInteractive)
    private let lock = NSLock()
    private var handler: SampleHandler?
    private var dropped = 0
    private var frameSizeCheck: FrameSizeCheck

    /// Opens the device and configures the session (not yet running). Needs camera permission to deliver frames.
    public init(configuration: CameraConfiguration) throws {
        self.configuration = configuration
        guard let device = AVCaptureDevice(uniqueID: configuration.deviceID) else {
            throw CaptureError.deviceNotFound(configuration.deviceID)
        }
        let session = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        let applied = try Self.configure(session, device: device, output: output, configuration: configuration)
        format = applied.info
        choice = applied.choice
        frameSizeCheck = FrameSizeCheck(width: applied.info.width, height: applied.info.height)
        self.session = session
        self.device = device
        self.output = output
        super.init()
        // Committing the configuration shouldn't change the format, but if it did, put the choice back now.
        keepFormat(reason: "configuring")
        output.setSampleBufferDelegate(self, queue: outputQueue)
    }

    public var isRunning: Bool { session.isRunning }

    /// Frames the output discarded because the handler was late.
    public var droppedFrames: Int { lock.withLock { dropped } }

    /// Starts the session (off the calling thread; `startRunning` blocks).
    public func startRunning() async {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                if !session.isRunning { startKeepingFormat() }
                continuation.resume()
            }
        }
    }

    /// Starts the session without letting it pick its own camera format. macOS has no `.inputPriority` preset: a
    /// session may still configure the device for its preset when it starts, and then delivers frames of a
    /// different size (say 4:3) from the format chosen here and written to `meta.json`. Apple's advice is to hold
    /// the device's configuration lock across `startRunning`; the format is re-applied in case it changed anyway.
    private func startKeepingFormat() {
        let locked = (try? device.lockForConfiguration()) != nil
        session.startRunning()
        guard locked else { return }
        restoreChoice(reason: "starting")
        device.unlockForConfiguration()
    }

    /// Locks the device and re-applies the chosen format and frame duration where they drifted.
    private func keepFormat(reason: String) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        restoreChoice(reason: reason)
        device.unlockForConfiguration()
    }

    /// Needs the device's configuration lock.
    private func restoreChoice(reason: String) {
        let restored = choice.restore(on: device)
        if restored.contains(.format) {
            Log.app.warning(
                "Camera format changed while \(reason); restored \(self.format.width)x\(self.format.height)")
        }
        if restored.contains(.frameDuration) {
            Log.app.warning("Camera frame rate changed while \(reason); restored \(self.format.frameRate) fps")
        }
    }

    public func stopRunning() async {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                if session.isRunning { session.stopRunning() }
                continuation.resume()
            }
        }
    }

    /// Sets (or clears) the recording handler. Called on the camera output queue for every frame.
    public func setSampleHandler(_ handler: SampleHandler?) {
        lock.withLock {
            // A new recording reports its own frame-size mismatch.
            if handler != nil { frameSizeCheck.reset() }
            self.handler = handler
        }
    }

    /// Adds the input and output and applies the chosen format in one configuration, so committing the new
    /// topology can't reconfigure the device afterwards.
    private static func configure(
        _ session: AVCaptureSession, device: AVCaptureDevice, output: AVCaptureVideoDataOutput,
        configuration: CameraConfiguration
    ) throws -> AppliedCameraFormat {
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            throw CaptureError.deviceUnavailable(error.localizedDescription)
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { throw CaptureError.deviceUnavailable("input rejected") }
        session.addInput(input)
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { throw CaptureError.deviceUnavailable("output rejected") }
        session.addOutput(output)
        return try applyFormat(device: device, configuration: configuration)
    }

    /// What ``applyFormat(device:configuration:)`` chose: the reported format and the device settings behind it.
    struct AppliedCameraFormat {
        var info: CameraFormatInfo
        var choice: CameraFormatChoice<AVCaptureDevice.Format>
    }

    /// Chooses the device format closest to the configuration and locks the frame rate.
    static func applyFormat(
        device: AVCaptureDevice, configuration: CameraConfiguration
    ) throws -> AppliedCameraFormat {
        let formats = device.formats
        let candidates = formats.map { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return CameraFormatCandidate(
                width: Int(dimensions.width), height: Int(dimensions.height),
                maxFrameRate: format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
        }
        guard
            let index = CameraFormatSelector.bestIndex(
                of: candidates, width: configuration.width, height: configuration.height,
                frameRate: Double(configuration.frameRate))
        else {
            throw CaptureError.deviceUnavailable("no video formats")
        }
        let chosen = formats[index]
        let duration = CameraFormatSelector.frameDuration(
            for: configuration.frameRate,
            in: chosen.videoSupportedFrameRateRanges.map {
                CameraFrameDurationRange(min: $0.minFrameDuration, max: $0.maxFrameDuration)
            })
        let rate = duration.map { 1 / $0.seconds } ?? candidates[index].maxFrameRate
        do {
            try device.lockForConfiguration()
            device.activeFormat = chosen
            if let duration {
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
            device.unlockForConfiguration()
        } catch {
            throw CaptureError.deviceUnavailable(error.localizedDescription)
        }
        let info = CameraFormatInfo(
            deviceID: device.uniqueID, name: device.localizedName, width: candidates[index].width,
            height: candidates[index].height, frameRate: Int(rate.rounded()))
        return AppliedCameraFormat(info: info, choice: CameraFormatChoice(format: chosen, frameDuration: duration))
    }
}

extension CameraCapture: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard let handler = lock.withLock({ handler }) else { return }
        checkFrameSize(sampleBuffer)
        Log.signposter.emitEvent("camera.frame")
        handler(Self.onHostClock(sampleBuffer, clock: session.synchronizationClock) ?? sampleBuffer)
    }

    public func captureOutput(
        _ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        lock.withLock { dropped += 1 }
    }

    /// Logs, once per recording, the first frame of another size than ``format`` (the size `webcam.mov` is encoded
    /// at), even when earlier frames matched. The writer crops such frames to fill rather than stretching them; this
    /// records that it happened.
    private func checkFrameSize(_ sampleBuffer: CMSampleBuffer) {
        guard let pixels = sampleBuffer.imageBuffer else { return }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard lock.withLock({ frameSizeCheck.isFirstMismatch(width: width, height: height) }) else { return }
        Log.app.warning(
            "Camera delivers \(width)x\(height), not the chosen \(self.format.width)x\(self.format.height)")
    }

    /// Converts the buffer's timestamps from the session's synchronisation clock to the host clock. Returns nil
    /// when no conversion is needed (the session already runs on the host clock).
    static func onHostClock(_ sampleBuffer: CMSampleBuffer, clock: CMClock?) -> CMSampleBuffer? {
        let host = CMClockGetHostTimeClock()
        guard let clock, clock != host else { return nil }
        return sampleBuffer.retimed { CMSyncConvertTime($0, from: clock, to: host) }
    }
}

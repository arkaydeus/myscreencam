import AVFoundation
import CoreMedia
import Testing

@testable import CaptureKit

private func cameraDevices() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified
    ).devices
}

/// Hardware camera checks. Serialized so the two tests never reconfigure the same device at once.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CameraFormatIntegrationTests {
    /// Exercise the AVFoundation boundary on every attached camera. A machine without a camera cannot run
    /// this hardware check; the selector's synthetic UVC and continuous-range cases still run everywhere.
    @Test(.enabled(if: !cameraDevices().isEmpty))
    func appliesSupportedDurationsAndReportsTheActiveRate() throws {
        for device in cameraDevices() {
            let original = DeviceConfiguration(device)
            defer { original.restore(device) }

            let dimensions = CMVideoFormatDescriptionGetDimensions(original.format.formatDescription)
            for requestedRate in [24, 30, 60] {
                let applied = try CameraCapture.applyFormat(
                    device: device,
                    configuration: CameraConfiguration(
                        deviceID: device.uniqueID, width: Int(dimensions.width),
                        height: Int(dimensions.height), frameRate: requestedRate))
                let info = applied.info
                // The remembered choice is the format the device was set to, one of its own formats.
                #expect(applied.choice.format == device.activeFormat)
                #expect(device.formats.contains(applied.choice.format))

                let activeDimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
                #expect(info.deviceID == device.uniqueID)
                #expect(info.name == device.localizedName)
                #expect(info.width == Int(activeDimensions.width))
                #expect(info.height == Int(activeDimensions.height))

                let ranges = device.activeFormat.videoSupportedFrameRateRanges
                let expectedDuration = try #require(
                    CameraFormatSelector.frameDuration(
                        for: requestedRate,
                        in: ranges.map { CameraFrameDurationRange(min: $0.minFrameDuration, max: $0.maxFrameDuration) })
                )
                let minDuration = device.activeVideoMinFrameDuration
                let maxDuration = device.activeVideoMaxFrameDuration
                #expect(applied.choice.frameDuration.map { CMTimeCompare($0, expectedDuration) == 0 } == true)
                #expect(CMTimeCompare(minDuration, expectedDuration) == 0)
                #expect(CMTimeCompare(maxDuration, expectedDuration) == 0)
                #expect(
                    ranges.contains {
                        CMTimeCompare(minDuration, $0.minFrameDuration) >= 0
                            && CMTimeCompare(minDuration, $0.maxFrameDuration) <= 0
                    })
                #expect(info.frameRate == Int((1 / minDuration.seconds).rounded()))

                // A discrete UVC rate must use the device's exact rational duration.
                if let discrete = ranges.first(where: {
                    CMTimeCompare($0.minFrameDuration, $0.maxFrameDuration) == 0
                        && abs($0.maxFrameRate - Double(requestedRate)) < 0.01
                }) {
                    #expect(CMTimeCompare(minDuration, discrete.minFrameDuration) == 0)
                }
            }
        }
    }

    /// macOS sessions can reconfigure the device's format and frame rate when they start. The frames must still be
    /// the size ``CameraCapture/format`` reports (the size `webcam.mov` is encoded at), and the device must run at
    /// the reported rate, on the first start and after a restart. Runs only where this process already has camera
    /// permission (never prompts).
    @Test(.enabled(if: AVCaptureDevice.authorizationStatus(for: .video) == .authorized && !cameraDevices().isEmpty))
    func deliversFramesAtTheChosenFormat() async throws {
        for device in cameraDevices() {
            let original = DeviceConfiguration(device)
            defer { original.restore(device) }
            let camera = try CameraCapture(configuration: CameraConfiguration(deviceID: device.uniqueID))
            let expected = CGSize(width: camera.format.width, height: camera.format.height)
            for run in 1...2 {
                let capture = await capture(from: camera, device: device, count: 5)
                let label = "\(device.localizedName) run \(run)"
                #expect(capture.sizes.count == 5, "\(label): too few frames within the deadline")
                #expect(capture.sizes.allSatisfy { $0 == expected }, "\(label): \(capture.sizes)")
                #expect(Int((1 / capture.minDuration.seconds).rounded()) == camera.format.frameRate, "\(label)")
                #expect(CMTimeCompare(capture.minDuration, capture.maxDuration) == 0, "\(label)")
            }
        }
    }

    /// Starts `camera`, collects up to `count` frame sizes (fewer if they don't arrive within `deadline`) and the
    /// device's frame durations while it runs, and stops it again whatever happens.
    private func capture(
        from camera: CameraCapture, device: AVCaptureDevice, count: Int, deadline: Duration = .seconds(5)
    ) async -> (sizes: [CGSize], minDuration: CMTime, maxDuration: CMTime) {
        let (stream, continuation) = AsyncStream.makeStream(of: CGSize.self)
        camera.setSampleHandler { buffer in
            guard let pixels = buffer.imageBuffer else { return }
            continuation.yield(CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)))
        }
        await camera.startRunning()
        let sizes = await values(from: stream, count: count, within: deadline)
        let durations = (device.activeVideoMinFrameDuration, device.activeVideoMaxFrameDuration)
        camera.setSampleHandler(nil)
        continuation.finish()
        await camera.stopRunning()
        return (sizes, durations.0, durations.1)
    }
}

/// A device's format and frame durations, to put back after a test changed them.
private struct DeviceConfiguration {
    let format: AVCaptureDevice.Format
    let minDuration: CMTime
    let maxDuration: CMTime

    init(_ device: AVCaptureDevice) {
        format = device.activeFormat
        minDuration = device.activeVideoMinFrameDuration
        maxDuration = device.activeVideoMaxFrameDuration
    }

    func restore(_ device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.activeVideoMinFrameDuration = minDuration
            device.activeVideoMaxFrameDuration = maxDuration
            device.unlockForConfiguration()
        } catch {
            Issue.record("Could not restore camera configuration: \(error)")
        }
    }
}

/// Up to `count` values from `stream`: fewer when `deadline` passes first or the stream ends. Never hangs.
func values<Element: Sendable>(
    from stream: AsyncStream<Element>, count: Int, within deadline: Duration
) async -> [Element] {
    await withTaskGroup(of: [Element]?.self) { group in
        group.addTask {
            var collected: [Element] = []
            // Cancelling ends the iteration, so a timed-out wait still returns what arrived.
            for await value in stream {
                collected.append(value)
                if collected.count >= count { break }
            }
            return collected
        }
        group.addTask {
            try? await Task.sleep(for: deadline)
            return nil
        }
        var collected: [Element] = []
        for await result in group {
            if let result { collected = result }
            group.cancelAll()
        }
        return collected
    }
}

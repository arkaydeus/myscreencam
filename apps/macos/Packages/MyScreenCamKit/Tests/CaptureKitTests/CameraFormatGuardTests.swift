import CoreMedia
import Testing

@testable import CaptureKit

/// A stand-in camera whose format is a plain name.
private final class FakeCamera: CameraFormatConfigurable {
    var activeFormat: String
    var activeVideoMinFrameDuration: CMTime
    var activeVideoMaxFrameDuration: CMTime

    init(format: String, fps: Int32) {
        activeFormat = format
        activeVideoMinFrameDuration = CMTime(value: 1, timescale: fps)
        activeVideoMaxFrameDuration = CMTime(value: 1, timescale: fps)
    }
}

struct CameraFormatChoiceTests {
    private let choice = CameraFormatChoice(format: "1280x720", frameDuration: CMTime(value: 1, timescale: 30))

    @Test func leavesAMatchingDeviceAlone() {
        let device = FakeCamera(format: "1280x720", fps: 30)
        #expect(choice.restore(on: device).isEmpty)
    }

    @Test func restoresTheFormatAndItsRate() {
        let device = FakeCamera(format: "640x480", fps: 15)
        #expect(choice.restore(on: device) == [.format, .frameDuration])
        #expect(device.activeFormat == "1280x720")
        #expect(device.activeVideoMinFrameDuration == CMTime(value: 1, timescale: 30))
        #expect(device.activeVideoMaxFrameDuration == CMTime(value: 1, timescale: 30))
    }

    /// Same format, different rate: the rate is still put back.
    @Test func restoresARateThatDriftedWithinTheSameFormat() {
        let device = FakeCamera(format: "1280x720", fps: 24)
        #expect(choice.restore(on: device) == [.frameDuration])
        #expect(device.activeVideoMinFrameDuration == CMTime(value: 1, timescale: 30))
        #expect(device.activeVideoMaxFrameDuration == CMTime(value: 1, timescale: 30))
    }

    @Test func restoresAHalfDriftedRate() {
        let device = FakeCamera(format: "1280x720", fps: 30)
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 15)
        #expect(choice.restore(on: device) == [.frameDuration])
        #expect(device.activeVideoMaxFrameDuration == CMTime(value: 1, timescale: 30))
    }

    /// Without a chosen duration, the device's own rate is left as it is.
    @Test func leavesTheRateAloneWhenNoneWasChosen() {
        let choice = CameraFormatChoice(format: "1280x720", frameDuration: nil)
        let device = FakeCamera(format: "640x480", fps: 24)
        #expect(choice.restore(on: device) == [.format])
        #expect(device.activeVideoMinFrameDuration == CMTime(value: 1, timescale: 24))
    }
}

struct FrameSizeCheckTests {
    /// Which of `sizes` the check reports, in order.
    private func reports(_ check: inout FrameSizeCheck, _ sizes: [(Int, Int)]) -> [Bool] {
        sizes.map { check.isFirstMismatch(width: $0.0, height: $0.1) }
    }

    @Test func reportsTheFirstMismatchEvenAfterMatchingFrames() {
        var check = FrameSizeCheck(width: 1280, height: 720)
        let sizes = [(1280, 720), (1280, 720), (960, 720), (960, 720), (640, 480)]
        #expect(reports(&check, sizes) == [false, false, true, false, false])
    }

    @Test func resetReportsAgainForTheNextRecording() {
        var check = FrameSizeCheck(width: 1280, height: 720)
        #expect(reports(&check, [(960, 720)]) == [true])
        check.reset()
        #expect(reports(&check, [(1280, 720), (960, 720), (960, 720)]) == [false, true, false])
    }
}

struct BoundedWaitTests {
    /// A camera that never delivers must fail the test quickly, not hang it.
    @Test func returnsNothingWhenTheStreamNeverYields() async {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
        defer { continuation.finish() }
        let start = ContinuousClock.now
        let got = await values(from: stream, count: 1, within: .milliseconds(200))
        #expect(got.isEmpty)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func keepsWhatArrivedBeforeTheDeadline() async {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
        defer { continuation.finish() }
        continuation.yield(1)
        continuation.yield(2)
        #expect(await values(from: stream, count: 5, within: .milliseconds(200)) == [1, 2])
    }

    @Test func stopsAtTheCount() async {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
        defer { continuation.finish() }
        for i in 1...10 { continuation.yield(i) }
        #expect(await values(from: stream, count: 3, within: .seconds(5)) == [1, 2, 3])
    }
}

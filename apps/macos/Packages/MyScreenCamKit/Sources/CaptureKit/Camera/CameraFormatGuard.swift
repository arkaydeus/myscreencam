import AVFoundation
import CoreMedia

/// The parts of `AVCaptureDevice` that keeping a chosen format touches, so the logic can be tested without a camera.
protocol CameraFormatConfigurable: AnyObject {
    associatedtype Format: Equatable
    var activeFormat: Format { get set }
    var activeVideoMinFrameDuration: CMTime { get set }
    var activeVideoMaxFrameDuration: CMTime { get set }
}

extension AVCaptureDevice: CameraFormatConfigurable {}

/// What ``CameraFormatChoice/restore(on:)`` had to put back.
struct CameraFormatRestored: OptionSet {
    let rawValue: Int
    static let format = CameraFormatRestored(rawValue: 1 << 0)
    static let frameDuration = CameraFormatRestored(rawValue: 1 << 1)
}

/// The device format and frame duration ``CameraCapture`` chose. `frameDuration` is nil when no supported
/// duration matched the requested rate, so the format's default rate was left alone.
struct CameraFormatChoice<Format: Equatable> {
    var format: Format
    var frameDuration: CMTime?

    /// Re-applies the choice wherever the device drifted from it: the format, and (independently) the frame
    /// duration when one was chosen. Call with the device's configuration locked.
    @discardableResult
    func restore<Device: CameraFormatConfigurable>(on device: Device) -> CameraFormatRestored
    where Device.Format == Format {
        var restored: CameraFormatRestored = []
        if device.activeFormat != format {
            device.activeFormat = format
            restored.insert(.format)
        }
        if let frameDuration,
            CMTimeCompare(device.activeVideoMinFrameDuration, frameDuration) != 0
                || CMTimeCompare(device.activeVideoMaxFrameDuration, frameDuration) != 0
        {
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
            restored.insert(.frameDuration)
        }
        return restored
    }
}

/// Spots the first frame of a recording whose size differs from the size the camera was configured for.
struct FrameSizeCheck {
    let width: Int
    let height: Int
    private(set) var reported = false

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// True for the first mismatched frame only; matching frames never use up the report.
    mutating func isFirstMismatch(width: Int, height: Int) -> Bool {
        guard !reported, width != self.width || height != self.height else { return false }
        reported = true
        return true
    }

    /// Starts over, so the next recording reports its own first mismatch.
    mutating func reset() { reported = false }
}

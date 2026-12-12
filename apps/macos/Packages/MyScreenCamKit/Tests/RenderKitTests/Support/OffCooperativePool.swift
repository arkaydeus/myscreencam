import CoreImage
import CoreVideo
import Dispatch

@testable import RenderKit

/// Runs blocking Core Image work (a render, a rasterize, or building a snapshot or frame that rasterizes) on a
/// dispatch queue instead of a Swift concurrency thread.
///
/// `RenderContext.shared` lets one render in at a time, and a render that segments a person runs Vision while it
/// holds the context; Vision then needs a thread from the cooperative pool to finish. Tests rendering in parallel
/// on the pool can fill every one of its threads (one per core) waiting for the context, and the holder then
/// never finishes: the whole bundle deadlocks. The app only renders on AVFoundation's dispatch queues; tests do
/// the same through this.
///
/// `body` runs on another thread, outside the test's task: check results (`#expect`, `#require`) after it returns.
func offCooperativePool<T>(_ body: @escaping () throws -> T) async throws -> T {
    let work = Unchecked(body)
    let result = try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Unchecked<T>, any Error>) in
        renderQueue.async {
            do {
                continuation.resume(returning: Unchecked(try work.value()))
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
    return result.value
}

/// Renders `image` into a new `width`×`height` BGRA buffer, off the cooperative pool, and reads it back.
func renderedBitmap(_ image: CIImage, width: Int, height: Int) async throws -> Bitmap {
    try await offCooperativePool {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let output = buffer else { throw TestRenderError.noPixelBuffer(width: width, height: height) }
        try RenderContext.render(image, into: output)
        return Bitmap(pixelBuffer: output)
    }
}

enum TestRenderError: Error {
    case noPixelBuffer(width: Int, height: Int)
}

private let renderQueue = DispatchQueue(
    label: "com.myscreencam.tests.render", qos: .userInitiated, attributes: .concurrent)

/// Carries values between the test's task and the render queue; each is used by one side at a time.
private final class Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

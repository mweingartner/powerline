import AVFoundation
import CoreGraphics
import CoreVideo

enum SessionMovie {
    // A temporary sibling keeps an existing movie intact if encoding fails
    // or the user cancels halfway through a long recording.
    @concurrent static func write(_ session: Recording, to url: URL, fahrenheit: Bool, includeModels: Bool = true,
                                  progress: @MainActor @Sendable (Double) -> Void) async throws {
        guard !session.frames.isEmpty else { throw SessionError.noSamples }
        let temporary = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).mov")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: temporary) }
        let writer = try AVAssetWriter(outputURL: temporary, fileType: .mov)
        let board = SessionBoard(session, fahrenheit: fahrenheit, includeModels: includeModels)
        let width = SessionBoard.width, height = board.movieHeight
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false,
                                             AVVideoMaxKeyFrameIntervalKey: 5]
        ])
        // Keep the track on the same clock used for presentation times.
        // A 600 Hz track can round a requested sample into the next frame.
        writer.movieTimeScale = 60_000
        input.mediaTimeScale = 60_000
        guard writer.canAdd(input) else { throw SessionError.movie }
        let attributes = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                        size: .init(width: width, height: height))
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        let pool = receiver.pixelBufferPool
        // Preserve rate changes between hardware frames, including the
        // transition back to a missing reading when a stream stops.
        let instants = (session.frames.map(\.elapsed) + board.movieEvents.filter { $0 < session.length }).sorted()
        var times: [Double] = []
        for t in instants where times.isEmpty || t - (times.last ?? 0) > 0.002 { times.append(t) }
        for (i, instant) in times.enumerated() {
            try Task.checkCancellation()
            let pixel = try autoreleasepool {
                var buffer = try pool?.makeMutablePixelBuffer() ?? CVMutablePixelBuffer(attributes)
                try buffer.accessUnsafeMutableRawPlaneBytes { planes in
                    guard let plane = planes.first, let base = plane.bytes.baseAddress,
                          let context = CGContext(data: base, width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: plane.properties.bytesPerRow,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                                    CGImageAlphaInfo.premultipliedFirst.rawValue)
                    else { throw SessionError.movie }
                    context.translateBy(x: 0, y: CGFloat(height))
                    context.scaleBy(x: 1, y: -1)
                    board.draw(context, at: instant, movie: true)
                }
                return CVReadOnlyPixelBuffer(buffer)
            }
            try await receiver.append(pixel, with: CMTime(seconds: instant, preferredTimescale: 60_000))
            if i % 5 == 0 { await progress(Double(i + 1) / Double(times.count)) }
        }
        // Give a final sample taken at Stop a nonzero presentation duration.
        let duration = max(session.length, (session.frames.last?.elapsed ?? 0) + 1 / 30.0)
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 60_000))
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? SessionError.movie }
        try Task.checkCancellation()
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: url)
        }
        await progress(1)
    }
}

import AVFoundation
import ScreenCaptureKit
import TrioCore

/// Compresses screen frames straight to disk. All mutable state belongs to `queue`.
final class RecordingWriter: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "local.trio.recording", qos: .userInitiated)
    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    #if DEBUG
    nonisolated(unsafe) static var capturedTags = ""
    #endif
    private var lastBuffer: CVPixelBuffer?
    private var lastTime = CMTime.invalid
    private var isFinished = false
    private var hasReportedStop = false
    private let onStop: @Sendable () -> Void

    init(url: URL, plan: RecordingPlan, recordsAudio: Bool, onStop: @escaping @Sendable () -> Void) throws {
        self.url = url
        self.onStop = onStop
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // Written in short pieces, so a crash or a full disk costs seconds rather than the whole recording.
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: plan.bitRate,
                AVVideoExpectedSourceFrameRateKey: RecordingPlan.framesPerSecond,
                AVVideoMaxKeyFrameIntervalDurationKey: 4,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        if recordsAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audio = input
        } else {
            audio = nil
        }
        super.init()
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isFinished, sample.isValid else { return }
        if writer.status == .failed { return reportStop() }
        switch type {
        case .screen:
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
            guard let status = attachments?.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue, let buffer = sample.imageBuffer else { return }
            append(buffer, at: sample.presentationTimeStamp)
        case .audio:
            if lastTime.isValid, let audio, audio.isReadyForMoreMediaData { audio.append(sample) }
        default: break
        }
    }

    private func append(_ buffer: CVPixelBuffer, at time: CMTime) {
        if !lastTime.isValid { writer.startSession(atSourceTime: time) } else if time <= lastTime { return }
        #if DEBUG
        if lastBuffer == nil { Self.capturedTags = [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey].map { CVBufferCopyAttachment(buffer, $0, nil).map { "\($0)" } ?? "none" }.joined(separator: " ") }
        #endif
        // The frames hold sRGB values but arrive labelled BT.709, which would make the video look washed out.
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        lastBuffer = buffer
        guard video.isReadyForMoreMediaData, adaptor.append(buffer, withPresentationTime: time) else { return }
        lastTime = time
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { queue.async { self.reportStop() } }

    private func reportStop() {
        guard !hasReportedStop, !isFinished else { return }
        hasReportedStop = true
        onStop()
    }

    /// A still screen sends no frames, so the last one is repeated at the end to keep the full length.
    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                isFinished = true
                guard lastTime.isValid, writer.status == .writing else {
                    let error = writer.error ?? CocoaError(.fileWriteUnknown)
                    if writer.status == .writing { writer.cancelWriting() }
                    return continuation.resume(throwing: error)
                }
                let end = CMClockGetTime(CMClockGetHostTimeClock())
                for _ in 0..<50 where !video.isReadyForMoreMediaData { usleep(10_000) }
                if let lastBuffer, end > lastTime, video.isReadyForMoreMediaData { adaptor.append(lastBuffer, withPresentationTime: end) }
                writer.endSession(atSourceTime: max(end, lastTime))
                lastBuffer = nil
                video.markAsFinished()
                audio?.markAsFinished()
                writer.finishWriting { [self] in
                    if writer.status == .completed {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: writer.error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
        }
    }

    func discard() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                isFinished = true
                lastBuffer = nil
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: url)
                continuation.resume()
            }
        }
    }
}

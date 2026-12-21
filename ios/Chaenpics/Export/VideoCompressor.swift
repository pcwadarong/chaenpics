import AVFoundation

/// 동영상을 H.264 MP4로 다시 압축해 작게 만든다. 받은 파일은 읽기만 한다.
/// AVAssetWriter는 기기에서 하드웨어 인코더를 쓴다. 한 번에 하나만 만들고, 같은 영상을 둘로 나눠 돌리지 않는다.
enum VideoCompressor {
    /// `url`을 `video`의 상자에 맞춰 `copy`에 쓴다. 위치 빼기와 날짜 쓰기는 원본 화질의 사본과 같은 규칙을 따른다.
    /// HDR은 보통 밝기(SDR, BT.709)로 바꾼다. 블로그와 메신저가 HDR 영상을 너무 밝거나 바랜 색으로 보여 준다.
    static func compress(
        _ url: URL, to copy: URL, video: ExportSettings.Video, date: ShotTime?, removesLocation: Bool,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let original = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let source = try await Source(original)
        let sourceCreation = try MovieFile(url).creationTime()
        let job = try await Job(source: source, video: video, copy: copy)
        job.writer.metadata = try await VideoCopy.metadata(for: original, type: .mp4, date: date, removesLocation: removesLocation)
        try await job.run(progress: progress)
        // 공간이 모자라면 표만 쓰고 샘플은 쓰지 못한 채 끝났다고 할 수 있다.
        guard await isComplete(copy, comparedTo: source) else { throw ExportCopyError.notApplied }
        try await VideoCopy.finish(copy, sourceCreation: sourceCreation, date: date, removesLocation: removesLocation)
    }

    /// 표에 적힌 샘플이 모두 파일에 있고, 화면 트랙 하나와 (원본에 소리가 있으면) 소리 트랙 하나가 비지 않았으며 길이가 원본과 맞는지.
    /// 다시 압축해서 바이트 수는 비교할 수 없다. 길이는 초당 화면 수를 줄이거나 소리를 다시 나누면 조금 달라질 수 있어 0.2초까지 본다.
    static func isComplete(_ copy: URL, comparedTo source: Source) async -> Bool {
        guard (try? MovieFile(copy).hasAllSamples()) == true,
              let tracks = try? await AVURLAsset(url: copy).load(.tracks).filter({ [.video, .audio].contains($0.mediaType) })
        else { return false }
        var made: [(type: AVMediaType, bytes: Int64, duration: Double)] = []
        for track in tracks {
            guard let (bytes, range) = try? await track.load(.totalSampleDataLength, .timeRange) else { return false }
            made.append((track.mediaType, bytes, range.duration.seconds))
        }
        var expected: [(AVMediaType, Double)] = [(.video, source.pictureDuration)]
        if let sound = source.soundDuration { expected.append((.audio, sound)) }
        return made.count == expected.count && zip(made, expected).allSatisfy { made, expected in
            made.type == expected.0 && made.bytes > 0 && abs(made.duration - expected.1) <= 0.2
        }
    }

    /// 원본에서 읽을 것. 꺼져 있는 트랙은 기기가 재생하지 않는 것이라 넣지 않는다.
    struct Source: @unchecked Sendable {
        let asset: AVAsset
        let picture: AVAssetTrack
        /// 켜져 있는 소리 트랙. 여러 개면 하나로 섞는다.
        let sounds: [AVAssetTrack]
        let duration: CMTime
        /// 화면 방향을 돌린 뒤의 크기.
        let shownSize: CGSize
        let transform: CGAffineTransform
        let naturalSize: CGSize
        let frameRate: Float
        let pictureDuration: Double
        let soundDuration: Double?

        init(_ asset: AVAsset) async throws {
            var pictures: [AVAssetTrack] = [], sounds: [AVAssetTrack] = []
            for track in try await asset.load(.tracks) {
                guard try await track.load(.isEnabled) else { continue }
                if track.mediaType == .video { pictures.append(track) }
                if track.mediaType == .audio { sounds.append(track) }
            }
            guard let picture = pictures.first else { throw ExportCopyError.unsupported }
            let (naturalSize, transform, frameRate, range) = try await picture.load(
                .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange
            )
            let shown = CGRect(origin: .zero, size: naturalSize).applying(transform)
            guard shown.width >= 2, shown.height >= 2 else { throw ExportCopyError.unsupported }
            var soundDuration: Double?
            for sound in sounds { soundDuration = max(soundDuration ?? 0, try await sound.load(.timeRange).duration.seconds) }
            (self.asset, self.picture, self.sounds) = (asset, picture, sounds)
            duration = try await asset.load(.duration)
            shownSize = shown.size
            (self.transform, self.naturalSize, self.frameRate) = (transform, naturalSize, frameRate)
            pictureDuration = range.duration.seconds
            self.soundDuration = soundDuration
        }
    }

    /// 읽고 쓰는 한 번의 일. AVFoundation의 객체는 Sendable이 아니지만, 아래 큐 두 개와 취소 처리에서만 만진다.
    private final class Job: @unchecked Sendable {
        let writer: AVAssetWriter
        private let reader: AVAssetReader
        private let pictureOutput: AVAssetReaderVideoCompositionOutput
        private let pictureInput: AVAssetWriterInput
        private let sound: (output: AVAssetReaderAudioMixOutput, input: AVAssetWriterInput)?
        private let duration: Double

        init(source: Source, video: ExportSettings.Video, copy: URL) async throws {
            let size = video.size(fitting: Int(source.shownSize.width.rounded()), Int(source.shownSize.height.rounded()))
            // 슬로 모션처럼 초당 화면이 많은 영상은 60으로 줄인다. 블로그와 메신저는 그보다 많아도 60으로 보여 준다.
            let frameRate = source.frameRate > 0 ? min(60, source.frameRate.rounded()) : 30

            let composition = AVMutableVideoComposition()
            composition.renderSize = CGSize(width: size.width, height: size.height)
            composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
            // HDR(HLG, PQ, 돌비 비전)도 BT.709로 그려 보통 밝기로 바꾼다.
            composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: source.duration)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: source.picture)
            // 세로로 찍은 화면은 돌리는 값에 옮기는 값이 함께 들어 있지 않을 수 있어, 돌린 뒤 왼쪽 위로 옮기고 줄인다.
            let shown = CGRect(origin: .zero, size: source.naturalSize).applying(source.transform)
            layer.setTransform(
                source.transform
                    .concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
                    .concatenating(CGAffineTransform(scaleX: CGFloat(size.width) / shown.width, y: CGFloat(size.height) / shown.height)),
                at: .zero
            )
            instruction.layerInstructions = [layer]
            composition.instructions = [instruction]

            reader = try AVAssetReader(asset: source.asset)
            pictureOutput = AVAssetReaderVideoCompositionOutput(videoTracks: [source.picture], videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            pictureOutput.videoComposition = composition
            pictureOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(pictureOutput) else { throw ExportCopyError.unsupported }
            reader.add(pictureOutput)

            writer = try AVAssetWriter(outputURL: copy, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            pictureInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: size.width,
                AVVideoHeightKey: size.height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: video.videoBitRate(width: size.width, height: size.height),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoExpectedSourceFrameRateKey: frameRate,
                    AVVideoMaxKeyFrameIntervalKey: Int(frameRate) * 2,
                ],
            ])
            pictureInput.expectsMediaDataInRealTime = false
            guard writer.canAdd(pictureInput) else { throw ExportCopyError.unsupported }
            writer.add(pictureInput)

            if source.sounds.isEmpty {
                sound = nil
            } else {
                let output = AVAssetReaderAudioMixOutput(audioTracks: source.sounds, audioSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ])
                output.alwaysCopiesSampleData = false
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: ExportSettings.Video.audioBitRate,
                ])
                input.expectsMediaDataInRealTime = false
                guard reader.canAdd(output), writer.canAdd(input) else { throw ExportCopyError.unsupported }
                reader.add(output)
                writer.add(input)
                sound = (output, input)
            }
            duration = max(source.duration.seconds, 0.001)
        }

        func run(progress: @escaping @Sendable (Double) -> Void) async throws {
            try await withTaskCancellationHandler {
                guard reader.startReading() else { throw reader.error ?? ExportCopyError.unsupported }
                guard writer.startWriting() else { throw writer.error ?? ExportCopyError.notApplied }
                writer.startSession(atSourceTime: .zero)
                // 화면마다 알리면 너무 잦아서 1%가 바뀔 때만 알린다.
                var percent = -1
                async let picture: Void = pump(pictureOutput, into: pictureInput, label: "picture") { [duration] time in
                    let now = Int(min(1, max(0, time.seconds / duration)) * 100)
                    guard now != percent else { return }
                    percent = now
                    progress(Double(now) / 100)
                }
                async let sound: Void = pump(self.sound?.output, into: self.sound?.input, label: "sound") { _ in }
                _ = await (picture, sound)
                try Task.checkCancellation()
                if reader.status == .failed { throw reader.error ?? ExportCopyError.notApplied }
                guard writer.status == .writing else { throw writer.error ?? ExportCopyError.notApplied }
                await writer.finishWriting()
                guard writer.status == .completed else { throw writer.error ?? ExportCopyError.notApplied }
            } onCancel: {
                reader.cancelReading()
                writer.cancelWriting()
            }
        }

        /// 쓸 자리가 날 때마다 읽은 샘플을 넘긴다. 다 읽었거나 쓰기가 멈추면 돌아온다.
        private func pump(
            _ output: AVAssetReaderOutput?, into input: AVAssetWriterInput?, label: String, wrote: @escaping (CMTime) -> Void
        ) async {
            guard let output, let input else { return }
            await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
                var isDone = false
                input.requestMediaDataWhenReady(on: DispatchQueue(label: "VideoCompressor.\(label)")) { [self] in
                    guard !isDone else { return }
                    while input.isReadyForMoreMediaData {
                        guard writer.status == .writing, reader.status == .reading,
                              let sample = output.copyNextSampleBuffer()
                        else {
                            if writer.status == .writing { input.markAsFinished() }
                            isDone = true
                            return finished.resume()
                        }
                        guard input.append(sample) else {
                            isDone = true
                            return finished.resume()
                        }
                        wrote(CMSampleBufferGetPresentationTimeStamp(sample))
                    }
                }
            }
        }
    }
}

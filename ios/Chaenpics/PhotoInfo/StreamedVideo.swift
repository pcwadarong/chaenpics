import AVFoundation
import UniformTypeIdentifiers

/// `OriginalStream`을 AVPlayer가 읽는 동영상으로 잇는다. 재생기가 바이트 범위를 달라고 하면 그 범위만 받아 넘긴다.
///
/// AVPlayer에 서명된 주소를 바로 주지 않는다. 그 주소는 5분 뒤 만료되는데 AVPlayer는 다시 받을 줄 모르고,
/// 로그인 헤더를 붙이면 R2로 따라가 거절당한다. 앱이 정한 주소(`chaenpics-video://`)를 주면 AVFoundation이 바이트를 이 로더에게 묻는다.
final class StreamedVideo: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let asset: AVURLAsset
    private let stream: any OriginalStream
    private let contentType: String
    private let queue = DispatchQueue(label: "StreamedVideo")
    /// 진행 중인 요청. `queue`에서만 만진다.
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    static let scheme = "chaenpics-video"

    init(stream: any OriginalStream, fileExtension: String, mime: String) {
        self.stream = stream
        contentType = Self.contentType(mime: mime, fileExtension: fileExtension)
        let ext = fileExtension.isEmpty ? "mov" : fileExtension.lowercased()
        asset = AVURLAsset(
            url: URL(string: "\(Self.scheme)://original/\(UUID().uuidString).\(ext)")!,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        super.init()
        // 로더는 약하게 잡혀서, 이 값을 들고 있는 동안만 읽힌다.
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    convenience init(photo: Photo, stream: any OriginalStream) {
        let ext = (photo.fileName as NSString).pathExtension
        self.init(stream: stream, fileExtension: ext.isEmpty ? (photo.r2Key as NSString).pathExtension : ext, mime: photo.mime)
    }

    /// AVFoundation이 아는 형식 이름. 사진 정보의 mime이 먼저이고, 모르면 확장자, 그것도 모르면 QuickTime으로 본다.
    static func contentType(mime: String, fileExtension: String) -> String {
        // R2는 `application/octet-stream`으로 답하기도 하고, 모르는 이름은 `dyn.`으로 시작하는 빈 형식이 된다. 동영상 형식일 때만 쓴다.
        let type = [UTType(mimeType: mime), UTType(filenameExtension: fileExtension)]
            .compactMap(\.self)
            .first { $0.conforms(to: .audiovisualContent) }
        return (type ?? .quickTimeMovie).identifier
    }

    /// 화면을 닫거나 넘기면 부른다. 받고 있던 조각을 모두 멈춘다.
    func cancel() {
        queue.async { [self] in
            for load in loads.values { load.cancel() }
            loads = [:]
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard loadingRequest.request.url?.scheme == Self.scheme else { return false }
        let key = ObjectIdentifier(loadingRequest)
        let request = loadingRequest
        let task = Task { [stream, contentType, queue] in
            do {
                let total = try await stream.length()
                if let info = request.contentInformationRequest {
                    info.contentType = contentType
                    info.contentLength = total
                    info.isByteRangeAccessSupported = true
                }
                if let data = request.dataRequest {
                    let start = data.currentOffset
                    let end = data.requestsAllDataToEndOfResource
                        ? total : min(total, data.requestedOffset + Int64(data.requestedLength))
                    if start < end {
                        for try await chunk in stream.read(start..<end) {
                            try Task.checkCancellation()
                            data.respond(with: chunk)
                        }
                    }
                }
                try Task.checkCancellation()
                request.finishLoading()
            } catch {
                // 취소한 요청에는 답하지 않는다. AVFoundation이 이미 버렸다.
                if !Task.isCancelled, !request.isCancelled { request.finishLoading(with: Self.playbackError(error)) }
            }
            queue.async { [weak self] in self?.loads[key] = nil }
        }
        loads[key] = task
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        loads.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    /// AVFoundation에 넘기는 오류. 서명된 주소나 로그인 값이 들어가지 않게 우리 오류로만 넘긴다.
    private static func playbackError(_ error: any Error) -> NSError {
        NSError(domain: "Chaenpics.StreamedVideo", code: (error as? APIError).map(code) ?? 0)
    }

    private static func code(_ error: APIError) -> Int {
        switch error {
        case .unreachable: 1
        case .fileMissing: 2
        case .fileLinkRefused: 3
        case .server, .invalidResponse, .listNeverEnds: 4
        }
    }
}

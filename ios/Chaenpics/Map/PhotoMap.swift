import MapKit
import SwiftUI

/// 지도가 지금 보여 주는 핀. `version`이 지금 사진과 다르면 옛 사진으로 묶은 것이라, 지도 밖(검색의 그리드)에서는 쓰지 않는다.
/// 지도 안에서도 같은 `framing`(같은 검색어)에서 다시 묶는 동안만 그리고, 누르지 못하게 한다.
struct ShownPins<Version: Equatable & Sendable>: Sendable {
    let version: Version
    let pins: PhotoPins
}

/// 사진을 네모 핀으로 묶어 보이는 지도. 지도를 옮기거나 확대하면 보이는 범위로 다시 묶는다.
struct PhotoMap<Version: Equatable & Sendable, Framing: Equatable>: View {
    let photos: [Photo]
    /// `photos`가 바뀌었는지. 사진이 많을 때 배열을 통째로 견주지 않으려고 쓴다.
    let version: Version
    /// 이 값이 바뀔 때만 모든 사진이 보이게 다시 맞춘다. 사진을 고칠 때마다 맞추면 확대해 둔 범위가 풀린다.
    let framing: Framing
    let repository: any PhotoRepository
    /// 고르는 중에는 지도를 움직이지 못한다. 보이는 범위가 바뀌면 고른 사진이 그리드에서 빠진다.
    let isLocked: Bool
    @Binding var shown: ShownPins<Version>?
    /// 확대해도 더 나뉘지 않는 핀을 눌렀을 때.
    let open: (PhotoPin) -> Void

    @State private var position: MapCameraPosition = .automatic
    /// 모든 사진이 보이게 맞춘 `framing`. 사진을 열었다 돌아오면 `task`가 다시 돌아도 보던 범위와 확대를 지킨다.
    @State private var framed: Framing?
    /// 화면에 보이는 지도 범위. 움직임이 끝났을 때만 바뀐다.
    @State private var visible: MKMapRect?
    @State private var mapWidth: CGFloat = 0
    /// 이 지도가 `shown`을 묶었을 때의 `framing`. 다른 검색어나 앞서 사라진 지도가 남긴 핀은 그리지 않는다.
    @State private var pinsFraming: Framing?

    /// 이 값이 바뀌면 다시 묶는다.
    private struct Job: Equatable {
        let version: Version
        let visible: MKMapRect?
        let width: CGFloat

        static func == (lhs: Self, rhs: Self) -> Bool {
            let sameRect = switch (lhs.visible, rhs.visible) {
            case let (one?, other?): MKMapRectEqualToRect(one, other)
            case (nil, nil): true
            default: false
            }
            return lhs.version == rhs.version && sameRect && lhs.width == rhs.width
        }
    }

    var body: some View {
        let pins = Self.drawnPins(shown, version: version, framing: framing, pinsFraming: pinsFraming)
        // 옛 사진으로 묶은 핀은 보이기만 한다. 누르면 지금 결과에 없는 사진이 열릴 수 있다.
        let isCurrent = shown?.version == version

        Map(position: $position, interactionModes: isLocked ? [] : [.pan, .zoom]) {
            ForEach(pins?.pins ?? []) { pin in
                Annotation("", coordinate: pin.coordinate, anchor: .center) {
                    Button { tap(pin) } label: { PinView(pin: pin, repository: repository) }
                        .buttonStyle(.plain)
                        .disabled(isLocked || !isCurrent)
                        .accessibilityLabel(Self.spokenName(of: pin))
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .onMapCameraChange(frequency: .onEnd) { visible = $0.rect }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mapWidth = $0 }
        // 시안은 아래 왼쪽이지만 그 자리에는 지도의 "법적 정보" 링크가 있어 가리면 안 된다.
        .overlay(alignment: .topLeading) {
            if let name = pins?.mainName {
                Text(name)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Theme.Colors.surface)
                    .border(Theme.Colors.ink, width: 1)
                    .padding(10)
                    .accessibilityHidden(true)
            }
        }
        .task(id: framing) {
            guard framed != framing else { return }
            // 사진 수만큼 돌아서 메인 스레드 밖에서 계산한다.
            let photos = photos
            let rect = await Task.detached(priority: .userInitiated) { PhotoPins.fittingRect(for: photos) }.value
            guard !Task.isCancelled, let rect else { return }
            position = .rect(rect)
            framed = framing
        }
        .task(id: Job(version: version, visible: visible, width: mapWidth)) {
            guard let visible, mapWidth > 0 else { return }
            let photos = photos
            let version = version
            // 칸 한 변의 화면 길이를 지도 단위로 바꾼다. 묶기는 사진 수만큼 돌아서 메인 스레드 밖에서 한다.
            let cellSize = visible.width * Self.cellPoints / mapWidth
            let pins = await Task.detached(priority: .userInitiated) {
                PhotoPins(photos: photos, in: visible, cellSize: cellSize)
            }.value
            guard !Task.isCancelled else { return }
            shown = ShownPins(version: version, pins: pins)
            pinsFraming = framing
        }
    }

    private func tap(_ pin: PhotoPin) {
        if pin.isOnePlace {
            open(pin)
        } else {
            withAnimation { position = .rect(pin.bounds.padded(minimumMeters: 0)) }
        }
    }

    /// 그릴 핀. 지금 사진으로 묶은 핀이거나, 이 지도가 같은 `framing`에서 묶은 옛 핀이다.
    /// 같은 검색어에서 다시 묶는 동안 옛 핀을 두어 사진을 고치거나 다시 읽을 때 깜빡이지 않게 한다.
    static func drawnPins(
        _ shown: ShownPins<Version>?, version: Version, framing: Framing, pinsFraming: Framing?
    ) -> PhotoPins? {
        guard let shown, shown.version == version || pinsFraming == framing else { return nil }
        return shown.pins
    }

    static func spokenName(of pin: PhotoPin) -> String {
        [pin.name, "사진 \(pin.count.photoCountText)"].compactMap(\.self).joined(separator: ", ")
    }

    /// 한 칸의 화면 길이. 가장 큰 핀(46)과 장 수 표시가 옆 칸의 핀과 겹치지 않을 만큼이다.
    static var cellPoints: CGFloat { 64 }
}

/// 대표 사진을 채운 네모 핀. 장 수가 많을수록 크고, 두 장 이상이면 오른쪽 위에 장 수를 단다.
private struct PinView: View {
    let pin: PhotoPin
    let repository: any PhotoRepository

    var body: some View {
        let edge = Self.edge(for: pin.count)

        ThumbnailView(photoId: pin.coverId, editJson: pin.coverEditJson, repository: repository)
            .frame(width: edge, height: edge)
            .border(Theme.Colors.Fixed.ink, width: 2)
            .overlay(alignment: .topTrailing) {
                if pin.count > 1 {
                    Text(pin.count.countText)
                        .font(Theme.Fonts.meta(.small))
                        .foregroundStyle(Theme.Colors.Fixed.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Theme.Colors.Fixed.ink)
                        .fixedSize()
                        .offset(x: 10, y: -10)
                }
            }
            // 작은 핀도 손가락으로 누를 수 있게 누르는 자리를 넓힌다.
            .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
            .frame(minWidth: edge, minHeight: edge)
            .contentShape(.rect)
    }

    /// 시안의 세 크기. 한 장 30, 열 장 아래 38, 그 위 46.
    static func edge(for count: Int) -> CGFloat {
        switch count {
        case ..<2: 30
        case ..<10: 38
        default: 46
        }
    }
}

import Photos
import SwiftUI

struct PhotoGallery: View {
    let limit: Int
    let durationLimit: Double?
    var videosOnly = false
    let finish: ([PHAsset]) -> Void
    let cancel: () -> Void
    let useSystemPicker: () -> Void

    @State private var filter = Filter.all
    @State private var items: PHFetchResult<PHAsset>?
    @State private var selected: [Pick] = []
    @State private var message = ""
    @State private var authorization = PHAuthorizationStatus.notDetermined
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 3)
    private let accent = Color(red: 0.72, green: 0.73, blue: 0.78)
    private let background = Color(white: 0.045)
    private let panel = Color(white: 0.09)

    private struct Pick: Identifiable {
        let id = UUID()
        let asset: PHAsset
    }

    private enum Filter: String, CaseIterable {
        case all = "全部", photos = "照片", videos = "视频"

        var mediaType: PHAssetMediaType? {
            switch self {
            case .all: return nil
            case .photos: return .image
            case .videos: return .video
            }
        }
    }

    private var selectionDuration: Double {
        selected.reduce(0) { $0 + ($1.asset.mediaType == .video ? max(0.2, ($1.asset.duration * 1000).rounded() / 1000) : 3) }
    }

    private var tooLong: Bool {
        durationLimit.map { selectionDuration > $0 + 0.000001 } ?? false
    }

    var body: some View {
        let counts = selected.reduce(into: [String: Int]()) { $0[$1.asset.localIdentifier, default: 0] += 1 }
        VStack(spacing: 0) {
            HStack {
                Button(action: cancel) {
                    Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                }
                .accessibilityLabel(L("关闭相册"))
                Spacer()
                Text(L("选择素材")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: useSystemPicker) {
                    Image(systemName: "photo.on.rectangle").font(.system(size: 18)).frame(width: 44, height: 44)
                }
                .accessibilityLabel(L("打开系统相册"))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            HStack(spacing: 8) {
                ForEach(videosOnly ? [Filter.videos] : Filter.allCases, id: \.self) { option in
                    Button {
                        filter = option
                        loadAssets()
                    } label: {
                        Text(L(option.rawValue))
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(filter == option ? Color.black : Color.secondary)
                            .background(filter == option ? accent : panel, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == option ? .isSelected : [])
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            if let items, items.count > 0 {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 5) {
                        ForEach(0..<items.count, id: \.self) { index in
                            let asset = items.object(at: index)
                            let count = counts[asset.localIdentifier, default: 0]
                            Button { add(asset) } label: { tile(asset, count: count, first: selected.firstIndex { $0.asset.localIdentifier == asset.localIdentifier }) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(accessibleName(asset, index: index))
                                .accessibilityValue(count > 0 ? L("已选 %d 次", count) : "")
                        }
                    }
                    .id(filter)
                    .padding(.horizontal, 9)
                    .padding(.bottom, 8)
                }
            } else {
                VStack(spacing: 10) {
                    if authorization == .notDetermined {
                        ProgressView(L("正在读取相册"))
                    } else if authorization == .denied || authorization == .restricted {
                        Text(L("允许访问照片后可在这里浏览相册。")).foregroundStyle(.secondary)
                        Button(L("使用系统相册"), action: useSystemPicker).tint(accent)
                    } else {
                        Text(L(filter == .all ? "相册中暂无可选素材" : "没有符合筛选的素材"))
                            .foregroundStyle(.secondary)
                        if authorization == .limited {
                            Button(L("从系统相册选取更多"), action: useSystemPicker).tint(accent)
                        }
                    }
                }
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { selectionTray }
        .studioVerticalBounce()
        .background(background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if authorization == .notDetermined {
                authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            loadAssets()
        }
    }

    private var selectionTray: some View {
        VStack(spacing: 10) {
            if !selected.isEmpty {
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 9) {
                            ForEach(Array(selected.enumerated()), id: \.element.id) { index, pick in
                                Button {
                                    selected.removeAll { $0.id == pick.id }
                                    message = ""
                                } label: {
                                    AlbumThumbnail(asset: pick.asset, pixels: 180)
                                        .frame(width: 59, height: 59)
                                        .clipShape(RoundedRectangle(cornerRadius: 9))
                                        .overlay(alignment: .bottomLeading) {
                                            Text(String(index + 1)).font(.caption2.weight(.bold))
                                                .padding(4).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                                                .padding(3)
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            Image(systemName: "minus.circle.fill")
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(Color.black, Color.white)
                                                .font(.system(size: 19)).offset(x: 3, y: -3)
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("移除第 %d 项", index + 1))
                                .id(pick.id)
                            }
                        }
                        .padding(.horizontal, 15)
                        .padding(.top, 5)
                    }
                    .onChange(of: selected.count) { _ in
                        if let last = selected.last { reader.scrollTo(last.id, anchor: .trailing) }
                    }
                }
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("已选 %d / %d", selected.count, limit)).font(.subheadline.monospacedDigit()).fontWeight(.semibold)
                    if tooLong {
                        Text(L("超出剩余合成时长，请减少素材。")).foregroundStyle(Color(red: 1, green: 0.65, blue: 0.63))
                    } else if !message.isEmpty {
                        Text(L(message)).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                Spacer(minLength: 0)
                Button { finish(selected.map(\.asset)) } label: {
                    Text(L("下一步")).font(.system(size: 12, weight: .semibold))
                        .frame(minWidth: 98, minHeight: 44)
                        .foregroundStyle(Color.black)
                        .background(accent, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .opacity(selected.isEmpty || tooLong ? 0.45 : 1)
                .disabled(selected.isEmpty || tooLong)
            }
            .padding(.horizontal, 15)
        }
        .padding(.vertical, 12)
        .background(panel.ignoresSafeArea(edges: .bottom))
    }

    private func loadAssets() {
        guard [.authorized, .limited].contains(authorization) else { return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if videosOnly {
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        } else if let kind = filter.mediaType {
            options.predicate = NSPredicate(format: "mediaType == %d", kind.rawValue)
        } else {
            options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                            PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        }
        items = PHAsset.fetchAssets(with: options)
    }

    private func add(_ asset: PHAsset) {
        guard selected.count < limit else {
            message = "最多可选 \(limit) 项。"
            return
        }
        selected.append(Pick(asset: asset))
        message = ""
    }

    private func accessibleName(_ asset: PHAsset, index: Int) -> String {
        asset.mediaType == .video ? "第 \(index + 1) 个素材，视频，\(durationText(asset.duration))"
            : "第 \(index + 1) 个素材，照片"
    }

    private func durationText(_ duration: Double) -> String {
        let seconds = Int(duration.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func tile(_ asset: PHAsset, count: Int, first: Int?) -> some View {
        Color(white: 0.13)
            .aspectRatio(1, contentMode: .fit)
            .overlay { AlbumThumbnail(asset: asset, pixels: 450) }
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text("\((first ?? 0) + 1) · X\(count)").font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 6).frame(minWidth: 25, minHeight: 24)
                        .background(accent, in: RoundedRectangle(cornerRadius: 6))
                        .padding(6)
                } else {
                    Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5)
                        .background(.black.opacity(0.55), in: Circle())
                        .frame(width: 24, height: 24)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if asset.mediaType == .video {
                    Label(durationText(asset.duration), systemImage: "video.fill")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 3)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 5))
                        .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay {
                if count > 0 {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(accent, lineWidth: 2)
                }
            }
    }
}

private struct AlbumThumbnail: View {
    let asset: PHAsset
    let pixels: CGFloat
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?
    private static let manager = PHCachingImageManager()

    var body: some View {
        GeometryReader { bounds in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
            } else {
                Rectangle().fill(Color(white: 0.15))
            }
        }
        .onAppear {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            request = Self.manager.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                                contentMode: .aspectFill, options: options) { thumbnail, info in
                guard let thumbnail, info?[PHImageCancelledKey] as? Bool != true else { return }
                DispatchQueue.main.async { if request != nil { image = thumbnail } }
            }
        }
        .onDisappear {
            if let request { Self.manager.cancelImageRequest(request) }
            request = nil
        }
        .accessibilityHidden(true)
    }
}

import SwiftUI
import AVFoundation
import UIKit
import UniformTypeIdentifiers

// Correct floating-point noise at exact frame boundaries without rounding genuine subframes.
func timelineFrameBoundary(_ frames: Double, rule: FloatingPointRoundingRule) -> Double {
    guard frames.isFinite else { return frames.rounded(rule) }
    let nearest = frames.rounded()
    let tolerance = max(frames.ulp, nearest.ulp) * 4
    return abs(frames - nearest) <= tolerance ? nearest : frames.rounded(rule)
}

@MainActor private func timelineFrameRate(_ studio: NativeStudio?) -> Double {
    let video = studio?.concatTimeline["video"] as? JSON ?? [:]
    let numerator = number(video["rateNum"],30),denominator = number(video["rateDen"],1)
    let rate = denominator > 0 ? numerator/denominator : 30
    return rate.isFinite && rate > 0 && rate <= 240 ? rate : 30
}

struct NativeConcatTimeline: View {
    @ObservedObject var studio: NativeStudio
    let compact: Bool
    @State private var pointsPerSecond = 48.0
    @State private var importingAudio = false

    private var trackCount: Int {
        let occupied = Set(studio.concatClips.map { text($0["trackId"]) })
        return max(1,studio.concatTracks.enumerated().filter { $0.offset == 0 || occupied.contains(text($0.element["id"])) }.count)
    }
    var body: some View {
        VStack(spacing:3) {
            HStack(spacing:10) {
                if studio.concatTimelines.count > 1 {
                    Menu {
                        ForEach(studio.concatTimelines,id:\.selfID) { timeline in
                            Button(text(timeline["name"]).nilIfEmpty ?? "时间线") {
                                Task { _ = await studio.concatManual("concat_edit_selectTimeline",["timelineId":text(timeline["id"])]) }
                            }
                        }
                    } label: {
                        Label(text(studio.concatTimeline["name"]).nilIfEmpty ?? "时间线",systemImage:"rectangle.stack").lineLimit(1)
                    }
                } else { Text(L("时间线")).foregroundStyle(.secondary) }
                Spacer()
                if !compact {
                    Button {
                        Task {
                            let muted = studio.project["originalAudioMuted"] as? Bool == true
                            if await studio.request("audio/original",["draftId":studio.draftID,"version":studio.version,"muted":!muted]) != nil {
                                studio.edited()
                            }
                        }
                    } label: {
                        Label(L("原声"),systemImage:studio.project["originalAudioMuted"] as? Bool == true ? "speaker.slash" : "speaker.wave.2")
                    }.accessibilityLabel(studio.project["originalAudioMuted"] as? Bool == true ? "开启原声" : "关闭原声")
                    Button {
                        Task {
                            if await studio.request("cover/set",["draftId":studio.draftID,"version":studio.version,"time":studio.playhead],progress:"正在生成封面") != nil {
                                studio.edited()
                                studio.toast = "已将当前画面设为封面"
                            }
                        }
                    } label: { Label(L("封面"),systemImage:"photo") }
                    .accessibilityLabel(L("将当前画面设为封面"))
                    Button { importingAudio = true } label: {
                        Image(systemName:"music.note").frame(width:32,height:30)
                    }.accessibilityLabel(L("添加音频"))
                    Button { pointsPerSecond = max(12,pointsPerSecond/1.5) } label: {
                        Image(systemName:"minus.magnifyingglass").frame(width:32,height:30)
                    }.accessibilityLabel(L("缩小时间线"))
                    Button { pointsPerSecond = min(timelineFrameRate(studio)*14,pointsPerSecond*1.5) } label: {
                        Image(systemName:"plus.magnifyingglass").frame(width:32,height:30)
                    }.accessibilityLabel(L("放大时间线"))
                }
                Button { Task { await studio.photos() } } label: {
                    Image(systemName:"plus").frame(width:32,height:30)
                }.accessibilityLabel(L("添加照片和视频"))
            }.font(StudioTheme.font(10)).buttonStyle(.plain).padding(.horizontal,12).disabled(studio.processing)
            NativeTimelineSurface(studio:studio,compact:compact,pointsPerSecond:pointsPerSecond) { pointsPerSecond = $0 }
                .frame(minHeight:84,idealHeight:min(202,CGFloat(trackCount)*46+48),maxHeight:min(202,CGFloat(trackCount)*46+48))
        }
        .fileImporter(isPresented:$importingAudio,allowedContentTypes:[.audio],allowsMultipleSelection:true) { result in
            Task {
                do {
                    for url in try result.get() {
                        let assetID = try await studio.importFile(url)
                        guard !assetID.isEmpty else { throw LocalError("导入音频失败。") }
                        guard await studio.manual("add_audio",["asset":assetID,"start":studio.playhead]) else { return }
                    }
                } catch { studio.error = error.localizedDescription }
            }
        }
    }
}

private struct NativeTimelineSurface: UIViewRepresentable {
    let studio: NativeStudio
    let compact: Bool
    let pointsPerSecond: Double
    let zoom: (Double) -> Void
    func makeUIView(context: Context) -> NativeTimelineSurfaceView { NativeTimelineSurfaceView() }
    func updateUIView(_ view: NativeTimelineSurfaceView,context: Context) {
        view.configure(studio:studio,compact:compact,pointsPerSecond:pointsPerSecond,zoom:zoom)
    }
    static func dismantleUIView(_ view: NativeTimelineSurfaceView,coordinator: ()) { view.cancelInteraction() }
}

private final class NativeTimelineSurfaceView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let scroll = UIScrollView()
    private let content = UIView()
    private let ruler = NativeTimelineRuler()
    private let playhead = UIView()
    private let playheadCap = UIView()
    private let newTrack = NativeTimelineNewTrack()
    private let landing = UIView()
    private let previousTracks = UIButton(type:.system)
    private let nextTracks = UIButton(type:.system)
    private var laneViews: [UIView] = []
    private var trackButtons: [UIButton] = []
    private var clipViews: [String: NativeTimelineClipView] = [:]
    private let coverCache = NSCache<NSString,UIImage>()
    private var tracks: [JSON] = []
    private var clips: [JSON] = []
    private weak var studio: NativeStudio?
    private var compact = false
    private var pointsPerSecond = 48.0
    private var zoom: ((Double) -> Void)?
    private var signature = ""
    private var contextID = ""
    private var renderedVersion = -1
    private var selectedID = ""
    private var scrubbing = false
    private var scrubStartOffset: CGFloat = 0
    private var scrubStartTime = 0.0
    private var syncingOffset = false
    private var pinching = false
    private var pinchScale = 48.0
    private var pendingMutation = false
    private let gutter: CGFloat = 32
    private let rulerHeight: CGFloat = 19
    private var rowSpacing: CGFloat = 4
    private var rowHeight: CGFloat = 42
    private var firstTrack = 0
    private var shownTracks = 1
    private var revealSelection = false
    private let padding: CGFloat = 8
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var pageHover = 0
    private var pageHoverTime: CFTimeInterval = 0
    private struct Drag {
        let clipID: String
        let version: Int
        let contextID: String
        let grabX: CGFloat
        let visualGrab: CGPoint
        let floating: NativeTimelineClipView
        var point: CGPoint
        var plan: NativeTimelineMove?
        var feedbackKey = ""
    }
    private struct Trim {
        let clipID: String
        let edge: String
        let version: Int
        let contextID: String
        let start: Double
        let duration: Double
        var delta = 0.0
    }
    private var drag: Drag?
    private var trim: Trim?

    override init(frame: CGRect) {
        super.init(frame:frame)
        accessibilityIdentifier = "timeline.surface"
        scroll.accessibilityIdentifier = "timeline.scroll"
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.alwaysBounceHorizontal = false
        scroll.bounces = false
        scroll.isDirectionalLockEnabled = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .onDrag
        scroll.clipsToBounds = true
        addSubview(scroll)
        scroll.addSubview(content)
        addSubview(ruler)
        ruler.isUserInteractionEnabled = true
        ruler.isAccessibilityElement = true
        ruler.accessibilityLabel = "时间刻度，轻点跳转播放位置"
        ruler.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(rulerTapped(_:))))
        content.addSubview(newTrack)
        content.addSubview(landing)
        landing.isHidden = true
        landing.isUserInteractionEnabled = false
        landing.layer.cornerRadius = 4
        landing.layer.borderWidth = 1.5
        landing.layer.borderColor = UIColor.white.cgColor
        landing.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        playhead.backgroundColor = UIColor.white.withAlphaComponent(0.85)
        playheadCap.backgroundColor = .white
        playheadCap.layer.cornerRadius = 2
        playhead.isUserInteractionEnabled = false
        playheadCap.isUserInteractionEnabled = false
        addSubview(playhead)
        addSubview(playheadCap)
        let pinch = UIPinchGestureRecognizer(target:self,action:#selector(pinched(_:)))
        pinch.delegate = self
        scroll.addGestureRecognizer(pinch)
        let page = UIPanGestureRecognizer(target:self,action:#selector(paged(_:)))
        page.maximumNumberOfTouches = 1
        page.delegate = self
        addGestureRecognizer(page)
        scroll.panGestureRecognizer.require(toFail:page)
        for (button,image,label) in [(previousTracks,"chevron.up","上一组轨道"),(nextTracks,"chevron.down","下一组轨道")] {
            button.setImage(UIImage(systemName:image,withConfiguration:UIImage.SymbolConfiguration(pointSize:10,weight:.medium)),for:.normal)
            button.tintColor = UIColor(white:0.65,alpha:1)
            button.setTitleColor(UIColor(white:0.65,alpha:1),for:.normal)
            button.titleLabel?.font = UIFont(name:"PingFangSC-Regular",size:8) ?? .systemFont(ofSize:8)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.accessibilityLabel = label
            addSubview(button)
        }
        previousTracks.accessibilityIdentifier = "timeline.tracks.previous"
        nextTracks.accessibilityIdentifier = "timeline.tracks.next"
        previousTracks.addTarget(self,action:#selector(previousPage),for:.touchUpInside)
        nextTracks.addTarget(self,action:#selector(nextPage),for:.touchUpInside)
        coverCache.countLimit = 48
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(studio: NativeStudio,compact: Bool,pointsPerSecond: Double,zoom: @escaping (Double) -> Void) {
        let nextContext = studio.draftID+"/"+text(studio.concatTimeline["id"])
        let nextSignature = nextContext+"/"+String(studio.version)
        if nextSignature != signature || studio.processing || compact != self.compact { cancelInteraction() }
        self.studio = studio
        self.compact = compact
        self.pointsPerSecond = pointsPerSecond
        self.zoom = zoom
        if nextSignature != signature {
            if nextContext != contextID { coverCache.removeAllObjects(); firstTrack = 0 }
            contextID = nextContext
            signature = nextSignature
            renderedVersion = studio.version
            clips = studio.concatClips
            let occupied = Set(clips.map { text($0["trackId"]) })
            tracks = studio.concatTracks.enumerated().filter { $0.offset == 0 || occupied.contains(text($0.element["id"])) }.map(\.element)
            rebuild()
            revealSelection = true
        }
        if selectedID != studio.selectedID { revealSelection = true }
        selectedID = studio.selectedID
        updateSelection()
        scroll.isScrollEnabled = !studio.processing && !pendingMutation && drag == nil && trim == nil && !pinching
        for button in trackButtons { button.isEnabled = !studio.processing && !pendingMutation }
        newTrack.alpha = studio.processing ? 0.35 : 1
        setNeedsLayout()
        layoutIfNeeded()
        syncPlayhead()
    }

    private func rebuild() {
        for lane in laneViews { lane.removeFromSuperview() }
        for button in trackButtons { button.removeFromSuperview() }
        for clip in clipViews.values { clip.removeFromSuperview() }
        laneViews = []
        trackButtons = []
        clipViews = [:]
        for (index,track) in tracks.enumerated() {
            let lane = UIView()
            lane.backgroundColor = UIColor(white:0.08,alpha:1)
            lane.layer.cornerRadius = 4
            content.insertSubview(lane,at:0)
            laneViews.append(lane)
            let button = makeTrackButton(track,index:index)
            addSubview(button)
            trackButtons.append(button)
        }
        guard let studio else { return }
        for clip in clips {
            let id = text(clip["id"])
            guard tracks.contains(where:{ text($0["id"]) == text(clip["trackId"]) }) else { continue }
            let view = NativeTimelineClipView()
            view.clipID = id
            let shot = studio.shots.first { text($0["id"]) == id }
            var cover: UIImage?
            if let url = studio.file(studio.cover(shot)) {
                let key = url.path as NSString
                cover = coverCache.object(forKey:key)
                if cover == nil,let image = UIImage(contentsOfFile:url.path) {
                    coverCache.setObject(image,forKey:key)
                    cover = image
                }
            }
            let kind = text(clip["kind"])
            view.configure(name:studio.displayName(clip),kind:kind,duration:number(clip["duration"]),cover:cover)
            let mediaID = text(clip["mediaId"])
            let media = studio.concatMedia.first { text($0["id"]) == mediaID }
            let analyses = (studio.project["concat"] as? JSON)?["beatAnalyses"] as? JSON ?? [:]
            let analysis = analyses[mediaID] as? JSON ?? [:]
            view.showBeats(clip:clip,marks:text(media?["beats"]),beats:jsonItems(analysis["beats"]))
            if ["audio","soundLayer","video"].contains(kind),
               let media = studio.concatMedia.first(where:{ text($0["id"]) == text(clip["mediaId"]) }),
               let mapping = jsonItems((studio.project["concat"] as? JSON)?["mediaPaths"]).first(where:{ text($0["path"]) == text(media["path"]) }),
               let asset = studio.assets.first(where:{ text($0["id"]) == text(mapping["id"]) }),
               let url = try? studio.library.assetURL(draft:studio.draftID,filename:text(asset["file"])) {
                if kind == "video" { view.loadFilmstrip(url:url,clip:clip) }
                else { view.loadWaveform(url:url,clip:clip) }
            }
            view.accessibilityIdentifier = "clip."+id
            view.onSelect = { [weak self] in self?.selectClip(id) ?? false }
            let tap = UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
            tap.delegate = self
            view.addGestureRecognizer(tap)
            let hold = UILongPressGestureRecognizer(target:self,action:#selector(held(_:)))
            hold.minimumPressDuration = 0.3
            hold.allowableMovement = 14
            hold.delegate = self
            view.addGestureRecognizer(hold)
            for handle in [view.head,view.tail] {
                handle.clipID = id
                let pan = NativeTimelineTrimGesture(target:self,action:#selector(trimmed(_:)))
                pan.surface = self
                pan.maximumNumberOfTouches = 1
                pan.delegate = self
                handle.addGestureRecognizer(pan)
                scroll.panGestureRecognizer.require(toFail:pan)
            }
            view.accessibilityCustomActions = [UIAccessibilityCustomAction(name:"移到新轨道") { [weak self] _ in
                guard let self,self.canEdit,let clip = self.clips.first(where:{ text($0["id"]) == id }) else { return false }
                self.commit(NativeTimelineActions.drop(clipID:id,trackID:nil,start:number(clip["start"]),anchor:number(clip["start"]),clips:self.clips))
                return true
            }]
            content.addSubview(view)
            clipViews[id] = view
        }
        content.bringSubviewToFront(landing)
    }

    private func makeTrackButton(_ track: JSON,index: Int) -> UIButton {
        let button = UIButton(type:.system)
        let muted = track["muted"] as? Bool ?? false
        let visible = track["visible"] as? Bool ?? true
        var configuration = UIButton.Configuration.plain()
        configuration.title = String(index+1)
        let kinds = clips.filter { text($0["trackId"]) == text(track["id"]) }.map { text($0["kind"]) }
        let symbol = !kinds.isEmpty && kinds.allSatisfy { ["audio","soundLayer"].contains($0) } ? "waveform" : !kinds.isEmpty && kinds.allSatisfy { $0 == "text" } ? "textformat" : "film"
        configuration.image = UIImage(systemName:muted ? "speaker.slash" : visible ? symbol : "eye.slash",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.light))
        configuration.imagePlacement = .top
        configuration.imagePadding = 3
        configuration.baseForegroundColor = UIColor(white:0.57,alpha:1)
        configuration.contentInsets = .zero
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = UIFont(name:"PingFangSC-Regular",size:8) ?? .systemFont(ofSize:8)
            return result
        }
        button.configuration = configuration
        button.accessibilityLabel = "轨道 \(index+1) 选项"
        button.accessibilityIdentifier = "track."+text(track["id"])
        let id = text(track["id"])
        button.menu = UIMenu(children:[
            UIAction(title:muted ? "取消静音" : "静音轨道",image:UIImage(systemName:muted ? "speaker.wave.2" : "speaker.slash")) { [weak self] _ in
                self?.trackCommand("concat_edit_setTrackFlag",["trackId":id,"flag":"muted","value":!muted])
            },
            UIAction(title:visible ? "隐藏轨道" : "显示轨道",image:UIImage(systemName:visible ? "eye.slash" : "eye")) { [weak self] _ in
                self?.trackCommand("concat_edit_setTrackFlag",["trackId":id,"flag":"visible","value":!visible])
            },
            UIAction(title:"删除轨道",image:UIImage(systemName:"trash"),attributes:.destructive) { [weak self] _ in
                self?.trackCommand("concat_edit_removeTrack",["trackId":id])
            }
        ])
        button.showsMenuAsPrimaryAction = true
        return button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = CGRect(x:gutter,y:0,width:max(0,bounds.width-gutter),height:bounds.height)
        let count = max(1,tracks.count)
        let available = max(36,bounds.height-rulerHeight-27)
        shownTracks = min(count,max(1,Int(available/36)))
        rowSpacing = 4
        rowHeight = max(32,min(42,available/CGFloat(shownTracks)-rowSpacing))
        firstTrack = min(max(0,firstTrack),max(0,tracks.count-shownTracks))
        if revealSelection {
            if let clip = clips.first(where:{ text($0["id"]) == selectedID }),
               let index = tracks.firstIndex(where:{ text($0["id"]) == text(clip["trackId"]) }),
               !(firstTrack..<firstTrack+shownTracks).contains(index) {
                firstTrack = min(index,max(0,tracks.count-shownTracks))
            }
            revealSelection = false
        }
        let duration = max(studio?.total ?? 0,clips.map { number($0["start"])+number($0["duration"]) }.max() ?? 0)
        let width = max(scroll.bounds.width,CGFloat(duration*pointsPerSecond)+scroll.bounds.width)
        content.frame = CGRect(x:0,y:0,width:width,height:bounds.height)
        scroll.contentSize = content.bounds.size
        for index in tracks.indices {
            let y = rowY(index)
            let hidden = !(firstTrack..<firstTrack+shownTracks).contains(index)
            laneViews[index].isHidden = hidden
            trackButtons[index].isHidden = hidden
            laneViews[index].frame = CGRect(x:0,y:y,width:width,height:rowHeight)
            trackButtons[index].frame = CGRect(x:0,y:y,width:gutter-2,height:rowHeight)
        }
        for clip in clips {
            let id = text(clip["id"])
            guard let view = clipViews[id],let index = tracks.firstIndex(where:{ text($0["id"]) == text(clip["trackId"]) }) else { continue }
            view.isHidden = !(firstTrack..<firstTrack+shownTracks).contains(index)
            view.frame = CGRect(x:padding+CGFloat(number(clip["start"])*pointsPerSecond),y:rowY(index)+2,width:max(12,CGFloat(number(clip["duration"])*pointsPerSecond)),height:max(8,rowHeight-4))
            view.updateFilmstrip(visible:scroll.convert(scroll.bounds,to:view))
            view.alpha = id == drag?.clipID ? 0.25 : tracks[index]["visible"] as? Bool == false ? 0.4 : 1
        }
        newTrack.frame = CGRect(x:0,y:rulerHeight+CGFloat(shownTracks)*(rowHeight+rowSpacing),width:width,height:25)
        newTrack.isHidden = drag == nil
        newTrack.viewportWidth = scroll.bounds.width
        newTrack.offset = scroll.contentOffset.x
        ruler.frame = CGRect(x:gutter,y:0,width:scroll.bounds.width,height:rulerHeight)
        ruler.pointsPerSecond = pointsPerSecond
        ruler.frameRate = frameRate
        ruler.padding = padding
        ruler.offset = scroll.contentOffset.x
        ruler.setNeedsDisplay()
        positionPlayhead()
        previousTracks.frame = CGRect(x:0,y:0,width:gutter,height:rulerHeight)
        nextTracks.frame = CGRect(x:0,y:newTrack.frame.minY,width:gutter,height:25)
        previousTracks.isHidden = tracks.count <= shownTracks
        nextTracks.isHidden = tracks.count <= shownTracks
        nextTracks.setTitle("\(firstTrack+1)–\(min(firstTrack+shownTracks,tracks.count))",for:.normal)
        let range = "当前第 \(firstTrack+1) 至 \(min(firstTrack+shownTracks,tracks.count)) 轨，共 \(tracks.count) 轨"
        previousTracks.accessibilityValue = range
        nextTracks.accessibilityValue = range
        previousTracks.isEnabled = canEdit && firstTrack > 0
        nextTracks.isEnabled = canEdit && firstTrack+shownTracks < tracks.count
        if trim != nil { updateTrimFrame() }
        if drag != nil { updateDrag() }
        syncPlayhead()
    }

    private func rowY(_ index: Int) -> CGFloat { rulerHeight+CGFloat(index-firstTrack)*(rowHeight+rowSpacing) }
    private var canEdit: Bool { studio?.processing == false && !pendingMutation }
    private var frameRate: Double { timelineFrameRate(studio) }
    private func updateSelection() {
        for (id,view) in clipViews { view.setSelected(id == selectedID,trimEnabled:!compact && canEdit) }
    }
    private func pausePlayback() { studio?.player.pause(); studio?.playing = false }
    private func positionPlayhead() {
        let x = gutter+padding
        playhead.frame = CGRect(x:x-0.5,y:7,width:1,height:max(0,newTrack.frame.minY-7))
        playheadCap.frame = CGRect(x:x-3,y:0,width:6,height:8)
    }
    private func syncPlayhead() {
        guard !scrubbing,!pinching,drag == nil,trim == nil,let studio,scroll.bounds.width > 0 else { return }
        let target = min(max(0,CGFloat(studio.playhead*pointsPerSecond)),max(0,scroll.contentSize.width-scroll.bounds.width))
        if abs(scroll.contentOffset.x-target) > 0.5 {
            syncingOffset = true
            scroll.setContentOffset(CGPoint(x:target,y:0),animated:false)
            syncingOffset = false
        }
        positionPlayhead()
    }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard canEdit else { return }
        pausePlayback()
        scrubStartOffset = scroll.contentOffset.x
        scrubStartTime = studio?.playhead ?? 0
        scrubbing = true
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        ruler.offset = scroll.contentOffset.x
        ruler.setNeedsDisplay()
        newTrack.offset = scroll.contentOffset.x
        for view in clipViews.values where !view.isHidden { view.updateFilmstrip(visible:scroll.convert(scroll.bounds,to:view)) }
        if scrubbing && !syncingOffset && canEdit {
            let seconds = Double(scroll.contentOffset.x)/pointsPerSecond
            studio?.seekFrame(seconds)
        }
        positionPlayhead()
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView,willDecelerate decelerate: Bool) {
        if !decelerate { scrubbing = false; syncPlayhead() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrubbing = false; syncPlayhead() }

    @objc private func rulerTapped(_ gesture: UITapGestureRecognizer) {
        guard canEdit else { return }
        pausePlayback()
        let x = gesture.location(in:ruler).x+scroll.contentOffset.x-padding
        studio?.seekFrame(max(0,Double(x)/pointsPerSecond))
        syncPlayhead()
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let view = gesture.view as? NativeTimelineClipView else { return }
        _ = selectClip(view.clipID)
    }
    private func selectClip(_ id: String) -> Bool {
        guard canEdit,let clip = clips.first(where:{ text($0["id"]) == id }) else { return false }
        pausePlayback()
        selectedID = selectedID == id && compact ? "" : id
        studio?.selectedID = selectedID
        updateSelection()
        studio?.seek(number(clip["start"]))
        syncPlayhead()
        return true
    }
    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard let source = gesture.view as? NativeTimelineClipView else { return }
        switch gesture.state {
        case .began:
            guard canEdit,trim == nil,let studio else { return }
            pausePlayback()
            scrubbing = false
            scroll.setContentOffset(scroll.contentOffset,animated:false)
            scroll.isScrollEnabled = false
            selectedID = source.clipID
            studio.selectedID = selectedID
            updateSelection()
            let point = gesture.location(in:self)
            let local = gesture.location(in:source)
            let floating = source.floatingCopy()
            let size = CGSize(width:min(source.bounds.width,240),height:source.bounds.height)
            let grab = CGPoint(x:min(max(6,local.x),max(6,size.width-6)),y:local.y)
            floating.frame = CGRect(origin:CGPoint(x:point.x-grab.x,y:point.y-grab.y-5),size:size)
            floating.layer.shadowColor = UIColor.black.cgColor
            floating.layer.shadowOffset = CGSize(width:0,height:6)
            floating.layer.shadowRadius = 10
            floating.layer.shadowOpacity = 0.75
            floating.isUserInteractionEnabled = false
            floating.accessibilityElementsHidden = true
            addSubview(floating)
            drag = Drag(clipID:source.clipID,version:renderedVersion,contextID:contextID,grabX:local.x,visualGrab:grab,floating:floating,point:point)
            setNeedsLayout()
            source.alpha = 0.25
            UIImpactFeedbackGenerator(style:.medium).impactOccurred()
            startAutoScroll()
            updateDrag()
        case .changed:
            guard var interaction = drag else { return }
            interaction.point = gesture.location(in:self)
            drag = interaction
            updateDrag()
        case .ended:
            guard let interaction = drag else { return }
            let valid = interaction.version == studio?.version && interaction.contextID == contextID && canEdit
            let plan = interaction.plan
            cancelInteraction()
            if valid { commit(plan) }
        case .cancelled,.failed: cancelInteraction()
        default: break
        }
    }
    private func updateDrag() {
        guard var interaction = drag else { return }
        let point = interaction.point
        interaction.floating.center = CGPoint(x:point.x-interaction.visualGrab.x+interaction.floating.bounds.width/2,y:point.y-interaction.visualGrab.y+interaction.floating.bounds.height/2-5)
        let anchor = max(0,Double(point.x-gutter+scroll.contentOffset.x-padding)/pointsPerSecond)
        let start = max(0,Double(point.x-gutter+scroll.contentOffset.x-padding-interaction.grabX)/pointsPerSecond)
        let newLane = point.y >= newTrack.frame.minY-2
        let within = point.x >= gutter && point.x <= bounds.width+12 && point.y >= rulerHeight-6 && point.y <= min(bounds.height+12,newTrack.frame.maxY+12)
        let index = min(firstTrack+max(0,Int((max(rulerHeight,point.y)-rulerHeight)/(rowHeight+rowSpacing))),min(firstTrack+shownTracks-1,max(0,tracks.count-1)))
        let trackID = newLane ? nil : tracks.indices.contains(index) ? text(tracks[index]["id"]) : nil
        interaction.plan = within ? NativeTimelineActions.drop(clipID:interaction.clipID,trackID:trackID,start:start,anchor:anchor,clips:clips) : nil
        newTrack.highlighted = within && newLane
        for (laneIndex,lane) in laneViews.enumerated() {
            lane.layer.borderWidth = within && !newLane && laneIndex == index ? 1 : 0
            lane.layer.borderColor = UIColor.white.withAlphaComponent(0.3).cgColor
        }
        if let plan = interaction.plan,!newLane {
            let duration = clips.first(where:{ text($0["id"]) == interaction.clipID }).map { number($0["duration"]) } ?? 0
            landing.frame = CGRect(x:padding+CGFloat(plan.start*pointsPerSecond),y:rowY(index)+1,width:max(12,CGFloat(duration*pointsPerSecond)),height:max(8,rowHeight-2))
            landing.isHidden = false
        } else { landing.isHidden = true }
        let snapped = interaction.plan.map { jsonItems($0.arguments["moves"]).count > 1 } ?? false
        let positionKey = snapped ? String(Int((interaction.plan?.start ?? start)*10)) : ""
        let key = within ? (newLane ? "new" : (trackID ?? ""))+"/"+positionKey : ""
        if key != interaction.feedbackKey {
            if !interaction.feedbackKey.isEmpty { UISelectionFeedbackGenerator().selectionChanged() }
            interaction.feedbackKey = key
        }
        drag = interaction
    }
    private func startAutoScroll() {
        displayLink?.invalidate()
        lastTick = 0
        let link = CADisplayLink(target:self,selector:#selector(autoScroll(_:)))
        link.add(to:.main,forMode:.common)
        displayLink = link
    }
    @objc private func autoScroll(_ link: CADisplayLink) {
        guard let interaction = drag else { return }
        let elapsed = lastTick == 0 ? 1.0/60 : min(0.04,link.timestamp-lastTick)
        lastTick = link.timestamp
        let point = interaction.point
        let previousHover = point.y <= rulerHeight+7 && firstTrack > 0
        let nextHover = point.y >= newTrack.frame.minY-9 && point.y < newTrack.frame.minY-2 && firstTrack+shownTracks < tracks.count
        let arrowHover = point.x < gutter && point.y >= newTrack.frame.minY && firstTrack+shownTracks < tracks.count
        let direction = previousHover ? -1 : nextHover || arrowHover ? 1 : 0
        if direction != pageHover { pageHover = direction; pageHoverTime = link.timestamp }
        if direction != 0 && link.timestamp-pageHoverTime >= 0.65 {
            pageTracks(direction,whileDragging:true)
            pageHoverTime = link.timestamp
            UISelectionFeedbackGenerator().selectionChanged()
        }
        let x = interaction.point.x-gutter
        let edge: CGFloat = 36
        let left = min(1,max(0,(edge-x)/edge))
        let right = min(1,max(0,(x-scroll.bounds.width+edge)/edge))
        let movement = (right-left)*CGFloat(elapsed)*250
        guard abs(movement) > 0.01 else { return }
        let target = min(max(0,scroll.contentOffset.x+movement),max(0,scroll.contentSize.width-scroll.bounds.width))
        scroll.setContentOffset(CGPoint(x:target,y:0),animated:false)
        updateDrag()
    }
    @objc private func previousPage() { pageTracks(-shownTracks) }
    @objc private func nextPage() { pageTracks(shownTracks) }
    @objc private func paged(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let translation = gesture.translation(in:self).y
        if abs(translation) > 20 { pageTracks(translation < 0 ? shownTracks : -shownTracks) }
    }
    private func pageTracks(_ direction: Int,whileDragging: Bool = false) {
        guard canEdit,(whileDragging || drag == nil),trim == nil else { return }
        pausePlayback()
        firstTrack = min(max(0,firstTrack+direction),max(0,tracks.count-shownTracks))
        setNeedsLayout()
        layoutIfNeeded()
    }
    @objc private func trimmed(_ gesture: NativeTimelineTrimGesture) {
        guard let handle = gesture.view as? NativeTimelineTrimHandle,let startX = gesture.startX else { return }
        switch gesture.state {
        case .began:
            guard canEdit,!compact,drag == nil,let clip = clips.first(where:{ text($0["id"]) == handle.clipID }) else { return }
            pausePlayback()
            scrubbing = false
            scroll.setContentOffset(scroll.contentOffset,animated:false)
            scroll.isScrollEnabled = false
            trim = Trim(clipID:handle.clipID,edge:handle.edge,version:renderedVersion,contextID:contextID,start:number(clip["start"]),duration:number(clip["duration"]))
            UIImpactFeedbackGenerator(style:.light).impactOccurred()
        case .changed:
            guard var interaction = trim else { return }
            interaction.delta = trimDelta(Double(gesture.location(in:self).x-startX)/pointsPerSecond,interaction:interaction)
            trim = interaction
            updateTrimFrame()
        case .ended:
            guard let interaction = trim else { return }
            let valid = interaction.version == studio?.version && interaction.contextID == contextID && canEdit
            let delta = trimDelta(Double(gesture.location(in:self).x-startX)/pointsPerSecond,interaction:interaction)
            cancelInteraction()
            guard valid,abs(delta) >= 1.0/600 else { return }
            trackCommand("concat_edit_trimClip",["clipId":interaction.clipID,"edge":interaction.edge,"delta":delta,"ripple":false])
        case .cancelled,.failed: cancelInteraction()
        default: break
        }
    }
    private func trimDelta(_ raw: Double,interaction: Trim) -> Double {
        guard let clip = clips.first(where:{ text($0["id"]) == interaction.clipID }) else { return 0 }
        let trackID = text(clip["trackId"])
        let neighbours = clips.filter { text($0["trackId"]) == trackID && text($0["id"]) != interaction.clipID }
        let end = interaction.start+interaction.duration
        if interaction.edge == "start" {
            let previous = neighbours.map { number($0["start"])+number($0["duration"]) }.filter { $0 <= interaction.start+0.001 }.max() ?? 0
            let minimum = previous,maximum = end-1/frameRate
            let edge = min(timelineFrameBoundary(maximum*frameRate,rule:.down),max(timelineFrameBoundary(minimum*frameRate,rule:.up),((interaction.start+raw)*frameRate).rounded()))/frameRate
            return maximum >= minimum ? edge-interaction.start : 0
        }
        let next = neighbours.map { number($0["start"]) }.filter { $0 >= end-0.001 }.min() ?? .greatestFiniteMagnitude
        let minimum = interaction.start+1/frameRate
        let edge = min(timelineFrameBoundary(next*frameRate,rule:.down),max(timelineFrameBoundary(minimum*frameRate,rule:.up),((end+raw)*frameRate).rounded()))/frameRate
        return next >= minimum ? edge-end : 0
    }
    private func updateTrimFrame() {
        guard let interaction = trim,let view = clipViews[interaction.clipID] else { return }
        let start = interaction.start+(interaction.edge == "start" ? interaction.delta : 0)
        let duration = interaction.duration+(interaction.edge == "start" ? -interaction.delta : interaction.delta)
        view.frame.origin.x = padding+CGFloat(start*pointsPerSecond)
        view.frame.size.width = max(12,CGFloat(duration*pointsPerSecond))
        view.displayDuration(duration)
        view.setNeedsLayout()
    }
    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard canEdit,drag == nil,trim == nil else { return }
        switch gesture.state {
        case .began:
            pausePlayback()
            scrubbing = false
            pinchScale = pointsPerSecond
            pinching = true
            scroll.isScrollEnabled = false
        case .changed:
            pointsPerSecond = min(frameRate*14,max(12,pinchScale*Double(gesture.scale)))
            zoom?(pointsPerSecond)
            setNeedsLayout()
            layoutIfNeeded()
            if let studio { scroll.setContentOffset(CGPoint(x:CGFloat(studio.playhead*pointsPerSecond),y:0),animated:false) }
        case .ended,.cancelled,.failed:
            pinching = false
            scroll.isScrollEnabled = canEdit
            syncPlayhead()
        default: break
        }
    }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard canEdit else { return false }
        if let pan = gestureRecognizer as? UIPanGestureRecognizer,pan.view === self {
            let velocity = pan.velocity(in:self)
            return tracks.count > shownTracks && drag == nil && trim == nil && abs(velocity.y) > abs(velocity.x)
        }
        if let pan = gestureRecognizer as? UIPanGestureRecognizer,pan.view is NativeTimelineTrimHandle {
            let velocity = pan.velocity(in:self)
            return !compact && abs(velocity.x) >= abs(velocity.y)
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer.view is NativeTimelineClipView {
            var view = touch.view
            while let current = view,current !== gestureRecognizer.view {
                if current is NativeTimelineTrimHandle { return false }
                view = current.superview
            }
        }
        return canEdit
    }
    func cancelInteraction() {
        displayLink?.invalidate()
        displayLink = nil
        if let drag { drag.floating.removeFromSuperview() }
        if let trim,let clip = clips.first(where:{ text($0["id"]) == trim.clipID }) { clipViews[trim.clipID]?.displayDuration(number(clip["duration"])) }
        drag = nil
        trim = nil
        scrubbing = false
        pinching = false
        pageHover = 0
        pageHoverTime = 0
        newTrack.highlighted = false
        landing.isHidden = true
        for lane in laneViews { lane.layer.borderWidth = 0 }
        scroll.isScrollEnabled = canEdit && !pinching
        setNeedsLayout()
    }
    private func commit(_ plan: NativeTimelineMove?) {
        guard let plan else { return }
        trackCommand(plan.command,plan.arguments)
    }
    private func trackCommand(_ name: String,_ arguments: JSON) {
        guard canEdit,let studio else { return }
        pendingMutation = true
        scroll.isScrollEnabled = false
        for button in trackButtons { button.isEnabled = false }
        updateSelection()
        let version = renderedVersion
        let context = contextID
        Task { @MainActor [weak self] in
            guard let self else { return }
            if studio.version == version && self.contextID == context && !studio.processing { _ = await studio.concatManual(name,arguments) }
            self.pendingMutation = false
            self.scroll.isScrollEnabled = self.canEdit && self.drag == nil && self.trim == nil && !self.pinching
            for button in self.trackButtons { button.isEnabled = self.canEdit }
            self.updateSelection()
            self.setNeedsLayout()
        }
    }
}

private final class NativeTimelineClipView: UIView {
    var clipID = ""
    var onSelect: (() -> Bool)?
    let head = NativeTimelineTrimHandle(edge:"start")
    let tail = NativeTimelineTrimHandle(edge:"end")
    private let body = UIView()
    private static let thumbnailQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()
    private let image = UIImageView()
    private static let thumbnailCache = NSCache<NSString,UIImage>()
    private let filmstrip = UIView()
    private var thumbnailURL: URL?
    private var thumbnailMap: NativeAudioTimeMap?
    private var thumbnailStart = 0.0
    private var thumbnailSpeed = 1.0
    private var thumbnailToken = UUID()
    private var thumbnailWidth: CGFloat = 0
    private var thumbnailViews: [Int:UIImageView] = [:]
    private var thumbnailPending: Set<Int> = []
    private let waveform = NativeAudioWaveform()
    private let shade = UIView()
    private let beatMarks = NativeTimelineBeatMarks()
    private let name = UILabel()
    private let duration = UILabel()
    private let icon = UIImageView()
    private var kind = ""
    private var trimming = false
    private var seconds = 0.0
    override init(frame: CGRect) {
        super.init(frame:frame)
        isAccessibilityElement = true
        body.clipsToBounds = true
        body.layer.cornerRadius = 4
        body.backgroundColor = UIColor(white:0.19,alpha:1)
        image.contentMode = .scaleAspectFill
        filmstrip.clipsToBounds = true
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        name.font = UIFont(name:"PingFangSC-Regular",size:9) ?? .systemFont(ofSize:9)
        name.textColor = .white
        name.lineBreakMode = .byTruncatingTail
        name.layer.shadowColor = UIColor.black.cgColor
        name.layer.shadowRadius = 2
        name.layer.shadowOpacity = 1
        name.layer.shadowOffset = .zero
        duration.font = UIFont(name:"PingFangSC-Regular",size:8) ?? .systemFont(ofSize:8)
        duration.textColor = .white
        duration.textAlignment = .right
        duration.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        addSubview(body)
        for child in [image,filmstrip,waveform,shade,beatMarks,icon,name,duration] { body.addSubview(child) }
        addSubview(head)
        addSubview(tail)
        head.isHidden = true
        tail.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func accessibilityActivate() -> Bool { onSelect?() ?? false }
    func configure(name: String,kind: String,duration: Double,cover: UIImage?) {
        self.name.text = name
        self.kind = kind
        image.image = cover
        image.isHidden = cover == nil || !["video","image"].contains(kind)
        waveform.isHidden = !["audio","soundLayer"].contains(kind)
        icon.image = UIImage(systemName:NativeTimelineActions.icon(kind))
        icon.isHidden = !image.isHidden
        displayDuration(duration)
        accessibilityLabel = name+"，"+String(format:"%.1f 秒",duration)
        accessibilityHint = "轻点选择，长按拖动调整顺序或轨道"
    }
    func showBeats(clip: JSON,marks: String,beats: [JSON]) {
        guard !marks.isEmpty,let map = NativeAudioTimeMap(clip:clip) else {
            beatMarks.fractions = []
            return
        }
        let visible = beats.enumerated().filter { index,beat in
            if marks == "second" { return index.isMultiple(of:2) }
            if marks == "bar" { return beat["downbeat"] as? Bool == true }
            return true
        }
        beatMarks.fractions = visible.flatMap { _,beat in
            guard let time = beat["time"] as? NSNumber,time.doubleValue.isFinite else { return [Double]() }
            return map.fractions(for:time.doubleValue)
        }
    }
    func loadFilmstrip(url: URL,clip: JSON) {
        thumbnailURL = url
        thumbnailMap = NativeAudioTimeMap(clip:clip)
        thumbnailStart = number(clip["sourceIn"],number(clip["sourceStart"]))
        thumbnailSpeed = number(clip["speed"],1)
        thumbnailToken = UUID()
    }
    func updateFilmstrip(visible: CGRect) {
        guard let url = thumbnailURL, bounds.width > 0, seconds > 0 else { return }
        if abs(thumbnailWidth-bounds.width) > 0.5 {
            thumbnailWidth = bounds.width
            thumbnailToken = UUID()
            thumbnailPending.removeAll()
            thumbnailViews.values.forEach { $0.removeFromSuperview() }
            thumbnailViews.removeAll()
        }
        let visible = bounds.intersection(visible)
        guard !visible.isNull,!visible.isEmpty else {
            thumbnailViews.values.forEach { $0.removeFromSuperview() }
            thumbnailViews.removeAll()
            return
        }
        let tileWidth: CGFloat = 40
        let first = max(0,Int(floor(visible.minX/tileWidth)))
        let last = max(first,Int(ceil(visible.maxX/tileWidth))-1)
        let wanted = Set(first...last)
        for (index,view) in thumbnailViews where !wanted.contains(index) {
            view.removeFromSuperview()
            thumbnailViews.removeValue(forKey:index)
        }
        for index in first...last {
            let width = min(tileWidth,bounds.width-CGFloat(index)*tileWidth)
            let frame = CGRect(x:CGFloat(index)*tileWidth,y:0,width:width,height:bounds.height)
            if let view = thumbnailViews[index] { view.frame = frame; continue }
            let thumbnail = UIImageView(frame:frame)
            thumbnail.contentMode = .scaleAspectFill
            thumbnail.clipsToBounds = true
            filmstrip.addSubview(thumbnail)
            thumbnailViews[index] = thumbnail
            let fraction = Double((frame.midX)/bounds.width)
            let seconds = max(0,thumbnailMap?.source(at:fraction) ?? thumbnailStart+fraction*self.seconds*thumbnailSpeed)
            let key = "\(url.path)|\(Int((seconds*1000).rounded()))" as NSString
            if let cached = Self.thumbnailCache.object(forKey:key) { thumbnail.image = cached; continue }
            guard thumbnailPending.insert(index).inserted else { continue }
            let token = thumbnailToken
            Self.thumbnailQueue.addOperation { [weak self] in
                guard self != nil else { return }
                let generator = AVAssetImageGenerator(asset:AVURLAsset(url:url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width:120,height:120)
                let image = (try? generator.copyCGImage(at:CMTime(seconds:seconds,preferredTimescale:600),actualTime:nil)).map { UIImage(cgImage:$0) }
                if let image { Self.thumbnailCache.setObject(image,forKey:key,cost:120*120*4) }
                DispatchQueue.main.async {
                    guard let self,self.thumbnailToken == token else { return }
                    self.thumbnailPending.remove(index)
                    self.thumbnailViews[index]?.image = image
                }
            }
        }
    }
    func loadWaveform(url: URL,clip: JSON) {
        accessibilityValue = "波形加载中"
        waveform.onChange = { [weak self] loaded in self?.accessibilityValue = loaded ? "波形已加载" : "波形不可用" }
        guard let map = NativeAudioTimeMap(clip:clip) else { waveform.clear(); accessibilityValue = "波形不可用"; return }
        waveform.load(url:url,map:map,stream:(clip["audioStream"] as? NSNumber)?.intValue)
    }
    func displayDuration(_ seconds: Double) { self.seconds = seconds; duration.text = String(format:"%.1fs",seconds) }
    func setSelected(_ selected: Bool,trimEnabled: Bool) {
        trimming = selected && trimEnabled
        body.layer.borderWidth = selected ? 1.5 : 0.5
        body.layer.borderColor = UIColor.white.withAlphaComponent(selected ? 1 : 0.15).cgColor
        head.isHidden = !trimming
        tail.isHidden = !trimming
        accessibilityTraits = selected ? [.button,.selected] : [.button]
        setNeedsLayout()
    }
    func floatingCopy() -> NativeTimelineClipView {
        let copy = NativeTimelineClipView()
        copy.configure(name:name.text ?? "",kind:kind,duration:seconds,cover:image.image)
        copy.setSelected(true,trimEnabled:false)
        return copy
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        body.frame = bounds
        image.frame = body.bounds
        filmstrip.frame = body.bounds
        waveform.frame = body.bounds
        shade.frame = body.bounds
        beatMarks.frame = body.bounds
        let inset: CGFloat = trimming ? 13 : 6
        icon.frame = CGRect(x:inset,y:5,width:11,height:11)
        let textX = inset+(icon.isHidden ? 0 : 15)
        name.frame = CGRect(x:textX,y:max(3,(bounds.height-23)/2),width:max(0,bounds.width-textX-inset),height:13)
        name.isHidden = bounds.width < 45
        duration.frame = CGRect(x:max(inset,bounds.width-47-inset),y:max(0,bounds.height-14),width:max(0,min(47,bounds.width-inset*2)),height:13)
        duration.isHidden = bounds.width < 56 || bounds.height < 26
        let width = min(15,bounds.width/2)
        head.frame = CGRect(x:0,y:0,width:width,height:bounds.height)
        tail.frame = CGRect(x:bounds.width-width,y:0,width:width,height:bounds.height)
    }
}

private final class NativeTimelineBeatMarks: UIView {
    var fractions: [Double] = [] { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) {
        super.init(frame:frame)
        isOpaque = false
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(UIColor.systemYellow.cgColor)
        for fraction in fractions {
            let x = CGFloat(fraction)*bounds.width
            context.fill(CGRect(x:x-1,y:bounds.height-6,width:2,height:5))
        }
    }
}

struct NativeAudioTimeMap {
    struct Point { let at: Double; let source: Double }
    struct Curve { let kind: String; let leave: Double; let arrive: Double }
    let duration: Double
    let sourceStart: Double
    let sourceEnd: Double
    let speed: Double
    let offset: Double
    let points: [Point]
    let curves: [Curve]
    init?(clip: JSON) {
        guard let map = clip["timeMap"] as? JSON else { return nil }
        duration = number(clip["duration"])
        sourceStart = number(clip["sourceIn"],-1)
        sourceEnd = number(clip["sourceEnd"],-1)
        speed = number(map["speed"])
        offset = number(map["offset"])
        if text(map["kind"]) == "linear" {
            points = [Point(at:0,source:sourceStart),Point(at:1,source:sourceEnd)]
            curves = [Curve(kind:"linear",leave:0,arrive:0)]
        } else if text(map["kind"]) == "keyed" {
            points = jsonItems(map["points"]).map { Point(at:number($0["at"]),source:number($0["source"])) }
            curves = jsonItems(map["curves"]).map { Curve(kind:text($0["kind"]),leave:number($0["leave"]),arrive:number($0["arrive"])) }
        } else { return nil }
        guard duration.isFinite,duration > 0,sourceStart >= 0,sourceEnd >= 0,sourceStart != sourceEnd,
              points.count >= 2,curves.count == points.count-1,curves.allSatisfy({ ["linear","smooth"].contains($0.kind) }) else { return nil }
    }
    func fractions(for sourceTime: Double) -> [Double] {
        guard sourceTime.isFinite else { return [] }
        // Sampling each curve interval also handles speed curves that reverse direction.
        var result: [Double] = []
        for index in points.indices.dropLast() {
            let start = max(0,points[index].at),end = min(1,points[index+1].at)
            guard end > start else { continue }
            let steps = curves[index].kind == "linear" ? 1 : 128
            for step in 0..<steps {
                var left = start+(end-start)*Double(step)/Double(steps)
                var right = start+(end-start)*Double(step+1)/Double(steps)
                let leftValue = source(at:left)-sourceTime,rightValue = source(at:right)-sourceTime
                guard leftValue == 0 || rightValue == 0 || (leftValue < 0) != (rightValue < 0) else { continue }
                if leftValue == 0 { right = left }
                else if rightValue == 0 { left = right }
                else {
                    for _ in 0..<28 {
                        let middle = (left+right)/2
                        if (source(at:middle)-sourceTime < 0) == (leftValue < 0) { left = middle }
                        else { right = middle }
                    }
                }
                let fraction = (left+right)/2
                if !result.contains(where:{ abs($0-fraction) < 0.000001 }) { result.append(fraction) }
            }
        }
        return result
    }
    func source(at fraction: Double) -> Double {
        let index = min(points.count-2,max(0,points.indices.dropLast().first(where:{ fraction <= points[$0+1].at }) ?? points.count-2))
        let left = points[index],right = points[index+1],curve = curves[index]
        let span = right.at-left.at
        guard span > 0 else { return left.source }
        let t = min(1,max(0,(fraction-left.at)/span))
        if curve.kind == "linear" { return left.source+(right.source-left.source)*t }
        let length = span*duration
        let t2 = t*t,t3 = t2*t
        return (2*t3-3*t2+1)*left.source+(t3-2*t2+t)*length*curve.leave+(-2*t3+3*t2)*right.source+(t3-t2)*length*curve.arrive
    }
}

private final class NativeAudioWaveform: UIView {
    override class var layerClass: AnyClass { CATiledLayer.self }
    private static let cache = NSCache<NSString,NSArray>()
    private static let queue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .utility; return queue
    }()
    private static let lock = NSLock()
    private static var requests: [String:[([Float]?) -> Void]] = [:]
    private let stateLock = NSLock()
    private var peaks: [Float] = []
    private var key = ""
    private var map: NativeAudioTimeMap?
    private let statusLabel = UILabel()
    var onChange: ((Bool) -> Void)?
    override init(frame: CGRect) {
        super.init(frame:frame)
        isOpaque = false
        backgroundColor = UIColor(white:0.23,alpha:1)
        isUserInteractionEnabled = false
        (layer as? CATiledLayer)?.tileSize = CGSize(width:512,height:128)
        statusLabel.font = .systemFont(ofSize:9)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        addSubview(statusLabel)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func clear() {
        key = ""
        stateLock.lock(); peaks = []; map = nil; stateLock.unlock()
        statusLabel.text = "波形不可用"
        statusLabel.isHidden = false
        layer.setNeedsDisplay()
    }
    func load(url: URL,map: NativeAudioTimeMap,stream: Int?) {
        stateLock.lock(); self.map = map; peaks = []; stateLock.unlock()
        statusLabel.text = "波形加载中"
        statusLabel.isHidden = false
        layer.setNeedsDisplay()
        let start = min(map.sourceStart,map.sourceEnd),duration = abs(map.sourceEnd-map.sourceStart)
        let cacheKey = "\(url.path)|\(start)|\(duration)|\(stream ?? -1)"
        key = cacheKey
        if let saved = Self.cache.object(forKey:cacheKey as NSString) as? [Float] {
            stateLock.lock(); peaks = saved; stateLock.unlock()
            statusLabel.isHidden = true
            layer.setNeedsDisplay(); onChange?(true); return
        }
        let callback: ([Float]?) -> Void = { [weak self] samples in
            DispatchQueue.main.async {
                guard let self,self.key == cacheKey else { return }
                self.stateLock.lock(); self.peaks = samples ?? []; self.stateLock.unlock()
                self.statusLabel.text = samples == nil ? "波形不可用" : nil
                self.statusLabel.isHidden = samples != nil
                self.layer.setNeedsDisplay()
                self.onChange?(samples != nil)
            }
        }
        Self.lock.lock()
        if Self.requests[cacheKey] != nil {
            Self.requests[cacheKey]?.append(callback); Self.lock.unlock(); return
        }
        Self.requests[cacheKey] = [callback]
        Self.lock.unlock()
        Self.queue.addOperation {
            let samples = Self.read(url:url,start:start,duration:duration,stream:stream)
            if let samples { Self.cache.setObject(samples as NSArray,forKey:cacheKey as NSString) }
            Self.lock.lock(); let callbacks = Self.requests.removeValue(forKey:cacheKey) ?? []; Self.lock.unlock()
            callbacks.forEach { $0(samples) }
        }
    }
    private static func read(url: URL,start: Double,duration: Double,stream: Int?) -> [Float]? {
        guard duration.isFinite,duration > 0,start.isFinite,start >= 0 else { return nil }
        let asset = AVURLAsset(url:url)
        let tracks = asset.tracks
        let track: AVAssetTrack?
        if let stream { track = tracks.indices.contains(stream) && tracks[stream].mediaType == .audio ? tracks[stream] : nil }
        else { track = tracks.first { $0.mediaType == .audio } }
        guard let track,let reader = try? AVAssetReader(asset:asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:8000,AVNumberOfChannelsKey:1,
            AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:false,
            AVLinearPCMIsNonInterleaved:false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start:CMTime(seconds:start,preferredTimescale:600),duration:CMTime(seconds:duration,preferredTimescale:600))
        guard reader.startReading() else { return nil }
        var peaks: [Float] = []; var peak: Float = 0; var count = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            var values = [Float](repeating:0,count:bytes/MemoryLayout<Float>.size)
            guard !values.isEmpty else { continue }
            let status = values.withUnsafeMutableBytes { raw in CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:raw.count,destination:raw.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { return nil }
            for value in values {
                peak = max(peak,abs(value.isFinite ? value : 0)); count += 1
                if count == 200 { peaks.append(min(1,peak)); peak = 0; count = 0 }
            }
        }
        if count > 0 { peaks.append(min(1,peak)) }
        return reader.status == .completed && !peaks.isEmpty ? peaks : nil
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        statusLabel.frame = CGRect(x:8,y:bounds.midY-7,width:max(0,bounds.width-16),height:14)
        layer.setNeedsDisplay()
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        stateLock.lock()
        let peaks = self.peaks, map = self.map
        stateLock.unlock()
        if peaks.isEmpty || map == nil { return }
        guard let map, bounds.width > 0 else { return }
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.7).cgColor)
        context.setLineWidth(1)
        let sourceMin = min(map.sourceStart,map.sourceEnd),sourceLength = abs(map.sourceEnd-map.sourceStart)
        let firstColumn = max(0,Int(rect.minX/2)),lastColumn = min(Int(ceil(bounds.width/2)),Int(ceil(rect.maxX/2)))
        guard firstColumn < lastColumn else { return }
        for column in firstColumn..<lastColumn {
            let startFraction = Double(CGFloat(column)*2/bounds.width)
            let endFraction = Double(min(bounds.width,CGFloat(column+1)*2)/bounds.width)
            let a = (map.source(at:startFraction)-sourceMin)/sourceLength
            let b = (map.source(at:endFraction)-sourceMin)/sourceLength
            let first = min(peaks.count-1,max(0,Int(min(a,b)*Double(peaks.count))))
            let end = max(first+1,min(peaks.count,Int(ceil(max(a,b)*Double(peaks.count)))))
            let amplitude = CGFloat(peaks[first..<end].max() ?? 0)*max(1,bounds.height/2-3)
            let x = CGFloat(column)*2+1
            context.move(to:CGPoint(x:x,y:bounds.midY-amplitude))
            context.addLine(to:CGPoint(x:x,y:bounds.midY+amplitude))
        }
        context.strokePath()
    }
}

private final class NativeTimelineTrimGesture: UIPanGestureRecognizer {
    weak var surface: UIView?
    private(set) var startX: CGFloat?

    override func touchesBegan(_ touches: Set<UITouch>,with event: UIEvent) {
        if startX == nil,let touch = touches.first,let surface { startX = touch.location(in:surface).x }
        super.touchesBegan(touches,with:event)
    }

    override func reset() {
        super.reset()
        startX = nil
    }
}

private final class NativeTimelineTrimHandle: UIView {
    var clipID = ""
    let edge: String
    private let grip = UIView()
    init(edge: String) {
        self.edge = edge
        super.init(frame:.zero)
        grip.backgroundColor = .white
        grip.layer.cornerRadius = 1
        addSubview(grip)
        accessibilityLabel = edge == "start" ? "拖动片段起点" : "拖动片段终点"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        grip.frame = CGRect(x:(bounds.width-3)/2,y:max(2,(bounds.height-17)/2),width:3,height:min(17,max(0,bounds.height-4)))
    }
}

private final class NativeTimelineNewTrack: UIView {
    private let outline = CAShapeLayer()
    private let label = UILabel()
    var highlighted = false { didSet { updateStyle() } }
    var offset: CGFloat = 0 { didSet { setNeedsLayout() } }
    var viewportWidth: CGFloat = 0
    override init(frame: CGRect) {
        super.init(frame:frame)
        isAccessibilityElement = true
        accessibilityIdentifier = "timeline.newTrack"
        accessibilityLabel = "拖动素材至此新增轨道"
        label.text = "+  拖到此处新增轨道"
        label.font = UIFont(name:"PingFangSC-Regular",size:9) ?? .systemFont(ofSize:9)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        layer.addSublayer(outline)
        addSubview(label)
        updateStyle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func updateStyle() {
        outline.fillColor = UIColor.white.withAlphaComponent(highlighted ? 0.09 : 0.015).cgColor
        outline.strokeColor = UIColor.white.withAlphaComponent(highlighted ? 0.7 : 0.16).cgColor
        outline.lineWidth = 1
        outline.lineDashPattern = highlighted ? nil : [3,4]
        label.textColor = UIColor.white.withAlphaComponent(highlighted ? 0.95 : 0.35)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = CGRect(x:offset+6,y:0,width:max(0,viewportWidth-12),height:bounds.height)
        outline.path = UIBezierPath(roundedRect:outline.bounds.insetBy(dx:0.5,dy:0.5),cornerRadius:4).cgPath
        CATransaction.commit()
        label.frame = CGRect(x:offset+8,y:0,width:max(0,viewportWidth-16),height:bounds.height)
    }
}

private final class NativeTimelineRuler: UIView {
    var pointsPerSecond = 48.0
    var frameRate = 30.0
    var padding: CGFloat = 0
    var offset: CGFloat = 0
    override init(frame: CGRect) {
        super.init(frame:frame)
        backgroundColor = UIColor(white:0.035,alpha:1)
        isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(),pointsPerSecond > 0 else { return }
        if pointsPerSecond/frameRate >= 3 {
            drawFrames(in:context)
            return
        }
        let step = [0.25,0.5,1,2,5,10,15,30,60,120,300,600].first { $0*pointsPerSecond >= 54 } ?? 600
        let minor = step/5
        let start = max(0,Double(offset-padding)/pointsPerSecond)
        let end = max(0,Double(offset-padding+bounds.width)/pointsPerSecond)
        let first = Int(floor(start/minor))
        let last = max(first,Int(ceil(end/minor)))
        let attributes: [NSAttributedString.Key:Any] = [
            .font:UIFont(name:"PingFangSC-Regular",size:8) ?? UIFont.systemFont(ofSize:8),
            .foregroundColor:UIColor.white.withAlphaComponent(0.5)
        ]
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.22).cgColor)
        context.setLineWidth(0.5)
        for index in first...last {
            let seconds = Double(index)*minor
            let x = padding+CGFloat(seconds*pointsPerSecond)-offset
            let major = index%5 == 0
            context.move(to:CGPoint(x:x,y:major ? bounds.height-5 : bounds.height-3))
            context.addLine(to:CGPoint(x:x,y:bounds.height))
            if major {
                let value = step < 1 ? String(format:"%.1f",seconds) : timecode(seconds)
                (value as NSString).draw(at:CGPoint(x:x+3,y:0),withAttributes:attributes)
            }
        }
        context.strokePath()
    }
    private func drawFrames(in context: CGContext) {
        let frameWidth = pointsPerSecond/frameRate
        let labelStep = [1,2,5,10,20,50,100,200,500].first { Double($0)*frameWidth >= 54 } ?? 500
        let first = max(0,Int(floor(Double(offset-padding)/frameWidth)))
        let last = max(first,Int(ceil(Double(offset-padding+bounds.width)/frameWidth)))
        let attributes: [NSAttributedString.Key:Any] = [
            .font:UIFont(name:"PingFangSC-Regular",size:8) ?? UIFont.systemFont(ofSize:8),
            .foregroundColor:UIColor.white.withAlphaComponent(0.5)
        ]
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.22).cgColor)
        context.setLineWidth(0.5)
        for frame in first...last {
            let x = padding+CGFloat(Double(frame)*frameWidth)-offset
            let major = frame%labelStep == 0
            context.move(to:CGPoint(x:x,y:major ? bounds.height-5 : bounds.height-3))
            context.addLine(to:CGPoint(x:x,y:bounds.height))
            if major { ("\(frame) 帧" as NSString).draw(at:CGPoint(x:x+3,y:0),withAttributes:attributes) }
        }
        context.strokePath()
    }
}

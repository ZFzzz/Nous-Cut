import SwiftUI
import AVFoundation

struct ToolPanel: View {
    @ObservedObject var studio: NativeStudio
    let tool: String
    var embedded = false
    var onComplete: (() -> Void)? = nil
    @State private var duration = 3.0
    @State private var offset = 0.0
    @State private var value = 0.0
    @State private var secondary = 0.0
    @State private var third = 0.0
    @State private var caption = ""
    @State private var choice = "none"
    @State private var chosenAsset = ""
    @State private var enabled = false
    static let names = ["时长","分割","变速","音量","动画","删除","编辑","音频分离","抠像","AI 消除","调节","画质提升","滤镜","填充画幅","基础属性","蒙版","切画中画","替换","防抖","不透明度","音频降噪","节拍","复制","倒放","定格","裁剪","字幕"]
    static func icon(_ tool: String) -> String {
        ["时长":"arrow.left.and.right","分割":"scissors","变速":"speedometer","音量":"speaker.wave.2","动画":"sparkles.rectangle.stack","删除":"trash","编辑":"viewfinder","音频分离":"waveform","抠像":"person.crop.rectangle","AI 消除":"eraser","调节":"slider.horizontal.3","画质提升":"sparkle.magnifyingglass","滤镜":"camera.filters","智能裁剪":"viewfinder","填充画幅":"viewfinder","基础属性":"square.dashed","蒙版":"circle.lefthalf.filled","切画中画":"rectangle.on.rectangle","替换":"arrow.left.arrow.right","防抖":"hand.raised","不透明度":"square.on.square","音频降噪":"waveform.path","节拍":"metronome","复制":"plus.square.on.square","倒放":"backward","定格":"pause.rectangle","裁剪":"crop","字幕":"textformat"][tool] ?? "slider.horizontal.3"
    }
    private var shot: JSON { studio.selected ?? [:] }
    private var asset: JSON { studio.asset(for:shot) ?? [:] }
    private var video: Bool { text(asset["kind"]) == "video" }
    private var timedMedia: Bool { ["video","audio"].contains(text(asset["kind"])) || ["audio","soundLayer"].contains(text(studio.selectedClip?["kind"])) }
    private var hasSpeedCurve: Bool { text((studio.selectedClip?["timeMap"] as? JSON)?["kind"]) == "keyed" }
    private var hasTransformKeys: Bool {
        jsonItems(studio.selectedClip?["keys"]).contains { ["scale","offsetX","offsetY","rotation","stretchX","stretchY"].contains(text($0["property"])) }
    }
    private var editUnavailable: Bool {
        (["时长","变速"].contains(tool) && hasSpeedCurve) || (["裁剪","编辑"].contains(tool) && hasTransformKeys)
    }
    private var minimumDuration: Double {
        let video = studio.concatTimeline["video"] as? JSON ?? [:]
        return max(0.001,number(video["rateDen"],1)/max(1,number(video["rateNum"],30)))
    }
    private var maximumDuration: Double {
        guard timedMedia else { return max(3600,duration) }
        let available = number(asset["duration"],offset+duration*max(0.01,number(shot["speed"],1)))-offset
        return max(minimumDuration,available/max(0.01,number(shot["speed"],1)))
    }
    private var freezeRange: ClosedRange<Double> {
        let start = number(shot["offset"])/1000
        let end = start+number(shot["duration"])/1000*max(0.01,number(shot["speed"],1))
        return start...max(start+0.001,min(end,number(asset["duration"],end))-0.04)
    }
    private var restricted: Bool { studio.isTemplate && !["替换","裁剪","编辑"].contains(tool) }
    var body: some View {
        VStack(alignment:.leading,spacing:embedded ? 0 : 20) {
            if embedded {
                HStack {
                    Button(L("取消")) { finish() }.frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                    Spacer()
                    Text(L(tool)).font(StudioTheme.font(12,.semibold))
                    Spacer()
                    Button(L("重置")) { reset() }.frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                    Button(L("应用")) { Task { await apply() } }
                        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                        .font(StudioTheme.font(12,.semibold))
                        .accessibilityIdentifier("editor.tool.apply").disabled(editUnavailable)
                }.font(StudioTheme.font(12)).frame(height:44).padding(.horizontal,16)
                ScrollView { controls.padding(.horizontal,16).padding(.bottom,10) }
                    .scrollDismissesKeyboard(.immediately)
                    .frame(height:120)
            } else {
            if !embedded { LocalCover(url:studio.file(studio.cover(studio.selected))).frame(height:240)
                .scaleEffect(["裁剪","编辑"].contains(tool) ? value : 1)
                .offset(x:["裁剪","编辑"].contains(tool) ? CGFloat((50-secondary)*2) : 0,y:["裁剪","编辑"].contains(tool) ? CGFloat((50-third)*2) : 0)
                .frame(height:240).clipped().clipShape(RoundedRectangle(cornerRadius:10)) }
            if !embedded { Text(text(shot["label"])+" · "+L(video ? "视频" : "照片")).font(StudioTheme.font(11)).foregroundStyle(.secondary) }
            if restricted {
                Text(L("参考模板保留原版式和时间结构，可替换素材、调整裁剪或改写原文字。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
            } else {
                controls
                StudioButton(title:tool == "删除" ? "删除这段素材" : tool == "定格" ? "插入定格" : "应用",primary:true) { Task { await apply() } }
                    .accessibilityIdentifier("editor.tool.apply")
            }
            }
        }.onAppear(perform:load)
    }
    @ViewBuilder private var controls: some View {
        switch tool {
        case "时长" where hasSpeedCurve, "变速" where hasSpeedCurve:
            Text(L("此片段使用曲线变速，请先在曲线变速中调整或移除速度曲线。")) .font(StudioTheme.font(12)).foregroundStyle(.secondary)
        case "裁剪" where hasTransformKeys, "编辑" where hasTransformKeys:
            Text(L("此片段包含画面关键帧，请在关键帧中调整构图。")) .font(StudioTheme.font(12)).foregroundStyle(.secondary)
        case "时长":
            slider("片段时长",value:Binding(get:{ min(max(minimumDuration,duration),maximumDuration) },set:{ duration = $0 }),range:minimumDuration...maximumDuration,suffix:"秒")
            if timedMedia { slider("原素材起点",value:Binding(get:{ offset },set:{ offset = $0; duration = min(duration,maximumDuration) }),range:0...max(0.01,number(asset["duration"])-minimumDuration*max(0.01,number(shot["speed"],1))),suffix:"秒") }
        case "裁剪","编辑":
            if studio.usesConcat {
                NativeCropCanvas(studio:studio,scale:$value,x:$secondary,y:$third)
                    .frame(height:110)
            } else {
                slider("缩放",value:$value,range:1...3,suffix:"×")
                slider("横向位置",value:$secondary,range:0...100,suffix:"%")
                slider("纵向位置",value:$third,range:0...100,suffix:"%")
            }
        case "变速":
            if timedMedia { slider("播放速度",value:$value,range:0.25...4,suffix:"×") }
            else { Text(L("变速适用于视频，照片可通过时长调整停留时间。")).font(StudioTheme.font(12)).foregroundStyle(.secondary) }
        case "音量","不透明度": slider(tool,value:$value,range:0...100,suffix:"%")
        case "防抖","音频降噪","画质提升": slider(tool+"强度",value:$value,range:0...1,suffix:"")
        case "调节":
            slider("亮度",value:$value,range: -1...1,suffix:"")
            slider("对比度",value:$secondary,range:0.25...2,suffix:"")
            slider("饱和度",value:$third,range:0...2,suffix:"")
        case "滤镜": Picker(L("滤镜"),selection:$choice) { Text(L("原色")).tag("none"); Text(L("暖色")).tag("warm"); Text(L("冷色")).tag("cool"); Text(L("黑白")).tag("mono"); Text(L("胶片")).tag("film") }.pickerStyle(.segmented)
        case "蒙版":
            Picker(L("形状"),selection:$choice) { Text(L("无")).tag("none"); Text(L("圆形")).tag("circle"); Text(L("矩形")).tag("rectangle") }.pickerStyle(.segmented)
            slider("蒙版大小",value:$value,range:10...100,suffix:"%")
        case "动画":
            slider("入场淡入",value:$value,range:0...max(0.1,duration),suffix:"秒")
            slider("出场淡出",value:$secondary,range:0...max(0.1,duration),suffix:"秒")
        case "基础属性":
            slider("画面缩放",value:$value,range:1...3,suffix:"×")
            Toggle(L("从原大小缓缓推近"),isOn:$enabled).font(StudioTheme.font(12))
        case "智能裁剪","填充画幅":
            Toggle(L("填充画幅"),isOn:$enabled).font(StudioTheme.font(13))
            Text(L("将当前素材居中放大到填满项目画幅，超出边缘的画面会被裁切。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
        case "倒放","节拍": Toggle(L("启用")+tool,isOn:$enabled).font(StudioTheme.font(13))
        case "定格":
            if video {
                Text(L("从当前片段中取一帧，插入一段静止画面。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
                slider("定格帧在原素材中的位置",value:$value,range:freezeRange,suffix:"秒")
                slider("插入的停留时长",value:$duration,range:0.2...30,suffix:"秒")
            }
            else { Text(L("定格适用于视频。")).font(StudioTheme.font(12)).foregroundStyle(.secondary) }
        case "字幕": TextField(L("输入这段素材的字幕"),text:$caption,axis:.vertical).textFieldStyle(StudioFieldStyle())
        case "切画中画":
            Text(L("选择叠加到当前镜头上的素材")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
            ForEach(studio.assets.filter { text($0["role"]) != "selection-mask" && ["image","video"].contains(text($0["kind"])) },id:\.selfID) { item in
                Button { chosenAsset = text(item["id"]) } label: {
                    HStack { LocalCover(url:studio.file(text(item["cover"]))).frame(width:44,height:44).clipShape(RoundedRectangle(cornerRadius:5)); Text(text(item["name"])).font(StudioTheme.font(11)).lineLimit(1); Spacer(); if chosenAsset == text(item["id"]) { Image(systemName:"checkmark") } }
                }.buttonStyle(.plain)
            }
            slider("小窗大小",value:$value,range:10...70,suffix:"%")
            slider("横向位置",value:$secondary,range:0...100,suffix:"%")
            slider("纵向位置",value:$third,range:0...100,suffix:"%")
        case "分割": slider("片段内分割位置",value:$value,range:0.2...max(0.21,duration-0.2),suffix:"秒")
        case "替换": Text(L("应用后打开相册，可选择一张照片或一段视频替换当前素材。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
        case "删除": Text(L("从时间轴移除当前片段，可使用撤销恢复。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
        case "音频分离": Text(L("将当前视频的原声放入独立音轨。")).font(StudioTheme.font(12)).foregroundStyle(.secondary)
        default: EmptyView()
        }
    }
    private func slider(_ title: String,value: Binding<Double>,range: ClosedRange<Double>,suffix: String) -> some View {
        VStack(alignment:.leading,spacing:8) {
            HStack { Text(L(title)); Spacer(); Text(String(format:"%.2f",value.wrappedValue)+suffix).monospacedDigit().foregroundStyle(.secondary) }.font(StudioTheme.font(12))
            Slider(value:value,in:range).accessibilityLabel(L(title))
        }
    }
    private func load() {
        duration = number(shot["duration"],3000)/1000; offset = number(shot["offset"])/1000
        switch tool {
        case "裁剪","编辑":
            if let clip = studio.selectedClip {
                value = number(clip["scale"],1); secondary = 50-number(clip["offsetX"])*100; third = 50-number(clip["offsetY"])*100
            } else {
                let crop = shot["crop"] as? JSON ?? [:]; value = number(crop["scale"],1); secondary = number(crop["x"],50); third = number(crop["y"],50)
            }
        case "变速": value = number(shot["speed"],1)
        case "音量": value = number(shot["volume"],100)
        case "不透明度": value = number(shot["opacity"],100)
        case "防抖": value = number(shot["stabilize"],0.4)
        case "音频降噪": value = number(shot["denoise"],0.5)
        case "画质提升": value = number(shot["sharpness"],0.4)
        case "调节": value = number(shot["brightness"]); secondary = number(shot["contrast"],1); third = number(shot["saturation"],1)
        case "滤镜": choice = text(shot["filter"]).nilIfEmpty ?? "none"
        case "蒙版": choice = text((shot["mask"] as? JSON)?["shape"]).nilIfEmpty ?? "none"; value = number((shot["mask"] as? JSON)?["size"],80)
        case "动画": value = number(shot["fadeIn"]); secondary = number(shot["fadeOut"])
        case "基础属性": value = number(shot["zoom"],1); enabled = !(jsonItems(shot["keyframes"])).isEmpty
        case "智能裁剪","填充画幅": enabled = shot["smartCrop"] as? Bool ?? true
        case "倒放": enabled = shot["reverse"] as? Bool ?? true
        case "节拍":
            if let clip = studio.selectedClip {
                let media = studio.concatMedia.first { text($0["id"]) == text(clip["mediaId"]) }
                enabled = !text(media?["beats"]).isEmpty
            } else {
                enabled = shot.keys.contains("beats")
            }
        case "字幕": caption = text((studio.selectedClip?["text"] as? JSON)?["content"]).nilIfEmpty ?? text(shot["caption"])
        case "定格":
            value = min(freezeRange.upperBound,max(freezeRange.lowerBound,offset+max(0,studio.playhead-studio.shotStart(studio.selectedID))*number(shot["speed"],1)))
            duration = 3
        case "分割": value = max(0.2,duration/2)
        case "切画中画": value = 30; secondary = 95; third = 95
        default: break
        }
    }
    private func reset() {
        switch tool {
        case "裁剪","编辑": value = 1; secondary = 50; third = 50
        case "变速": value = 1
        case "音量","不透明度": value = 100
        case "防抖","音频降噪","画质提升": value = 0
        case "调节": value = 0; secondary = 1; third = 1
        case "滤镜","蒙版": choice = "none"; value = 80
        case "动画": value = 0; secondary = 0
        case "基础属性": value = 1; enabled = false
        case "填充画幅","智能裁剪","倒放","节拍": enabled = false
        case "字幕": caption = ""
        default: load()
        }
    }
    private func apply() async {
        guard !editUnavailable else { return }
        var changes: JSON = [:]
        var success = false
        switch tool {
        case "替换": finish(); await studio.photos(replace:true); return
        case "裁剪","编辑":
            success = await studio.request("fill/crop",["draftId":studio.draftID,"version":studio.version,"shotId":studio.selectedID,"crop":["scale":value,"x":secondary,"y":third]]) != nil
            if success { studio.edited() }
        case "分割": success = await studio.manual("split_shot",["shot_id":studio.selectedID,"at":value])
        case "删除": success = await studio.manual("remove_shot",["shot_id":studio.selectedID])
        case "复制": success = await studio.manual("duplicate_shot",["shot_id":studio.selectedID])
        case "音频分离": success = await studio.manual("detach_audio",["shot_id":studio.selectedID])
        case "切画中画": success = await studio.manual("set_picture_in_picture",["shot_id":studio.selectedID,"asset":chosenAsset,"size":value,"x":secondary,"y":third])
        case "时长": changes = ["duration":min(duration,maximumDuration)]; if timedMedia { changes["offset"] = offset }
        case "变速": changes = ["speed":value]
        case "音量": changes = ["volume":value]
        case "不透明度": changes = ["opacity":value]
        case "防抖": changes = ["stabilize":value]
        case "音频降噪": changes = ["denoise":value]
        case "画质提升": changes = ["sharpness":value]
        case "调节": changes = ["brightness":value,"contrast":secondary,"saturation":third]
        case "滤镜": changes = ["filter":choice]
        case "蒙版": changes = ["mask":["shape":choice,"size":value]]
        case "动画": changes = ["fade_in":value,"fade_out":secondary]
        case "基础属性": changes = enabled ? ["keyframes":[["at":0,"zoom":1],["at":duration,"zoom":value]]] : ["zoom":value]
        case "智能裁剪","填充画幅": changes = ["smart_crop":enabled]
        case "倒放": changes = ["reverse":enabled]
        case "节拍": changes = ["detect_beats":enabled]
        case "定格": changes = ["freeze_at":min(freezeRange.upperBound,max(freezeRange.lowerBound,value)),"duration":duration]
        case "字幕": changes = ["caption":caption]
        default: break
        }
        if !changes.isEmpty { success = await studio.edit(changes) }
        if success { finish() }
    }
    private func finish() {
        if let onComplete { onComplete() } else { studio.sheet = nil }
    }
}

private struct NativeCropCanvas: View {
    @ObservedObject var studio: NativeStudio
    @Binding var scale: Double
    @Binding var x: Double
    @Binding var y: Double
    @State private var image: UIImage?
    @State private var dragOrigin: (Double,Double)?
    @State private var scaleOrigin: Double?
    private var transformX: CGFloat {
        let clip = studio.selectedClip ?? [:]
        return CGFloat(scale * number(clip["stretchX"],1) * (clip["flipH"] as? Bool == true ? -1 : 1))
    }
    private var transformY: CGFloat {
        let clip = studio.selectedClip ?? [:]
        return CGFloat(scale * number(clip["stretchY"],1) * (clip["flipV"] as? Bool == true ? -1 : 1))
    }
    private var ratio: CGFloat {
        let video = studio.concatTimeline["video"] as? JSON ?? [:]
        return CGFloat(max(0.1,min(10,number(video["width"],720)/max(1,number(video["height"],1280)))))
    }
    var body: some View {
        HStack(spacing:12) {
            GeometryReader { geometry in
                ZStack {
                    Color.black
                    if let image {
                        Image(uiImage:image).resizable().aspectRatio(contentMode:.fit)
                            .frame(width:geometry.size.width,height:geometry.size.height)
                            .scaleEffect(x:transformX,y:transformY)
                            .rotationEffect(.degrees(number(studio.selectedClip?["rotation"])))
                            .offset(x:CGFloat((50-x)/100)*geometry.size.width,y:CGFloat((50-y)/100)*geometry.size.height)
                    } else { ProgressView() }
                }.frame(width:geometry.size.width,height:geometry.size.height).clipped()
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                        if dragOrigin == nil { dragOrigin = (x,y) }
                        guard let origin = dragOrigin,geometry.size.width > 0,geometry.size.height > 0 else { return }
                        x = min(1050,max(-950,origin.0-Double(gesture.translation.width/geometry.size.width)*100))
                        y = min(1050,max(-950,origin.1-Double(gesture.translation.height/geometry.size.height)*100))
                    }.onEnded { _ in dragOrigin = nil })
                    .simultaneousGesture(MagnificationGesture().onChanged { amount in
                        if scaleOrigin == nil { scaleOrigin = scale }
                        scale = min(100,max(0.01,(scaleOrigin ?? 1)*Double(amount)))
                    }.onEnded { _ in scaleOrigin = nil })
                    .accessibilityLabel(L("裁剪构图，可拖动画面并双指缩放"))
            }.aspectRatio(ratio,contentMode:.fit)
            VStack(alignment:.leading,spacing:5) {
                Text(L("拖动画面调整位置")).font(StudioTheme.font(11))
                Text(L("双指缩放 · ")+String(format:"%.2f×",scale)).font(StudioTheme.font(11)).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
        }.task(id:studio.selectedID) {
            guard let clip = studio.selectedClip,let asset = studio.asset(for:studio.selected ?? [:]),
                  let url = try? studio.library.assetURL(draft:studio.draftID,filename:text(asset["file"])) else { return }
            let kind = text(asset["kind"])
            let crop = clip["crop"] as? JSON ?? [:]
            let edges = [number(crop["left"]),number(crop["top"]),number(crop["right"]),number(crop["bottom"])].map { min(1,max(0,$0)) }
            let fraction = min(1,max(0,(studio.playhead-number(clip["start"]))/max(0.001,number(clip["duration"]))))
            let seconds = NativeAudioTimeMap(clip:clip)?.source(at:fraction) ?? number(clip["sourceStart"])
            image = await Task.detached(priority:.userInitiated) {
                let source: UIImage?
                if kind == "image" { source = UIImage(contentsOfFile:url.path) }
                else {
                    let generator = AVAssetImageGenerator(asset:AVURLAsset(url:url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width:1200,height:1200)
                    source = (try? generator.copyCGImage(at:CMTime(seconds:max(0,seconds),preferredTimescale:600),actualTime:nil)).map { UIImage(cgImage:$0) }
                }
                guard let source else { return nil }
                let normalized = UIGraphicsImageRenderer(size:source.size).image { _ in source.draw(in:CGRect(origin:.zero,size:source.size)) }
                guard let cg = normalized.cgImage else { return normalized }
                let width = CGFloat(cg.width), height = CGFloat(cg.height)
                let left = min(width-1,CGFloat(edges[0])*width), top = min(height-1,CGFloat(edges[1])*height)
                let cropWidth = min(width-left,max(1,CGFloat(max(0.1,1-edges[0]-edges[2]))*width))
                let cropHeight = min(height-top,max(1,CGFloat(max(0.1,1-edges[1]-edges[3]))*height))
                guard let cropped = cg.cropping(to:CGRect(x:left,y:top,width:cropWidth,height:cropHeight)) else { return normalized }
                return UIImage(cgImage:cropped)
            }.value
        }
    }
}

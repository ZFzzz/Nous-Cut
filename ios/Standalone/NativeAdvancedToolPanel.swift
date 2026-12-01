import SwiftUI
import AVFoundation

struct NativeAdvancedToolPanel: View {
    @ObservedObject var studio: NativeStudio
    let tool: JSON
    let onComplete: () -> Void

    @State private var words = ""
    @State private var color = "#ffffff"
    @State private var fontSize = 0.09
    @State private var weight = 700.0
    @State private var alignment = "center"
    @State private var shape = "square"
    @State private var size = 0.35
    @State private var transition = ""
    @State private var duration = 1.0
    @State private var speeds: [SpeedNode] = []
    @State private var clearCurve = false
    @State private var property = "scale"
    @State private var maskID = ""
    @State private var keyValue = 1.0
    @State private var keyAction = "set"
    @State private var transformScale = 1.0
    @State private var transformX = 0.0
    @State private var transformY = 0.0
    @State private var transformRotation = 0.0
    @State private var stretchX = 1.0
    @State private var stretchY = 1.0
    @State private var flipH = false
    @State private var flipV = false
    @State private var applying = false
    @State private var generatingAudio = false
    @State private var audioVoiceFile = ""
    @State private var audioRestFile = ""
    @State private var audioChoice = "voice"
    @State private var audioClipID = ""
    @State private var audioPlayer = AVPlayer()
    @State private var audioGeneration = UUID()
    @State private var message = ""

    private let colors = ["#ffffff", "#000000", "#ff5a5f", "#ffcc33", "#40c8a0", "#5599ff"]
    private var properties: [(String, String)] {
        if maskMode {
            var items = [("x", "横向位置"), ("y", "纵向位置"), ("scale", "缩放"), ("rotation", "旋转"), ("feather", "羽化"), ("expand", "扩展"), ("opacity", "不透明度")]
            if text((mask["source"] as? JSON)?["kind"]) == "shape" { items += [("width", "宽度"), ("height", "高度"), ("roundness", "圆角")] }
            return items
        }
        let visual = [("scale", "缩放"), ("offsetX", "横向位置"), ("offsetY", "纵向位置"), ("rotation", "旋转"), ("opacity", "不透明度")]
        switch text(clip["kind"]) {
        case "audio", "soundLayer": return [("volume", "音量")]
        case "video": return visual + [("volume", "音量")]
        default: return visual
        }
    }
    private var operation: String { text(tool["op"]).nilIfEmpty ?? text(tool["method"]) }
    private var clip: JSON { studio.selectedClip ?? [:] }
    private var reattachVideoID: String { text(clip["soundOf"]).nilIfEmpty ?? studio.selectedID }
    private var detachedSounds: [JSON] {
        guard !reattachVideoID.isEmpty, studio.concatClips.contains(where: { text($0["id"]) == reattachVideoID && text($0["kind"]) == "video" }) else { return [] }
        return studio.concatClips.filter { text($0["soundOf"]) == reattachVideoID }
    }
    private var transitions: [JSON] { studio.concatEffects.filter { text($0["kind"]).lowercased() == "transition" } }
    private var maskMode: Bool { ["setMaskKey", "clearMaskKey", "clearMaskKeys"].contains(operation) }
    private var masks: [JSON] { jsonItems(clip["masks"]) }
    private var mask: JSON { masks.first { text($0["id"]) == maskID } ?? [:] }
    private var captionLook: JSON? {
        studio.concatTracks.first { text($0["id"]) == text(clip["trackId"]) }?["captions"] as? JSON
    }
    private var currentKeys: [JSON] {
        if maskMode { return jsonItems((mask["keys"] as? JSON)?[property]) }
        return jsonItems(clip["keys"]).filter { text($0["property"]) == property }
    }
    private var keyAt: Double? {
        let start = number(clip["start"]), length = number(clip["duration"])
        guard length > 0, studio.playhead >= start, studio.playhead <= start + length else { return nil }
        return min(1, max(0, (studio.playhead - start) / length))
    }
    private var boundary: (time: Double, maxDuration: Double)? {
        guard !clip.isEmpty else { return nil }
        let start = number(clip["start"]), length = number(clip["duration"]), end = start + length
        let others = studio.concatClips.filter { text($0["id"]) != studio.selectedID && text($0["trackId"]) == text(clip["trackId"]) }
        var cuts: [(time: Double, maxDuration: Double)] = []
        if let previous = others.first(where: { abs(number($0["start"]) + number($0["duration"]) - start) < 0.04 }) {
            cuts.append((start, 2 * min(length, number(previous["duration"]))))
        }
        if let next = others.first(where: { abs(number($0["start"]) - end) < 0.04 }) {
            cuts.append((end, 2 * min(length, number(next["duration"]))))
        }
        return cuts.filter { $0.maxDuration >= 0.1 }.min(by: { abs($0.time-studio.playhead) < abs($1.time-studio.playhead) })
    }

    static func supports(_ tool: JSON) -> Bool {
        let key = text(tool["op"]).nilIfEmpty ?? text(tool["method"])
        return ["addTextClip", "styleTextRange", "setCaptionLook", "addShapeClip", "addTransitionClip", "setClipSpeedCurve", "setClipTransform", "setClipKey", "clearClipKey", "clearClipKeys", "setMaskKey", "clearMaskKey", "clearMaskKeys", "audio.separate", "reattachAudio"].contains(key)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(L("取消"), action: onComplete).frame(minWidth: 44, minHeight: 44).disabled(applying)
                Spacer()
                Text(ConcatToolUI.title(tool)).font(StudioTheme.font(12, .semibold))
                Spacer()
                Button(L("重置")) { reset() }.frame(minWidth: 44, minHeight: 44).disabled(generatingAudio || applying)
                Button(applying ? "处理中" : "应用") { Task { await apply() } }
                    .font(StudioTheme.font(12, .semibold)).frame(minWidth: 44, minHeight: 44)
                    .disabled(applying || generatingAudio || studio.processing || (operation == "audio.separate" && audioVoiceFile.isEmpty))
            }.font(StudioTheme.font(12)).padding(.horizontal, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    controls
                    if !message.isEmpty { Text(message).font(StudioTheme.font(11)).foregroundStyle(.orange) }
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }.scrollDismissesKeyboard(.immediately).frame(height: 150)
        }.background(StudioTheme.background).onAppear { reset(preserveWords: false) }
        .onChange(of: property) { _ in loadKeyValue() }
        .onChange(of: maskID) { _ in property = properties.first?.0 ?? "x"; loadKeyValue() }
        .onChange(of: studio.playhead) { _ in loadKeyValue() }
        .onChange(of: studio.selectedID) { _ in
            if operation == "audio.separate" && !generatingAudio && !applying {
                audioPlayer.pause(); audioVoiceFile = ""; audioRestFile = ""; audioClipID = ""
            }
        }
        .onDisappear { audioGeneration = UUID(); audioPlayer.pause() }
    }

    @ViewBuilder private var controls: some View {
        switch operation {
        case "addTextClip", "styleTextRange", "setCaptionLook":
            if operation == "setCaptionLook" && captionLook == nil {
                Text(L("请先选择字幕轨上的字幕片段。"))
            } else if operation == "styleTextRange" && text(clip["kind"]) != "text" {
                Text(L("请先选择文字片段。"))
            } else {
                if operation == "setCaptionLook" {
                    Text(L("应用到该字幕轨全部字幕")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                } else {
                    TextField(L("输入文字"), text: $words, axis: .vertical).font(StudioTheme.font(13))
                        .padding(9).background(StudioTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                }
                colorPicker
                slider("字号", value: $fontSize, range: 0.02...0.25, format: "%.3f")
                slider("字重", value: $weight, range: 100...900, step: 100, format: "%.0f")
                Picker(L("对齐"), selection: $alignment) {
                    Text(L("左对齐")).tag("left"); Text(L("居中")).tag("center"); Text(L("右对齐")).tag("right")
                }.pickerStyle(.segmented)
            }
        case "addShapeClip":
            Picker(L("图形"), selection: $shape) {
                Text(L("矩形")).tag("square"); Text(L("圆形")).tag("circle"); Text(L("三角形")).tag("triangle"); Text(L("星形")).tag("star"); Text(L("爱心")).tag("heart")
            }.pickerStyle(.menu)
            colorPicker
            slider("大小", value: $size, range: 0.05...1.5, format: "%.2f")
        case "addTransitionClip":
            if let boundary {
                Text("剪辑边界 \(timecode(boundary.time))").font(StudioTheme.font(11)).foregroundStyle(.secondary)
                Picker(L("转场"), selection: $transition) {
                    ForEach(transitions, id: \.advancedID) { item in Text(text(item["name"]).nilIfEmpty ?? text(item["id"])).tag(text(item["id"])) }
                }
                slider("时长（秒）", value: $duration, range: 0.1...min(3, boundary.maxDuration), format: "%.1f")
            } else { Text(L("请选择与相邻片段相接的片段。")) }
        case "setClipSpeedCurve":
            if clip.isEmpty { Text(L("请先选择片段。")) }
            else {
                HStack {
                    Button(L("匀速")) { setPreset([1,1,1]) }
                    Button(L("慢动作")) { setPreset([1,0.5,1]) }
                    Button(L("加速")) { setPreset([1,2,4]) }
                    Button(L("恢复匀速")) { clearCurve = true }
                }.font(StudioTheme.font(11))
                if clearCurve { Text(L("应用后移除速度曲线，保留当前平均速度。")) }
                else {
                    ForEach(speeds.indices, id: \.self) { index in
                        slider("节点 \(Int((speeds[index].at * 100).rounded()))%", value: $speeds[index].speed, range: 0.0625...16, format: "%.2f×")
                        if index > 0 && index < speeds.count - 1 {
                            slider("节点位置", value: $speeds[index].at, range: 0...1, format: "%.2f")
                            Button(L("删除此节点")) { speeds.remove(at: index) }.font(StudioTheme.font(11))
                        }
                    }
                    Button(L("当前位置添加节点")) { addSpeedNode() }.font(StudioTheme.font(11)).disabled(keyAt == nil)
                    Text(L("修改节点速度后应用。预设会替换现有曲线。")) .font(StudioTheme.font(10)).foregroundStyle(.secondary)
                }
            }
        case "reattachAudio":
            if detachedSounds.isEmpty { Text(L("当前片段没有关联的分离原声。")) }
            else { Text(L("还原会移除该视频关联的全部分离原声音轨，包括移动或剪开的片段，并恢复视频声音。音频滤镜使用最早关联片段的设置。")) .font(StudioTheme.font(11)) }
        case "audio.separate":
            if clip.isEmpty { Text(L("请先选择有声音的视频或音频片段。")) }
            else if generatingAudio {
                HStack { ProgressView(); Text(L("正在分离人声和伴奏，首次使用需要下载模型。")) }.font(StudioTheme.font(11))
            } else if audioVoiceFile.isEmpty {
                Text(L("生成人声和伴奏，再试听并选择当前片段使用的声音。")) .font(StudioTheme.font(11)).foregroundStyle(.secondary)
                Button(L("生成人声与伴奏")) { Task { await generateAudio() } }.frame(minHeight: 44)
            } else {
                Text(L("选择当前片段使用的声音")).font(StudioTheme.font(11))
                Picker(L("声音"), selection: $audioChoice) {
                    Text(L("人声")).tag("voice"); Text(L("伴奏")).tag("rest"); Text(L("两者")).tag("both")
                }.pickerStyle(.segmented)
                HStack {
                    Button(L("试听人声")) { playAudio(audioVoiceFile) }
                    Button(L("试听伴奏")) { playAudio(audioRestFile) }
                    Button(L("停止")) { audioPlayer.pause() }
                }.font(StudioTheme.font(11)).frame(minHeight: 44)
                Text(L("试听播放完整源音频。应用后保留片段原有裁剪和时间位置。")) .font(StudioTheme.font(10)).foregroundStyle(.secondary)
            }
        case "setClipTransform":
            if clip.isEmpty { Text(L("请先选择画面片段。")) }
            else {
                slider("缩放", value: $transformScale, range: 0.05...8, format: "%.2f×")
                slider("横向位置", value: $transformX, range: -3...3, format: "%.2f")
                slider("纵向位置", value: $transformY, range: -3...3, format: "%.2f")
                slider("旋转", value: $transformRotation, range: -180...180, step: 1, format: "%.0f°")
                slider("横向拉伸", value: $stretchX, range: 0.1...10, format: "%.2f×")
                slider("纵向拉伸", value: $stretchY, range: 0.1...10, format: "%.2f×")
                HStack { Toggle(L("水平镜像"), isOn: $flipH); Toggle(L("垂直镜像"), isOn: $flipV) }.font(StudioTheme.font(11))
            }
        case "setClipKey", "clearClipKey", "clearClipKeys", "setMaskKey", "clearMaskKey", "clearMaskKeys":
            if maskMode && masks.isEmpty { Text(L("请先为片段添加蒙版，再设置蒙版动画。")) }
            else if let at = keyAt {
                if maskMode {
                    Picker(L("蒙版"), selection: $maskID) { ForEach(Array(masks.enumerated()), id: \.offset) { index, item in
                        Text(text(item["name"]).nilIfEmpty ?? "蒙版 \(index+1)").tag(text(item["id"]))
                    } }
                }
                Text("当前位置 \(timecode(studio.playhead)) · 片段 \(Int((at * 100).rounded()))%") .font(StudioTheme.font(11)).foregroundStyle(.secondary)
                Picker(L("属性"), selection: $property) { ForEach(properties, id: \.0) { item in Text(item.1).tag(item.0) } }
                ScrollView(.horizontal, showsIndicators: false) { HStack {
                    ForEach(Array(currentKeys.enumerated()), id: \.offset) { _, key in
                        Button("点 \(Int((number(key["at"]) * 100).rounded()))%") { studio.seek(number(clip["start"]) + number(key["at"]) * number(clip["duration"])) }.frame(minHeight: 44)
                    }
                } }.font(StudioTheme.font(11))
                Picker(L("操作"), selection: $keyAction) { Text(L("设置点")).tag("set"); Text(L("删除点")).tag("delete"); Text(L("清除属性动画")).tag("clear") }.pickerStyle(.segmented)
                if keyAction == "set" { slider("数值", value: $keyValue, range: keyRange, format: "%.2f") }
            } else { Text(L("请先选择片段并将播放头移到片段内。")) }
        default: EmptyView()
        }
    }
    private var keyRange: ClosedRange<Double> {
        switch property {
        case "rotation": return -180...180
        case "offsetX", "offsetY", "x", "y", "expand": return -3...3
        case "opacity", "volume", "feather", "roundness": return 0...1
        case "width", "height": return 0...3
        default: return 0.05...8
        }
    }
    private var colorPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) {
            Text(L("颜色")).font(StudioTheme.font(11))
            ForEach(colors, id: \.self) { value in
                Button { color = value } label: {
                    Circle().fill(Color(uiColor: UIColor(red: CGFloat(Int(value.dropFirst().prefix(2), radix: 16) ?? 0)/255, green: CGFloat(Int(value.dropFirst(3).prefix(2), radix: 16) ?? 0)/255, blue: CGFloat(Int(value.suffix(2), radix: 16) ?? 0)/255, alpha: 1)))
                        .frame(width: 24, height: 24).overlay(Circle().stroke(color == value ? Color.white : Color.gray.opacity(0.4), lineWidth: color == value ? 2 : 1)).frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("颜色 \(value)")
            }
        } }
    }
    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 0.001, format: String) -> some View {
        VStack(spacing: 2) {
            HStack { Text(title); Spacer(); Text(String(format: format, value.wrappedValue)).monospacedDigit() }.font(StudioTheme.font(11))
            Slider(value: value, in: range, step: step).accessibilityLabel(title)
        }
    }
    private func reset(preserveWords: Bool = true) {
        message = ""
        audioPlayer.pause(); audioVoiceFile = ""; audioRestFile = ""; audioChoice = "voice"; audioClipID = studio.selectedID
        let existingStyle: JSON = operation == "setCaptionLook" ? (captionLook?["style"] as? JSON ?? [:]) : (clip["text"] as? JSON ?? [:])
        let style: JSON = !preserveWords && ["styleTextRange", "setCaptionLook"].contains(operation) ? existingStyle : [:]
        if !preserveWords { words = text(style["content"]) }
        color = text(style["color"]).nilIfEmpty ?? "#ffffff"
        fontSize = min(0.25, max(0.02, number(style["fontSize"], 0.09)))
        weight = min(900, max(100, number(style["fontWeight"], 700)))
        alignment = text(style["align"]).nilIfEmpty ?? "center"
        shape = "square"; size = 0.35; duration = 1
        transition = text(transitions.first?["id"])
        if let boundary { duration = min(duration, boundary.maxDuration) }
        let curve = jsonItems(clip["speedCurve"])
        speeds = curve.map { SpeedNode(at: number($0["at"]), speed: number($0["speed"], 1), slope: ($0["slope"] as? NSNumber)?.doubleValue) }
        if speeds.isEmpty { setPreset([number(clip["speed"], 1), number(clip["speed"], 1), number(clip["speed"], 1)]) }
        clearCurve = false
        transformScale = number(clip["scale"], 1); transformX = number(clip["offsetX"]); transformY = number(clip["offsetY"])
        transformRotation = number(clip["rotation"]); stretchX = number(clip["stretchX"], 1); stretchY = number(clip["stretchY"], 1)
        flipH = clip["flipH"] as? Bool ?? false; flipV = clip["flipV"] as? Bool ?? false
        maskID = text(masks.first?["id"])
        property = properties.first?.0 ?? "scale"
        keyAction = ["clearClipKey", "clearMaskKey"].contains(operation) ? "delete" : ["clearClipKeys", "clearMaskKeys"].contains(operation) ? "clear" : "set"
        loadKeyValue()
    }
    private func setPreset(_ values: [Double]) {
        speeds = zip([0.0, 0.5, 1.0], values).map { SpeedNode(at: $0.0, speed: $0.1, slope: nil) }
        clearCurve = false
    }
    private func addSpeedNode() {
        guard let at = keyAt, !speeds.contains(where: { abs($0.at-at) < 0.001 }) else { return }
        let nearest = speeds.min { abs($0.at-at) < abs($1.at-at) }
        speeds.append(SpeedNode(at: at, speed: nearest?.speed ?? 1, slope: nil))
        speeds.sort { $0.at < $1.at }
        clearCurve = false
    }
    private func generateAudio() async {
        guard !generatingAudio, !clip.isEmpty else { return }
        let selectedID = studio.selectedID
        let media = studio.concatMedia.first { text($0["id"]) == text(clip["mediaId"]) }
        let file = text(media?["path"])
        guard !file.isEmpty else { message = "无法定位原素材，请重新选择片段。"; return }
        var args: JSON = ["file": file]
        if let stream = clip["audioStream"] as? NSNumber { args["stream"] = stream }
        let generation = UUID()
        audioGeneration = generation
        message = ""; generatingAudio = true
        defer { if audioGeneration == generation { generatingAudio = false } }
        let reply = await studio.concatRequest("concat_audio_separate", args)
        guard audioGeneration == generation else { return }
        guard let output = reply?["result"] as? JSON else { message = studio.error.nilIfEmpty ?? "分离失败，请检查素材是否包含声音。"; return }
        let voice = text(output["voice"]), rest = text(output["rest"])
        guard !voice.isEmpty, !rest.isEmpty, FileManager.default.fileExists(atPath: voice), FileManager.default.fileExists(atPath: rest) else {
            message = "未能读取分离结果，请检查素材是否包含可用音频。"; return
        }
        guard studio.selectedID == selectedID else { message = "片段已切换，请重新选择并生成。"; return }
        audioClipID = selectedID; audioVoiceFile = voice; audioRestFile = rest
    }
    private func playAudio(_ file: String) {
        guard FileManager.default.fileExists(atPath: file) else { message = "试听文件不可用，请重新生成。"; return }
        audioPlayer.replaceCurrentItem(with: AVPlayerItem(url: URL(fileURLWithPath: file)))
        audioPlayer.play()
    }
    private func loadKeyValue() {
        let value = currentKeys.first { abs(number($0["at"]) - (keyAt ?? -1)) * number(clip["duration"]) <= 0.001 }
        let source = maskMode ? mask : clip
        let base = ["width", "height", "roundness"].contains(property) ? (source["source"] as? JSON ?? [:]) : source
        keyValue = number(value?["value"], number(base[property], ["scale", "opacity", "volume"].contains(property) ? 1 : 0))
        keyValue = min(keyRange.upperBound, max(keyRange.lowerBound, keyValue))
    }
    private func apply() async {
        var name = "concat_edit_" + operation
        var args: JSON = [:]
        switch operation {
        case "addTextClip", "styleTextRange":
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { message = "请输入文字。"; return }
            var style = operation == "styleTextRange" ? (clip["text"] as? JSON ?? [:]) : ["fontFamily": "PingFang SC"]
            if operation == "styleTextRange", words != text(style["content"]) {
                let count = words.unicodeScalars.count
                style["runs"] = jsonItems(style["runs"]).compactMap { original -> JSON? in
                    var run = original
                    let start = min(count, max(0, Int(number(run["start"]))))
                    let end = min(count, max(start, Int(number(run["end"]))))
                    guard end > start else { return nil }
                    run["start"] = start; run["end"] = end
                    return run
                }
            }
            style["content"] = words; style["color"] = color; style["fontSize"] = fontSize; style["fontWeight"] = weight; style["align"] = alignment
            if operation == "addTextClip" { args = ["start": studio.playhead, "style": style, "above": true] }
            else {
                guard text(clip["kind"]) == "text" else { message = "请先选择文字片段。"; return }
                name = "concat_edit_updateClip"; args = ["clipId": studio.selectedID, "patch": ["text": style]]
            }
        case "setCaptionLook":
            guard var look = captionLook, var style = look["style"] as? JSON else { message = "请先选择字幕轨上的字幕。"; return }
            style["color"] = color; style["fontSize"] = fontSize; style["fontWeight"] = weight; style["align"] = alignment
            look["style"] = style
            args = ["trackId": text(clip["trackId"]), "look": look]
        case "addShapeClip":
            args = ["start": studio.playhead, "name": "图形", "above": true, "style": ["kind": shape, "fill": color, "width": size]]
        case "addTransitionClip":
            guard let boundary, !transition.isEmpty else { message = "请先选择相接的片段和转场。"; return }
            let length = min(duration, boundary.maxDuration)
            args = ["start": boundary.time-length/2, "duration": length, "name": "转场", "transitionId": transition]
        case "setClipSpeedCurve":
            guard !clip.isEmpty else { message = "请先选择片段。"; return }
            let sorted = speeds.sorted { $0.at < $1.at }
            guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.1.at - $0.0.at > 0.0001 }) else { message = "请调整节点位置，避免重叠。"; return }
            let curve: [JSON] = sorted.map { node in
                var point: JSON = ["at": node.at, "speed": node.speed]
                if let slope = node.slope { point["slope"] = slope }
                return point
            }
            args = ["clipId": studio.selectedID, "curve": clearCurve ? NSNull() : curve as Any, "ripple": false]
        case "reattachAudio":
            guard !detachedSounds.isEmpty else { message = "当前片段没有关联的分离原声。"; return }
            args = ["clipId": reattachVideoID]
        case "audio.separate":
            guard !audioVoiceFile.isEmpty, !audioRestFile.isEmpty, studio.selectedID == audioClipID else { message = "请先生成当前片段的人声和伴奏。"; return }
            name = "concat_edit_setClipVoice"
            args = ["clipId": audioClipID, "voice": ["kind": "vocals", "voice": audioChoice == "rest" ? 0 : 1, "background": audioChoice == "voice" ? 0 : 1]]
        case "setClipTransform":
            guard !clip.isEmpty else { message = "请先选择画面片段。"; return }
            var transform: JSON = ["op": "setClipTransform", "clipId": studio.selectedID]
            let fields: [(String, Double, Double)] = [
                ("scale", transformScale, 1), ("offsetX", transformX, 0), ("offsetY", transformY, 0),
                ("rotation", transformRotation, 0), ("stretchX", stretchX, 1), ("stretchY", stretchY, 1)
            ]
            for (key, value, fallback) in fields where value != number(clip[key], fallback) { transform[key] = value }
            var patch: JSON = [:]
            if flipH != (clip["flipH"] as? Bool ?? false) { patch["flipH"] = flipH }
            if flipV != (clip["flipV"] as? Bool ?? false) { patch["flipV"] = flipV }
            var commands: [JSON] = []
            if transform.count > 2 { commands.append(transform) }
            if !patch.isEmpty { commands.append(["op": "updateClip", "clipId": studio.selectedID, "patch": patch]) }
            guard !commands.isEmpty else { onComplete(); return }
            name = "concat_edit_batch"; args = ["commands": commands]
        case "setMaskKey", "clearMaskKey", "clearMaskKeys":
            guard let at = keyAt, !maskID.isEmpty else { message = "请选择蒙版并将播放头移到片段内。"; return }
            name = keyAction == "clear" ? "concat_edit_clearMaskKeys" : keyAction == "delete" ? "concat_edit_clearMaskKey" : "concat_edit_setMaskKey"
            args = ["clipId": studio.selectedID, "maskId": maskID, "number": property]
            if keyAction != "clear" { args["at"] = at }
            if keyAction == "set" { args["value"] = keyValue }
        case "setClipKey", "clearClipKey", "clearClipKeys":
            guard let at = keyAt else { message = "请将播放头移到选中的片段内。"; return }
            name = keyAction == "clear" ? "concat_edit_clearClipKeys" : keyAction == "delete" ? "concat_edit_clearClipKey" : "concat_edit_setClipKey"
            args = ["clipId": studio.selectedID, "property": property]
            if keyAction != "clear" { args["at"] = at }
            if keyAction == "set" { args["value"] = keyValue }
        default: return
        }
        applying = true
        defer { applying = false }
        if await studio.concatManual(name, args) { onComplete() }
        else { message = studio.error.nilIfEmpty ?? "应用失败，请重试。" }
    }
}

private struct SpeedNode {
    var at: Double
    var speed: Double
    var slope: Double?
}

private extension Dictionary where Key == String, Value == Any {
    var advancedID: String { text(self["id"]) }
}

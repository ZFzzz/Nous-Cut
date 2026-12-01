import SwiftUI

struct NativeEffectPanel: View {
    @ObservedObject var studio: NativeStudio
    let onComplete: () -> Void

    @State private var videoEffects: [JSON] = []
    @State private var audioEffects: [JSON] = []
    @State private var selectedChain = "videoEffects"
    @State private var selectedIndex: Int?
    @State private var applying = false
    @State private var message = ""
    @State private var originalClipID = ""
    @State private var originalChains = ""
    @State private var videoEffectStructureChanged = false
    @State private var pendingKeys: [JSON] = []

    private var clip: JSON { studio.selectedClip ?? [:] }
    private var audioOnly: Bool { ["audio", "soundLayer"].contains(text(clip["kind"])) }
    private var chain: [JSON] { selectedChain == "filters" ? audioEffects : videoEffects }
    private var packages: [JSON] {
        studio.concatEffects.filter { item in
            let kind = text(item["kind"]).lowercased()
            return selectedChain == "filters" ? kind == "audio" : ["effect", "filter"].contains(kind)
        }
    }
    private var selected: JSON? {
        guard let index = selectedIndex, chain.indices.contains(index) else { return nil }
        return chain[index]
    }
    private var package: JSON? { packages.first { text($0["id"]) == text(selected?["id"]) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(L("取消"), action: onComplete).frame(minWidth: 44, minHeight: 44)
                Spacer()
                Text(L("效果与滤镜")).font(StudioTheme.font(12, .semibold))
                Spacer()
                Button(L("重置")) { load() }.frame(minWidth: 44, minHeight: 44)
                Button(applying ? "处理中" : "应用") { Task { await apply() } }
                    .font(StudioTheme.font(12, .semibold)).frame(minWidth: 44, minHeight: 44)
                    .disabled(applying || studio.processing || clip.isEmpty)
            }.font(StudioTheme.font(12)).padding(.horizontal, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if clip.isEmpty {
                        Text(L("请先选择片段。"))
                    } else {
                        if !audioOnly && text(clip["kind"]) == "video" {
                            Picker(L("效果类型"), selection: $selectedChain) {
                                Text(L("画面")).tag("videoEffects")
                                Text(L("声音")).tag("filters")
                            }.pickerStyle(.segmented).onChange(of: selectedChain) { _ in selectedIndex = nil }
                        }
                        Text(L("已添加")).font(StudioTheme.font(11, .semibold))
                        if chain.isEmpty { Text(L("尚未添加效果")).foregroundStyle(.secondary) }
                        ForEach(chain.indices, id: \.self) { index in
                            HStack {
                                Button { selectedIndex = index } label: {
                                    HStack {
                                        Text(displayName(chain[index])).foregroundStyle(.primary)
                                        Spacer()
                                        if selectedIndex == index { Image(systemName: "checkmark") }
                                    }.contentShape(Rectangle())
                                }.frame(minHeight: 44)
                                Button(L("移除")) { remove(index) }.frame(minWidth: 44, minHeight: 44)
                            }
                        }
                        if let selected, let index = selectedIndex {
                            Text(displayName(selected)).font(StudioTheme.font(12, .semibold))
                            Toggle(L("启用效果"), isOn: Binding(get: { (selected["enabled"] as? Bool) != false }, set: { enabled in
                                var items = chain
                                guard items.indices.contains(index) else { return }
                                items[index]["enabled"] = enabled
                                setChain(items)
                            })).frame(minHeight: 44)
                            if let package {
                                ForEach(Array(jsonItems(package["params"]).enumerated()), id: \.offset) { _, parameter in
                                    parameterControl(parameter, index: index)
                                }
                            } else {
                                Text(L("当前版本没有此效果的参数信息，已保留原设置。"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(L("添加效果")).font(StudioTheme.font(11, .semibold))
                        if packages.isEmpty { Text(L("没有可用的效果。请检查效果目录是否加载。")) }
                        ForEach(packages.indices, id: \.self) { index in
                            let item = packages[index]
                            Button { add(item) } label: {
                                HStack { Text(text(item["name"]).nilIfEmpty ?? text(item["id"])); Spacer(); Image(systemName: "plus") }
                                    .contentShape(Rectangle())
                            }.frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    if !message.isEmpty { Text(message).foregroundStyle(.orange) }
                }.font(StudioTheme.font(11)).padding(.horizontal, 16).padding(.bottom, 12)
            }.scrollDismissesKeyboard(.immediately).frame(height: 150)
        }.background(StudioTheme.background)
            .task { await studio.loadConcatTools(); load() }
    }

    @ViewBuilder private func parameterControl(_ parameter: JSON, index: Int) -> some View {
        let key = text(parameter["key"]), label = text(parameter["label"]).nilIfEmpty ?? key
        let type = text(parameter["type"])
        let minimum = number(parameter["min"]), maximum = number(parameter["max"])
        let value = parameterValue(key, index: index, fallback: number(parameter["default"]))
        if type == "bool" {
            Toggle(label, isOn: Binding(get: { value != 0 }, set: { setParameter(key, value: $0 ? 1 : 0, index: index) }))
                .frame(minHeight: 44)
        } else if type == "enum" {
            let values = (parameter["values"] as? [NSNumber] ?? []).map(\.doubleValue)
            let labels = parameter["labels"] as? [String] ?? []
            Picker(label, selection: Binding(get: { value }, set: { setParameter(key, value: $0, index: index) })) {
                ForEach(values.indices, id: \.self) { i in Text(i < labels.count ? labels[i] : String(values[i])).tag(values[i]) }
            }.frame(minHeight: 44)
        } else if type == "color" {
            ScrollView(.horizontal, showsIndicators: false) { HStack {
                Text(label)
                ForEach([0xffffffff, 0x000000ff, 0xff5555ff, 0xffcc33ff, 0x44bb88ff, 0x5599ffff] as [UInt32], id: \.self) { color in
                    Button { setParameter(key, value: Double(color), index: index) } label: {
                        Circle().fill(Color(red: Double((color >> 24) & 255)/255, green: Double((color >> 16) & 255)/255, blue: Double((color >> 8) & 255)/255))
                            .frame(width: 24, height: 24).frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("\(label)颜色")
                }
            } }
        } else if type == "point" {
            VStack {
                ForEach(["x", "y"], id: \.self) { axis in
                    let coordinate = key + "." + axis
                    HStack { Text(label + (axis == "x" ? " 横向" : " 纵向")); Spacer(); Text(String(format: "%.2f", parameterValue(coordinate, index: index, fallback: 0.5))) }
                    Slider(value: Binding(get: { min(1, max(0, parameterValue(coordinate, index: index, fallback: 0.5))) },
                        set: { setParameter(coordinate, value: $0, index: index) }), in: 0...1).frame(minHeight: 44)
                }
            }
        } else if ["float", "int"].contains(type), maximum > minimum {
            VStack {
                HStack { Text(label); Spacer(); Text(String(format: type == "int" ? "%.0f" : "%.2f", value) + text(parameter["unit"])) }
                Slider(value: Binding(get: { min(maximum, max(minimum, value)) }, set: { setParameter(key, value: $0, index: index) }),
                       in: minimum...maximum, step: max(type == "int" ? 1 : 0.001, number(parameter["step"])))
                    .accessibilityLabel(label).frame(minHeight: 44)
                if selectedChain == "videoEffects", parameter["animate"] as? Bool == true {
                    HStack {
                        Button(L("添加关键帧")) { queueKey("setEffectKey", key: key, index: index, value: value) }
                        Button(L("删除当前位置")) { queueKey("clearEffectKey", key: key, index: index, value: value) }
                        Button(L("清除动画")) { queueKey("clearEffectKeys", key: key, index: index, value: value) }
                    }.buttonStyle(.bordered).frame(minHeight: 44)
                }
            }
        } else {
            Text("\(label) 暂不支持在此处修改，原值会保留。") .foregroundStyle(.secondary)
        }
    }

    private func displayName(_ item: JSON) -> String {
        let id = text(item["id"])
        return text(studio.concatEffects.first { text($0["id"]) == id }?["name"]).nilIfEmpty ?? id
    }
    private func parameterValue(_ key: String, index: Int, fallback: Double) -> Double {
        guard chain.indices.contains(index) else { return fallback }
        return number((chain[index]["params"] as? JSON)?[key], fallback)
    }
    private func setParameter(_ key: String, value: Double, index: Int) {
        var items = chain
        guard items.indices.contains(index) else { return }
        var params = items[index]["params"] as? JSON ?? [:]
        params[key] = value
        items[index]["params"] = params
        setChain(items)
    }
    private func setChain(_ items: [JSON]) {
        if selectedChain == "filters" { audioEffects = items } else { videoEffects = items }
    }
    private func add(_ package: JSON) {
        guard pendingKeys.isEmpty else {
            message = "请先应用关键帧调整，再添加或移除效果。"; return
        }
        var items = chain
        var params: [String: Double] = [:]
        for parameter in jsonItems(package["params"]) {
            let key = text(parameter["key"])
            if text(parameter["type"]) == "point" {
                params[key + ".x"] = 0.5
                params[key + ".y"] = 0.5
            } else { params[key] = number(parameter["default"]) }
        }
        items.append(["id": text(package["id"]), "enabled": true, "params": params])
        setChain(items); selectedIndex = items.count - 1
        if selectedChain == "videoEffects" { videoEffectStructureChanged = true }
    }
    private func remove(_ index: Int) {
        guard pendingKeys.isEmpty else {
            message = "请先应用关键帧调整，再添加或移除效果。"; return
        }
        var items = chain
        guard items.indices.contains(index) else { return }
        items.remove(at: index); setChain(items); selectedIndex = nil
        if selectedChain == "videoEffects" { videoEffectStructureChanged = true }
    }
    private func load() {
        videoEffects = jsonItems(clip["videoEffects"])
        audioEffects = jsonItems(clip["filters"])
        selectedChain = audioOnly ? "filters" : "videoEffects"
        selectedIndex = nil; message = ""; pendingKeys = []
        originalClipID = studio.selectedID
        originalChains = chainSnapshot(clip)
        videoEffectStructureChanged = false
    }
    private func chainSnapshot(_ clip: JSON) -> String {
        let value: JSON = ["videoEffects": clip["videoEffects"] ?? [], "filters": clip["filters"] ?? []]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let result = String(data: data, encoding: .utf8) else { return "" }
        return result
    }
    private func queueKey(_ operation: String, key: String, index: Int, value: Double) {
        guard !videoEffectStructureChanged else {
            message = "请先应用效果，再添加动画。"; return
        }
        let start = number(clip["start"]), duration = number(clip["duration"])
        guard duration > 0, studio.playhead >= start, studio.playhead <= start + duration else {
            message = "请先将播放头移动到片段内。"; return
        }
        var command: JSON = ["op": operation, "clipId": originalClipID, "entry": index, "key": key]
        if operation != "clearEffectKeys" { command["at"] = min(1, max(0, (studio.playhead-start)/duration)) }
        if operation == "setEffectKey" { command["value"] = value }
        pendingKeys.append(command)
        message = "关键帧调整将在点击应用后生效。"
    }
    private func apply() async {
        guard !clip.isEmpty, studio.selectedID == originalClipID, chainSnapshot(clip) == originalChains else {
            message = "片段或效果已改变，请重新打开效果面板。"; return
        }
        applying = true
        defer { applying = false }
        let patch: JSON = ["videoEffects": videoEffects, "filters": audioEffects]
        let commands: [JSON] = [["op": "updateClip", "clipId": originalClipID, "patch": patch]] + pendingKeys
        if await studio.concatManual("concat_edit_batch", ["commands": commands]) { onComplete() }
    }
}

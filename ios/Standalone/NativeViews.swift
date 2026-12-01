import AVKit
import SwiftUI
import UniformTypeIdentifiers

// Tokens follow the approved monochrome prototype.
enum StudioTheme {
    static let background = Color(white:0.035)
    static let surface = Color(white:0.085)
    static let raised = Color(white:0.15)
    static let line = Color.white.opacity(0.13)
    static let silver = Color(white:0.83)
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(weight == .semibold || weight == .bold ? "PingFangSC-Semibold" : "PingFangSC-Regular",size:size)
    }
}
struct StudioButton: View {
    let title: String
    var primary = false
    var action: () -> Void
    var body: some View {
        Button(action:action) {
            Text(L(title)).font(StudioTheme.font(12,.semibold)).frame(maxWidth:.infinity,minHeight:44)
                .foregroundStyle(primary ? .black : .white)
                .background(primary ? StudioTheme.silver : StudioTheme.raised,in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(StudioTheme.line,lineWidth:0.5))
        }.buttonStyle(.plain)
    }
}
struct StudioIcon: View {
    let name: String
    let label: String
    var action: () -> Void
    var body: some View {
        Button(action:action) { Image(systemName:name).font(.system(size:17,weight:.medium)).frame(width:44,height:44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(L(label))
    }
}
struct LocalCover: View {
    let url: URL?
    var fit = false
    var body: some View {
        GeometryReader { geometry in
            if let url,let image = UIImage(contentsOfFile:url.path) {
                if fit {
                    Image(uiImage:image).resizable().scaledToFit().frame(width:geometry.size.width,height:geometry.size.height).background(.black)
                } else {
                    Image(uiImage:image).resizable().scaledToFill().frame(width:geometry.size.width,height:geometry.size.height).clipped()
                }
            } else {
                StudioTheme.surface.overlay(Image(systemName:"film").font(.system(size:24,weight:.ultraLight)).foregroundStyle(.white.opacity(0.25)))
            }
        }.clipped()
    }
}
struct NativePlayer: UIViewRepresentable {
    let player: AVPlayer
    class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface(); view.video.videoGravity = .resizeAspect; view.backgroundColor = .black; return view
    }
    func updateUIView(_ view: Surface,context: Context) { view.video.player = player }
}
struct NativePopGesture: View {
    let onBack: () -> Void
    var body: some View {
        Color.clear.frame(width:20).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:12).onEnded { gesture in
                let distance = gesture.translation
                if distance.width > 65 && abs(distance.height) < distance.width*0.6 { onBack() }
            })
            .accessibilityHidden(true)
    }
}

extension View {
    @ViewBuilder func studioVerticalBounce() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize,axes:.vertical)
        } else {
            self
        }
    }
}

struct StudioRoot: View {
    @ObservedObject var studio: NativeStudio
    init(studio: NativeStudio) {
        self.studio = studio
        if #unavailable(iOS 16.4) { UIScrollView.appearance().bounces = false }
    }
    var body: some View {
        NavigationStack(path:$studio.path) {
            workspace.navigationDestination(for:String.self) { route in
                if route == "editor" { NativeEditor(studio:studio) }
            }
        }
        .studioVerticalBounce()
        .background(NativePageGestures(enabled:studio.path.isEmpty && studio.sheet == nil))
        .tint(.white).font(StudioTheme.font(13)).preferredColorScheme(.dark)
        .onChange(of:studio.path) { path in
            if path.isEmpty { Task { await studio.refresh() } }
        }
        .sheet(isPresented:Binding(get:{ studio.sheet != nil },set:{ if !$0 { studio.sheet = nil } })) {
            StudioSheet(studio:studio,kind:studio.sheet ?? "")
                .studioVerticalBounce()
                .preferredColorScheme(.dark).font(StudioTheme.font(13)).tint(StudioTheme.silver)
                .interactiveDismissDisabled(true)
                .presentationDragIndicator(.hidden)
        }
        .alert(L("操作未完成"),isPresented:Binding(get:{ !studio.error.isEmpty && studio.sheet == nil },set:{ if !$0 { studio.error = "" } })) {
            Button(L("知道了"),role:.cancel) { studio.error = "" }
        } message: { Text(L(studio.error)) }
        .environment(\.locale, Locale(identifier: NativeLocalization.language))
        .overlay(alignment:.top) {
            if !studio.toast.isEmpty {
                Text(L(studio.toast)).font(StudioTheme.font(12)).padding(14).background(.regularMaterial,in:Capsule()).padding(.top,20)
                    .task(id:studio.toast) { try? await Task.sleep(nanoseconds:2_500_000_000); studio.toast = "" }
            }
        }
    }
    private var workspace: some View {
        VStack(spacing:0) {
            HStack {
                HStack(spacing:8) { Image(uiImage:UIImage(named:"AppIcon60x60") ?? UIImage(systemName:"circle.lefthalf.filled")!).resizable().scaledToFit().frame(width:22,height:22).clipShape(RoundedRectangle(cornerRadius:5)); Text("Nous Cut").font(StudioTheme.font(16,.semibold)) }
                Spacer()
                Menu {
                    Picker(L("界面语言"), selection: $studio.languagePreference) {
                        Text(L("跟随系统")).tag("")
                        ForEach(NativeLocalization.languages, id: \.id) { language in
                            Text(language.name).tag(language.id)
                        }
                    }
                } label: {
                    Image(systemName: "globe").font(.system(size: 15)).frame(width: 44, height: 44)
                }.accessibilityLabel(L("界面语言")).accessibilityIdentifier("home.language")
                Button { studio.sheet = "settings" } label: { Label(L("模型设置"),systemImage:"slider.horizontal.3").font(StudioTheme.font(11)) }.buttonStyle(.plain)
            }.padding(.horizontal,22).frame(height:56)
            if studio.tab == "创作" {
                HomeDashboard(studio:studio)
            } else {
                Group {
                    if studio.tab == "草稿箱" { DraftLibrary(studio:studio) }
                    else { TaskLibrary(studio:studio) }
                }.padding(.horizontal,22).padding(.top,24).padding(.bottom,12)
            }
            HStack(spacing:0) {
                ForEach([("创作","plus"),("剪辑中","circle.dotted"),("草稿箱","square.stack")],id:\.0) { title,icon in
                    Button {
                        studio.tab = title
                        Task { await studio.refresh() }
                    } label: {
                        VStack(spacing:5) { Image(systemName:icon).font(.system(size:18,weight:.light)); Text(L(title)).font(StudioTheme.font(10)) }
                            .foregroundStyle(studio.tab == title ? .white : .white.opacity(0.4))
                            .frame(maxWidth:.infinity,minHeight:58)
                            .background(studio.tab == title ? StudioTheme.surface : .clear,in:RoundedRectangle(cornerRadius:12))
                    }.buttonStyle(.plain).accessibilityAddTraits(studio.tab == title ? .isSelected : [])
                }
            }.padding(.horizontal,16).padding(.top,8).background(StudioTheme.background.overlay(alignment:.top) { Rectangle().fill(StudioTheme.line).frame(height:0.5) })
        }.background(StudioTheme.background).toolbar(.hidden,for:.navigationBar)
    }
}

struct HomeDashboard: View {
    @ObservedObject var studio: NativeStudio
    private let examples = [
        ("照片做成短片","用刚选的照片按顺序做成短片"),
        ("只换一张照片","把第一段换成新照片，保留其他镜头"),
        ("音乐盖过人声","降低背景音乐，保留清晰的人声")
    ]
    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 540
            VStack(alignment:.leading,spacing:compact ? 10 : 16) {
                VStack(alignment:.leading,spacing:6) {
                    Text(L("想剪什么？")).font(StudioTheme.font(20,.semibold))
                    Text(L("选好素材，让想法成为作品。")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                }
                Button { Task { await studio.beginCreation() } } label: {
                    HStack(spacing:12) {
                        Image(systemName:"plus").font(.system(size:20,weight:.light))
                        Text(L(studio.busy.isEmpty ? "开始创作" : studio.busy)).font(StudioTheme.font(13,.semibold)).lineLimit(1)
                        Spacer()
                        if studio.busy.isEmpty { Image(systemName:"arrow.up.right").font(.system(size:15,weight:.light)) }
                        else { ProgressView().tint(StudioTheme.silver) }
                    }.padding(.horizontal,20).frame(height:compact ? 58 : 76)
                        .foregroundStyle(StudioTheme.silver).background(Color(white:0.12),in:RoundedRectangle(cornerRadius:16))
                        .overlay(RoundedRectangle(cornerRadius:16).stroke(.white.opacity(0.18),lineWidth:0.7))
                }.buttonStyle(HomeCreateButtonStyle()).disabled(!studio.busy.isEmpty).accessibilityIdentifier("home.create")
                Button { studio.referenceInput = ""; studio.sheet = "reference" } label: {
                    HStack(spacing:10) {
                        Image(systemName:"link")
                        Text(L("粘贴链接拆视频")).font(StudioTheme.font(12,.semibold))
                        Spacer()
                        Image(systemName:"chevron.right").font(.system(size:10))
                    }.padding(.horizontal,16).frame(height:42)
                        .foregroundStyle(StudioTheme.silver).background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:12))
                }.buttonStyle(.plain).accessibilityIdentifier("home.reference")
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Text(L("怎么和 AI 说")).font(StudioTheme.font(12,.semibold))
                        Button { studio.showHelp() } label: { Image(systemName:"questionmark.circle") }
                            .font(StudioTheme.font(11)).buttonStyle(.plain).accessibilityLabel(L("查看怎么和 AI 说"))
                        Spacer()
                        Button(L("查看全部")) { studio.showHelp() }.font(StudioTheme.font(10)).foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                    ForEach(Array(examples.prefix(compact ? 2 : 3)),id:\.0) { title,prompt in
                        Button { studio.showHelp(topic:title) } label: {
                            HStack(spacing:10) {
                                Image(systemName:"text.bubble").font(.system(size:13,weight:.light)).foregroundStyle(.secondary)
                                Text(L(prompt)).font(StudioTheme.font(11)).lineLimit(1)
                                Spacer(minLength:0)
                                Image(systemName:"chevron.right").font(.system(size:9)).foregroundStyle(.secondary)
                            }.padding(.horizontal,12).frame(height:compact ? 38 : 44)
                                .background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:10))
                        }.buttonStyle(.plain)
                    }
                }
                Spacer(minLength:0)
                RecentDrafts(studio:studio,width:geometry.size.width-44)
            }.padding(.horizontal,22).padding(.vertical,compact ? 12 : 24)
                .frame(width:geometry.size.width,height:geometry.size.height,alignment:.topLeading)
        }
    }
}

private struct HomeCreateButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.78 : 1).scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.easeOut(duration:0.12),value:configuration.isPressed)
    }
}

struct RecentDrafts: View {
    @ObservedObject var studio: NativeStudio
    let width: CGFloat
    private var items: [JSON] { studio.drafts.filter { !($0["deletedAt"] is String) } }
    var body: some View {
        let edge: CGFloat = 68
        let capacity = max(1,Int((max(0,width)+10)/(edge+10)))
        let overflow = items.count > capacity
        let shown = Array(items.prefix(overflow ? max(0,capacity-1) : capacity))
        VStack(alignment:.leading,spacing:12) {
            Text(L("最近草稿")).font(StudioTheme.font(12,.semibold))
            if items.isEmpty {
                Text(L("你的创作会自动保存在这里")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                    .frame(height:82,alignment:.topLeading).frame(maxWidth:.infinity,alignment:.leading)
            } else {
                HStack(alignment:.top,spacing:10) {
                    ForEach(shown,id:\.selfID) { item in
                        Button { Task { await studio.open(text(item["id"])) } } label: {
                            VStack(alignment:.leading,spacing:6) {
                                LocalCover(url:studio.file(text(item["cover"]))).frame(width:edge,height:edge)
                                    .clipShape(RoundedRectangle(cornerRadius:8))
                                Text(text(item["name"])).font(StudioTheme.font(9)).lineLimit(1).frame(width:edge,alignment:.leading)
                            }
                        }.buttonStyle(.plain).accessibilityLabel(L("继续编辑 ")+text(item["name"]))
                    }
                    if overflow {
                        Button { studio.tab = "草稿箱" } label: {
                            Image(systemName:"ellipsis").font(.system(size:21,weight:.light)).frame(width:edge,height:edge)
                                .background(StudioTheme.surface,in:RoundedRectangle(cornerRadius:8))
                        }.buttonStyle(.plain).accessibilityLabel(L("查看全部草稿")).accessibilityIdentifier("home.moreDrafts")
                    }
                    Spacer(minLength:0)
                }
            }
        }
    }
}
struct DraftLibrary: View {
    @ObservedObject var studio: NativeStudio
    @State private var filter = "全部"
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            HStack { Text(L("草稿箱")).font(StudioTheme.font(12,.semibold)); Spacer(); Button(L("最近删除")) { studio.sheet = "trash" }.font(StudioTheme.font(11)).foregroundStyle(.secondary) }
            HStack(spacing:18) { ForEach(["全部","编辑中","已导出"],id:\.self) { value in
                Button(L(value)) { filter = value }.font(StudioTheme.font(12)).foregroundStyle(filter == value ? .white : .gray)
            } }
            let items = studio.drafts.filter { !($0["deletedAt"] is String) && (filter == "全部" || ($0["exported"] as? Bool == true) == (filter == "已导出")) }
            if items.isEmpty { EmptyStudio(icon:"square.stack",title:"还没有草稿",message:"选取照片和视频，开始你的第一条作品。",action:"选择素材") { Task { await studio.beginCreation() } } }
            else { DraftGrid(studio:studio,items:items) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}
struct DraftGrid: View {
    @ObservedObject var studio: NativeStudio
    let items: [JSON]
    var deleted = false
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var confirming = false
    @State private var updating = false
    private var visibleIDs: Set<String> { Set(items.map { text($0["id"]) }) }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(selecting ? L("已选择 %d 项", selection.count) : L("长按草稿可多选")).font(StudioTheme.font(11)).foregroundStyle(.secondary)
                Spacer()
                if selecting {
                    Button(L(selection == visibleIDs ? "取消全选" : "全选")) { selection = selection == visibleIDs ? [] : visibleIDs }
                    if deleted { Button(L("恢复")) { Task { await update("restore") } }.disabled(selection.isEmpty) }
                    Button(L(deleted ? "永久删除" : "删除")) { confirming = true }.disabled(selection.isEmpty)
                    Button(L("取消")) { selecting = false; selection = [] }
                } else { Button(L("选择")) { selecting = true } }
            }.font(StudioTheme.font(11)).buttonStyle(.plain).disabled(updating)
            if deleted { grid }
            else { ScrollView { grid }.scrollDismissesKeyboard(.interactively) }
        }
        .confirmationDialog(L(deleted ? "永久删除这 %d 份草稿？" : "删除这 %d 份草稿？", selection.count),isPresented:$confirming,titleVisibility:.visible) {
            Button(L(deleted ? "永久删除" : "移入最近删除"),role:.destructive) { Task { await update(deleted ? "purge" : "delete") } }
            Button(L("取消"),role:.cancel) {}
        } message: { Text(L(deleted ? "草稿及其素材将从本机移除，无法恢复。" : "删除后将停止 AI 任务，作品可在最近删除中恢复。")) }
        .onChange(of:visibleIDs) { next in selection.formIntersection(next) }
    }
    private var grid: some View {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:3),alignment:.leading,spacing:18) {
                ForEach(items,id:\.selfID) { item in
                    let id = text(item["id"])
                    VStack(alignment:.leading,spacing:7) {
                            LocalCover(url:studio.file(text(item["cover"])))
                                .aspectRatio(1,contentMode:.fit).clipShape(RoundedRectangle(cornerRadius:8))
                                .overlay(alignment:.bottomLeading) {
                                    Text(timecode(number(item["duration"]))).font(StudioTheme.font(9)).padding(4)
                                        .background(.black.opacity(0.6),in:RoundedRectangle(cornerRadius:3)).padding(5)
                                }
                                .overlay(alignment:.topTrailing) {
                                    if selecting {
                                        Image(systemName:selection.contains(id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size:21)).foregroundStyle(selection.contains(id) ? .white : .white.opacity(0.8))
                                            .padding(7).background(alignment:.topTrailing) { Color.black.opacity(0.2).clipShape(Circle()).padding(3) }
                                    }
                                }
                                .overlay(RoundedRectangle(cornerRadius:8).stroke(selection.contains(id) ? Color.white : .clear,lineWidth:2))
                            Text(text(item["name"])).font(StudioTheme.font(11,.semibold)).lineLimit(1)
                            Text(L(deleted ? "已删除" : item["exported"] as? Bool == true ? "已导出" : "编辑中"))
                                .font(StudioTheme.font(9)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                        .gesture(LongPressGesture(minimumDuration:0.4).exclusively(before:TapGesture()).onEnded { gesture in
                            guard !updating else { return }
                            switch gesture {
                            case .first(_):
                                selecting = true; selection.insert(id)
                                UISelectionFeedbackGenerator().selectionChanged()
                            case .second(_): activate(item)
                            }
                        })
                        .overlay(alignment:.topTrailing) {
                            if !selecting {
                                Button { studio.sheet = "manage:"+id } label: {
                                    Image(systemName:"ellipsis").font(.system(size:13)).frame(width:32,height:32)
                                        .background(.black.opacity(0.5),in:Circle())
                                }.buttonStyle(.plain).accessibilityLabel(L("管理 ")+text(item["name"])).padding(3)
                            }
                        }
                        .accessibilityLabel(text(item["name"])+"，"+timecode(number(item["duration"])))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAddTraits(selection.contains(id) ? .isSelected : [])
                        .accessibilityAction { activate(item) }
                        .accessibilityAction(named:Text(L("多选"))) { selecting = true; selection.insert(id) }
                        .disabled(updating)
                }
            }
    }
    private func activate(_ item: JSON) {
        let id = text(item["id"])
        if selecting {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if deleted { studio.sheet = "manage:"+id }
        else { Task { await studio.open(id) } }
    }
    private func update(_ action: String) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        if await studio.manageDrafts(selection,action:action) { selection = []; selecting = false }
    }
}
struct TaskLibrary: View {
    @ObservedObject var studio: NativeStudio
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var confirming = false
    @State private var updating = false

    private var tasks: [TaskEntry] {
        var seen: Set<String> = []
        var entries: [TaskEntry] = []
        for item in jsonItems(studio.state["editJobs"]) {
            let draftID = text(item["draftId"])
            guard !draftID.isEmpty,seen.insert(draftID).inserted else { continue }
            entries.append(TaskEntry(kind:"edit",targetID:draftID,item:item))
        }
        for item in jsonItems(studio.state["referenceJobs"]) {
            let id = text(item["id"])
            guard !id.isEmpty else { continue }
            let draftID = text(item["draftId"])
            if !draftID.isEmpty && !seen.insert(draftID).inserted { continue }
            entries.append(TaskEntry(kind:"reference",targetID:id,item:item))
        }
        return entries
    }
    private var visibleIDs: Set<String> { Set(tasks.map(\.id)) }
    private var selectedTasks: [TaskEntry] { tasks.filter { selection.contains($0.id) } }
    private var confirmationMessage: String {
        let includesEdit = selectedTasks.contains { $0.kind == "edit" }
        let includesReference = selectedTasks.contains { $0.kind == "reference" }
        if includesEdit && includesReference { return "作品的 AI 任务将停止，作品可在最近删除中恢复。参考视频任务记录将被删除。" }
        return includesEdit ? "作品的 AI 任务将停止，作品可在最近删除中恢复。" : "所选参考视频任务记录将被删除。"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            Text(L("剪辑中")).font(StudioTheme.font(12,.semibold))
            if tasks.isEmpty {
                EmptyStudio(icon:"circle.dotted",title:"所有任务已完成",message:"AI 剪辑和参考视频解析会在这里显示。",action:"开始创作") { studio.tab = "创作" }
            } else {
                HStack {
                    Text(selecting ? L("已选择 %d 项", selection.count) : L("长按任务可多选")).foregroundStyle(.secondary)
                    Spacer()
                    if selecting {
                        Button(L(selection == visibleIDs ? "取消全选" : "全选")) { selection = selection == visibleIDs ? [] : visibleIDs }
                        Button(L("删除")) { confirming = true }.disabled(selection.isEmpty)
                        Button(L("取消")) { selecting = false; selection = [] }
                    } else { Button(L("选择")) { selecting = true } }
                }.font(StudioTheme.font(11)).buttonStyle(.plain).disabled(updating)
                ScrollView {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:3),alignment:.leading,spacing:18) {
                        ForEach(tasks) { entry in
                            let item = entry.item
                            VStack(alignment:.leading,spacing:7) {
                                LocalCover(url:studio.file(text(item["cover"])))
                                    .aspectRatio(1,contentMode:.fit).clipShape(RoundedRectangle(cornerRadius:8))
                                    .overlay(alignment:.topTrailing) {
                                        if selecting {
                                            Image(systemName:selection.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size:21)).foregroundStyle(.white).padding(7)
                                        }
                                    }
                                    .overlay(RoundedRectangle(cornerRadius:8).stroke(selection.contains(entry.id) ? Color.white : .clear,lineWidth:2))
                                Text(text(item["name"]).nilIfEmpty ?? L("参考视频")).font(StudioTheme.font(11,.semibold)).lineLimit(1)
                                Text(L(text(item["progress"]).nilIfEmpty ?? taskLabel(text(item["status"])))).font(StudioTheme.font(9)).foregroundStyle(.secondary).lineLimit(2)
                            }.contentShape(Rectangle())
                                .gesture(LongPressGesture(minimumDuration:0.4).exclusively(before:TapGesture()).onEnded { gesture in
                                    guard !updating else { return }
                                    switch gesture {
                                    case .first(_): selecting = true; selection.insert(entry.id); UISelectionFeedbackGenerator().selectionChanged()
                                    case .second(_): activate(entry)
                                    }
                                })
                                .accessibilityLabel(text(item["name"])+"，"+taskLabel(text(item["status"])))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAddTraits(selection.contains(entry.id) ? .isSelected : [])
                                .accessibilityAction { activate(entry) }
                                .accessibilityAction(named:Text(L("多选"))) { selecting = true; selection.insert(entry.id) }
                        }
                    }
                }.scrollDismissesKeyboard(.interactively)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .confirmationDialog(L("删除所选任务？"),isPresented:$confirming,titleVisibility:.visible) {
                Button(L("删除"),role:.destructive) { Task { await deleteSelected() } }
                Button(L("取消"),role:.cancel) {}
            } message: { Text(L(confirmationMessage)) }
            .onChange(of:visibleIDs) { selection.formIntersection($0) }
    }
    private func activate(_ entry: TaskEntry) {
        if selecting {
            if selection.contains(entry.id) { selection.remove(entry.id) } else { selection.insert(entry.id) }
        } else if entry.kind == "edit" { Task { await studio.open(entry.targetID) } }
        else if !text(entry.item["draftId"]).isEmpty { Task { await studio.open(text(entry.item["draftId"])) } }
        else if text(entry.item["status"]) == "failed" { studio.referenceInput = text(entry.item["retryInput"]); studio.sheet = "reference" }
    }
    private func deleteSelected() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        let targets: [JSON] = selectedTasks.map { ["kind":$0.kind,"id":$0.targetID] }
        if await studio.request("task/batch",["action":"delete","targets":targets]) != nil {
            selection = []; selecting = false
        }
    }
    private struct TaskEntry: Identifiable {
        let kind: String
        let targetID: String
        let item: JSON
        var id: String { kind+":"+targetID }
    }
}
struct TemplateLibrary: View {
    @ObservedObject var studio: NativeStudio
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            HStack { Text(L("我的模板")).font(StudioTheme.font(28,.semibold)); Spacer(); StudioIcon(name:"plus",label:"导入参考视频") { studio.sheet = "reference" } }
            if studio.templates.isEmpty { EmptyStudio(icon:"rectangle.on.rectangle",title:"留下你的创作方式",message:"导入参考视频，或把完成的作品存为模板。",action:"导入参考视频") { studio.sheet = "reference" } }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:20) {
                ForEach(studio.templates,id:\.selfID) { item in
                    Button {
                        Task {
                            guard await studio.request("template/select",["id":text(item["id"])]) != nil else { return }
                            studio.selectedID = studio.shots.first.map { text($0["id"]) } ?? ""
                            studio.path = ["editor"]
                        }
                    } label: {
                        VStack(alignment:.leading,spacing:8) {
                            LocalCover(url:studio.file(text(item["cover"]))).frame(height:210).clipShape(RoundedRectangle(cornerRadius:10))
                            Text(text(item["name"])).font(StudioTheme.font(12,.semibold)).lineLimit(1)
                            Text("\(Int(number(item["slots"]))) 个素材 · \(timecode(number(item["duration"])))").font(StudioTheme.font(10)).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}
struct EmptyStudio: View {
    let icon: String
    let title: String
    let message: String
    let action: String
    var perform: () -> Void
    var body: some View {
        VStack(spacing:16) {
            Image(systemName:icon).font(.system(size:38,weight:.ultraLight)).foregroundStyle(.white.opacity(0.35))
            Text(L(title)).font(StudioTheme.font(17,.semibold))
            Text(L(message)).font(StudioTheme.font(12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            StudioButton(title:action,primary:true,action:perform).frame(maxWidth:220).padding(.top,6)
        }.frame(maxWidth:.infinity).padding(.vertical,72)
    }
}
extension Dictionary where Key == String, Value == Any { var selfID: String { text(self["id"]) } }
func timecode(_ seconds: Double) -> String {
    let value = Int(max(0,seconds.isFinite ? seconds : 0))
    return String(format:"%02d:%02d",value/60,value%60)
}
func taskLabel(_ status: String) -> String {
    L(["queued":"等待剪辑","running":"正在理解指令","preview":"正在合成试剪","question":"等待你选择","ready":"试剪完成，待预览","failed":"处理失败","done":"已完成"][status] ?? status)
}

struct TimelineScrubber: UIViewRepresentable {
    @Binding var value: Double
    let duration: Double
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        let thumb = UIGraphicsImageRenderer(size:CGSize(width:10,height:10)).image { context in
            UIColor(white:0.85,alpha:1).setFill(); context.cgContext.fillEllipse(in:CGRect(x:0,y:0,width:10,height:10))
        }
        slider.setThumbImage(thumb,for:.normal)
        slider.setThumbImage(thumb,for:.highlighted)
        slider.minimumTrackTintColor = UIColor(white:0.65,alpha:1)
        slider.maximumTrackTintColor = UIColor(white:0.25,alpha:1)
        slider.addTarget(context.coordinator,action:#selector(Coordinator.changed(_:)),for:.valueChanged)
        slider.accessibilityLabel = L("播放位置")
        return slider
    }
    func updateUIView(_ slider: UISlider,context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = 0; slider.maximumValue = Float(max(0.2,duration))
        if !slider.isTracking { slider.value = Float(value) }
    }
    class Coordinator: NSObject {
        var parent: TimelineScrubber
        init(_ parent: TimelineScrubber) { self.parent = parent }
        @objc func changed(_ slider: UISlider) { parent.value = Double(slider.value) }
    }
}

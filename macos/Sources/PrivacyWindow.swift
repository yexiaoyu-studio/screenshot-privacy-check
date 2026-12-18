import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension Risk {
    var tint: Color {
        switch self {
        case .high: .red
        case .medium: .orange
        case .low: .teal
        }
    }
}

private struct FindingOutline: View {
    let risk: Risk
    var body: some View {
        let width: CGFloat = risk == .low ? 1 : 2
        Rectangle()
            .strokeBorder(risk.tint, lineWidth: width)
            .background(Color.clear)
            .contentShape(Rectangle())
    }
}

struct PrivacyWindow: View {
    @ObservedObject var model: ReviewModel
    @State private var dropActive = false
    @State private var start: CGPoint?
    @State private var selection: CGRect?
    @State private var draft = ""
    private let border = Color(nsColor: .separatorColor).opacity(0.55)

    var body: some View {
        VStack(spacing:0) {
            header
            Divider()
            preferences
            Divider()
            GeometryReader { bounds in
                let sidebar = min(370, max(290, bounds.size.width*0.34))
                HStack(spacing:0) {
                    canvas.padding(16).frame(maxWidth:.infinity,maxHeight:.infinity)
                    Divider()
                    resultSidebar.frame(width:sidebar)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth:940,minHeight:560)
        .background(Color(nsColor:.windowBackgroundColor))
        .background(PasteShortcutBridge { model.pasteFromUserClipboard() }.frame(width:0,height:0))
        .onChange(of:model.words) { current in
            if current != draft { draft = current }
        }
        .onAppear { draft = model.words }
    }
    private var header: some View {
        HStack(spacing:9) {
            HStack(spacing:9) {
                Image(systemName:"viewfinder.rectangular").font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor)
                Text("发截图前").font(.system(size:19,weight:.semibold))
                Text("Mac Beta 0.2.2").font(.system(size:9,weight:.semibold,design:.monospaced))
                    .padding(.horizontal,6).padding(.vertical,4)
                    .background(Color.accentColor.opacity(0.12),in:Capsule()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }.padding(.trailing,5)
            Spacer(minLength:3)
            Button { model.selectFile(); draft = model.words } label: { Label("打开图片",systemImage:"folder") }
                .keyboardShortcut("o",modifiers:.command)
            Button { model.pasteFromUserClipboard() } label: { Label("粘贴截图",systemImage:"clipboard") }
                .help("从剪贴板导入一张图（⌘V）")
            Button("虚构示例") { model.demo(); draft = model.words }
            Button("重新识别") { applyDraft(); model.scanOriginal() }.disabled(model.image == nil)
            Button("清空") { model.clear(); draft = "" }.disabled(model.image == nil && model.error == nil)
            Button("预检遮挡") { applyDraft(); model.preview() }.disabled(model.masks.isEmpty)
            Button("导出并复查") { model.selectExport() }
                .buttonStyle(.borderedProminent).disabled(!model.mayExport)
                .keyboardShortcut("e",modifiers:.command)
        }
        .buttonStyle(.bordered).controlSize(.regular)
        .padding(.horizontal,19).padding(.vertical,13)
        .disabled(model.busy != nil)
    }
    private var preferences: some View {
        HStack(spacing:14) {
            HStack(spacing:9) {
                Text("分享场景").foregroundStyle(.secondary)
                Picker("分享场景",selection:$model.audience) {
                    ForEach(Audience.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .onChange(of:model.audience) { _ in applyDraft(); model.scanOriginal() }
            }
            Divider().frame(height:20)
            HStack(spacing:8) {
                Text("自定义词").foregroundStyle(.secondary)
                TextField("例如客户名、项目代号（用逗号分隔）",text:$draft)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of:draft) { d in
                        guard d != model.words else {return}
                        model.words = d; model.markChanged()
                    }
                    .onSubmit { applyDraft(); model.scanOriginal() }
            }
            Spacer(minLength:8)
            Toggle("聊天核对",isOn:$model.manualChat)
                .toggleStyle(.switch).controlSize(.mini)
                .disabled(model.image == nil)
                .help("未识别出聊天时，显示人工核对提示")
            Toggle("手动画框",isOn:$model.drawing)
                .toggleStyle(.switch).controlSize(.mini)
                .disabled(model.image == nil)
                .help("打开后，在图片上拖出实黑遮挡。")
        }
        .font(.callout).padding(.horizontal,19).padding(.vertical,10)
        .disabled(model.busy != nil)
    }
    private func applyDraft() {
        if draft != model.words { model.words = draft; model.markChanged() }
    }
    private var canvas: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                RoundedRectangle(cornerRadius:10).fill(Color(nsColor:.controlBackgroundColor))
                RoundedRectangle(cornerRadius:10).strokeBorder(dropActive ? Color.accentColor : border,
                                                                  style:StrokeStyle(lineWidth:dropActive ? 2 : 1,dash:dropActive ? [5,4] : []))
                if let source = model.image {
                    let rect = fit(size, width:source.width,height:source.height,padding:12)
                    Image(decorative:source.cg,scale:1,orientation:.up)
                        .resizable().interpolation(.high)
                        .frame(width:rect.width,height:rect.height)
                        .position(x:rect.midX,y:rect.midY)
                        .accessibilityLabel("待检查图片")
                    ForEach(model.review?.findings ?? []) { hit in
                        if !model.selected(hit) {
                            ForEach(hit.boxes.indices, id: \.self) { index in
                                let box = display(hit.boxes[index], in:rect)
                                Button { model.toggle(hit) } label: {
                                    FindingOutline(risk: hit.risk)
                                }
                                .buttonStyle(.plain).frame(width:box.width,height:box.height)
                                .position(x:box.midX,y:box.midY)
                                .help(hit.risk.label + "：" + hit.kind)
                                .disabled(model.busy != nil)
                            }
                        }
                    }
                    ForEach(model.quoteChecks.indices,id:\.self) { index in
                        let area=display(model.quoteChecks[index],in:rect)
                        Rectangle().stroke(Color.orange,style:StrokeStyle(lineWidth:2,dash:[5,3]))
                            .frame(width:area.width,height:area.height)
                            .position(x:area.midX,y:area.midY).allowsHitTesting(false)
                    }
                    ForEach(model.masks) { mark in
                        ForEach(mark.boxes.indices, id: \.self) { index in
                            let box = display(mark.boxes[index],in:rect)
                            Rectangle().fill(.black).frame(width:box.width,height:box.height)
                                .position(x:box.midX,y:box.midY)
                                .onTapGesture { model.remove(mark) }
                        }
                    }
                    if model.drawing {
                        Rectangle().fill(Color.clear).contentShape(Rectangle())
                            .frame(width:rect.width,height:rect.height)
                            .gesture(DragGesture(minimumDistance:3)
                                .onChanged { event in
                                    let a = event.startLocation
                                    let b = event.location
                                    start = a
                                    selection = normalized(a,b, size:rect.size)
                                }
                                .onEnded { event in
                                    if let a = start { model.addManual(normalized(a,event.location,size:rect.size)) }
                                    start = nil; selection = nil
                                })
                            .position(x:rect.midX,y:rect.midY)
                    }
                    if let selection {
                        let box = display(selection,in:rect)
                        Rectangle().fill(.black.opacity(0.7)).frame(width:box.width,height:box.height)
                            .position(x:box.midX,y:box.midY).allowsHitTesting(false)
                    }
                } else {
                    VStack(spacing:12) {
                        Image(systemName:"viewfinder").font(.system(size:35,weight:.ultraLight)).foregroundStyle(.secondary)
                        Text(dropActive ? "松开以检查截图" : "把截图拖到这里").font(.headline)
                        Text("也可以打开本机图片，或按 ⌘V 粘贴截图").font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button("打开图片") { model.selectFile(); draft = model.words }
                            Button("粘贴截图") { model.pasteFromUserClipboard() }
                        }.disabled(model.busy != nil)
                    }.padding(18)
                }
            }
            .contentShape(Rectangle())
            .onDrop(of:[UTType.fileURL.identifier],isTargeted:$dropActive) { providers in
                guard model.busy == nil, providers.count == 1, let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass:NSURL.self) { url, _ in
                    guard let url = url as? NSURL else { return }
                    Task { @MainActor in model.openImageKeepingWords(url as URL); draft = model.words }
                }
                return true
            }
        }
    }
    private func normalized(_ a:CGPoint,_ b:CGPoint,size:CGSize) -> CGRect {
        let w=max(1,size.width), h=max(1,size.height)
        let left=min(a.x,b.x)/w, right=max(a.x,b.x)/w
        let top=min(a.y,b.y)/h, bottom=max(a.y,b.y)/h
        return CGRect(x:left,y:top,width:right-left,height:bottom-top).intersection(unit)
    }
    private func fit(_ size: CGSize, width: Int, height: Int, padding: CGFloat) -> CGRect {
        let w=CGFloat(width), h=CGFloat(height)
        let scale=min(max(1,size.width-padding*2)/w,max(1,size.height-padding*2)/h)
        return CGRect(x:(size.width-w*scale)/2, y:(size.height-h*scale)/2, width:w*scale, height:h*scale)
    }
    private func display(_ r:CGRect, in rect:CGRect) -> CGRect {
        CGRect(x:rect.minX+r.minX*rect.width,y:rect.minY+r.minY*rect.height,width:r.width*rect.width,height:r.height*rect.height)
    }
    private var resultSidebar: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(model.basis.rawValue).font(.headline)
                Spacer()
                if let review = model.review, model.error == nil, model.busy == nil {
                    Text("必须 \(review.high)   建议 \(review.medium)   可留 \(review.low)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if let hit=model.groupHeader {
                Button(model.selected(hit) ? "取消标题遮挡" : "遮挡"+hit.kind) {
                    model.toggle(hit)
                }.buttonStyle(.borderedProminent).disabled(model.busy != nil)
            } else if model.needsGroupHeader {
                HStack {
                    Label("群名未能定位",systemImage:"exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(.orange)
                    Spacer()
                    Button(model.drawing ? "结束画框" : "手动画框补遮") { model.drawing.toggle() }
                        .disabled(model.busy != nil)
                }
            }
            if let notice = model.clipboardNotice {
                HStack(alignment:.top,spacing:8) {
                    Image(systemName:"clipboard").foregroundStyle(Color.orange)
                    Text(notice).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:3)
                    Button { model.dismissClipboardNotice() } label: {
                        Image(systemName:"xmark").font(.caption)
                    }.buttonStyle(.plain).accessibilityLabel("关闭剪贴板提示")
                }
                .padding(11).background(Color.orange.opacity(0.12),in:RoundedRectangle(cornerRadius:8))
            }
            resultCard
            if model.manualChat && model.groupNotice == nil {
                Text("请核对群名、头像、小字署名、括号昵称和引用。开启「手动画框」逐处补遮，再预检。")
                    .font(.callout).fixedSize(horizontal:false,vertical:true).padding(8)
                    .background(Color.orange.opacity(0.15),in:RoundedRectangle(cornerRadius:7))
            }
            if !model.quoteChecks.isEmpty {
                VStack(alignment:.leading,spacing:4) {
                    Text("引用署名边界不清").font(.headline)
                    Text("橙色虚线仅作提示。请在竖线后手动遮住署名，保留引文。")
                        .font(.caption).fixedSize(horizontal:false,vertical:true)
                    Button(model.drawing ? "结束画框" : "补画引用署名") { model.drawing.toggle() }
                        .disabled(model.busy != nil)
                }.padding(8).background(Color.orange.opacity(0.15),in:RoundedRectangle(cornerRadius:7))
            }
            if let note=model.groupNotice {
                VStack(alignment:.leading,spacing:6) {
                    Text(note).font(.caption).fixedSize(horizontal:false,vertical:true)
                    if !model.sideAreas.isEmpty {
                        Button(model.sideAreas.count == 2 ? "一键遮挡两侧身份区" : "遮挡已定位的侧栏") {
                            model.maskSideAreas()
                        }.disabled(model.busy != nil || model.sideAreas.allSatisfy { model.selected($0) })
                    }
                }.padding(9).background(Color.orange.opacity(0.10),in:RoundedRectangle(cornerRadius:7))
            }
            if let filename = model.exportLabel {
                VStack(alignment:.leading,spacing:3) {
                    Label("已导出 \(filename)",systemImage:"square.and.arrow.down").font(.caption.weight(.semibold)).lineLimit(1)
                    Text("修改选区后要另存新副本；旧文件不会更新。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let review = model.review, model.busy == nil, model.error == nil,
               !review.findings.isEmpty || !model.masks.isEmpty {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        ForEach(review.findings) { hit in resultRow(hit) }
                        let loose = model.masks.filter { mark in !review.findings.contains { $0.id == mark.hitID } }
                        if !loose.isEmpty {
                            Text("已用遮挡区").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top,14).padding(.bottom,7)
                            ForEach(Array(loose.enumerated()),id:\.element.id) { item in
                                HStack {
                                    Image(systemName:"square.fill")
                                    Text("选区 \(item.offset+1)")
                                    Spacer()
                                    Button("取消") {model.remove(item.element)}.font(.caption)
                                }.font(.callout).padding(.vertical,5)
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            } else {
                Spacer()
            }
            if model.image != nil {
                Divider()
                HStack(spacing:8) {
                    Button("遮挡必须项") { model.maskHitLevels { $0 == .high } }.disabled((model.review?.high ?? 0) == 0)
                    Button("全部遮挡") { model.maskHitLevels { _ in true } }.disabled(model.review?.findings.isEmpty ?? true)
                    Spacer(minLength:4)
                    Button("取消全部") { model.clearMasks() }.disabled(model.masks.isEmpty)
                }
                .font(.caption).controlSize(.small).disabled(model.busy != nil)
            }
        }
        .padding(15).frame(maxHeight:.infinity)
    }
    private var resultCard: some View {
        let card=model.card
        let tint: Color = switch card.tone {
            case .pass: .green
            case .caution: .orange
            case .danger: .red
            case .idle: .secondary
            case .progress: .accentColor
        }
        return HStack(alignment:.top,spacing:10) {
            if card.tone == .progress {
                ProgressView().scaleEffect(0.65).frame(width:18,height:18)
            } else {
                Image(systemName:card.icon).foregroundStyle(tint).frame(width:18)
                    .accessibilityHidden(true)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(card.title).font(.system(size:14,weight:.semibold)).fixedSize(horizontal:false,vertical:true)
                Text(card.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
        }
        .padding(13).frame(maxWidth:.infinity,alignment:.leading)
        .background(tint.opacity(0.11),in:RoundedRectangle(cornerRadius:9))
    }
    private func resultRow(_ hit: Finding) -> some View {
        let masked = model.selected(hit)
        return VStack(alignment:.leading,spacing:0) {
            Button {
                model.toggle(hit)
            } label: {
                HStack(alignment:.top,spacing:9) {
                    Image(systemName: masked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(masked ? Color.accentColor : .secondary).padding(.top,1)
                    VStack(alignment:.leading,spacing:5) {
                        HStack(spacing:7) {
                            Text(masked ? "已选遮挡" : hit.risk.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(masked ? Color.secondary : hit.risk.tint)
                            Text(hit.kind).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }
                        if !masked { Text(hit.text).font(.callout.monospaced()).lineLimit(2) }
                        Text(hit.reason).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:4)
                }.padding(.vertical,10).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(masked ? "已选遮挡的\(hit.kind)" : "\(hit.risk.label)：\(hit.kind)")
            .accessibilityHint("点按切换遮挡")
            Divider()
        }
    }
    private var footer: some View {
        HStack(spacing:7) {
            Image(systemName:"lock").foregroundStyle(.secondary)
            Text("本地 OCR · 不上传、不留历史")
            Spacer()
            if let src = model.image {
                Text("\(model.label) · \(src.width) × \(src.height) · 遮挡 \(model.masks.count) 处")
                    .lineLimit(1)
            }
        }.font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal,19).padding(.vertical,9)
    }
}
enum ClipboardImage {
    case bytes(Data), file(URL), empty, multiple, invalidFile

    @MainActor static func from(_ board: NSPasteboard) -> ClipboardImage {
        // Read the injected board only when the user invokes the command. No observation,
        // polling, automatic import on launch, or change to the system pasteboard.
        if let files = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],
           let file = files.first {
            guard files.count == 1 else { return .multiple }
            guard file.isFileURL, UTType(filenameExtension:file.pathExtension)?.conforms(to:.image) == true else {
                return .invalidFile
            }
            return .file(file)
        }
        // Prefer lossless image data. Do not interpret copied text or web links as file paths.
        let formats: [NSPasteboard.PasteboardType] = [.png,.tiff,
            .init("public.jpeg"),.init("public.heic"),.init("public.heif"),
            .init("org.webmproject.webp"),.init("com.compuserve.gif"),.init("com.microsoft.bmp")]
        for format in formats {
            if let data = board.data(forType:format), !data.isEmpty { return .bytes(data) }
        }
        return .empty
    }
}

struct PasteShortcutBridge: NSViewRepresentable {
    let invoke: () -> Void
    func makeNSView(context: Context) -> Filter { Filter(invoke:invoke) }
    func updateNSView(_ nsView: Filter, context: Context) { nsView.invoke = invoke }

    final class Filter: NSView {
        var invoke: () -> Void
        private var monitor: Any?
        init(invoke: @escaping ()->Void) {
            self.invoke = invoke
            super.init(frame:.zero)
        }
        @available(*,unavailable)
        required init?(coder:NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow:NSWindow?) {
            super.viewWillMove(toWindow:newWindow)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor=nil }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
                    guard let self, let window = self.window,
                          Self.shouldImport(key:event.charactersIgnoringModifiers,
                                            flags:event.modifierFlags,
                                            inMainWindow:event.window === window,
                                            modal:NSApp.modalWindow != nil || window.attachedSheet != nil,
                                            responder:window.firstResponder) else { return event }
                    self.invoke()
                    return nil
                }
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        static func shouldImport(key:String?,flags:NSEvent.ModifierFlags,inMainWindow:Bool,modal:Bool,responder:NSResponder?) -> Bool {
            let shortcuts = flags.intersection([.command,.option,.shift,.control,.function])
            return inMainWindow && !modal && key?.lowercased() == "v" && shortcuts == .command
                && !(responder is NSText) && !(responder is NSTextField)
        }
    }
}

@main struct Launch {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--self-test") {
            do { try Verify.core() } catch {
                fputs("SELFTEST FAIL: \(error.localizedDescription)\n",stderr); exit(1)
            }
        } else if CommandLine.arguments.contains("--ui-test") {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do { try await Verify.ui() } catch {
                    fputs("UITEST FAIL: \(error.localizedDescription)\n",stderr); exit(1)
                }
                exit(0)
            }
            app.run()
        } else {
            PrivacyGUI.main()
        }
    }
}
struct PrivacyGUI: App {
    @StateObject private var model = ReviewModel()
    var body: some Scene {
        WindowGroup("发截图前 · Mac Beta 0.2.2") { PrivacyWindow(model:model) }
            .defaultSize(width:1070,height:685)
    }
}


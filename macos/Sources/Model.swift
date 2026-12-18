import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct Mark: Identifiable, Equatable {
    var id = UUID()
    var tails: [CGRect] = []
    var boxes: [CGRect] { [rect] + tails }
    var rect: CGRect
    var hitID: UUID?
}
enum Basis: String, Equatable {
    case original = "原图检查", preview = "遮挡预检", exported = "副本复查"
    var finished: String {
        switch self { case .original: "检查完成"; case .preview: "预检完成"; case .exported: "复查完成" }
    }
}
struct SidebarCard: Equatable {
    enum Tone { case idle, pass, caution, danger, progress }
    let title: String
    let detail: String
    let tone: Tone
    let icon: String
}
@MainActor final class ReviewModel: ObservableObject {
    @Published private(set) var image: PixelImage?
    @Published private(set) var review: Review?
    @Published private(set) var basis: Basis = .original
    @Published private(set) var masks: [Mark] = []
    @Published private(set) var busy: String?
    @Published private(set) var error: String?
    @Published private(set) var clipboardNotice: String?
    @Published private(set) var stale = false
    @Published private(set) var dirty = false
    @Published private(set) var label = ""
    @Published private(set) var exportLabel: String?
    @Published var audience: Audience = .everyone
    @Published var words = ""
    @Published var drawing = false
    private var task: Task<Void,Never>?
    private var generation = UUID()
    @Published var manualChat = false
    @Published private(set) var quoteChecks = [CGRect]()
    @Published private(set) var groupNotice: String?
    @Published private(set) var groupHeader: Finding?
    var needsGroupHeader: Bool {
        groupHeader == nil && (manualChat || groupNotice != nil) && image != nil
    }
    @Published private(set) var sideAreas = [Finding]()
    private func rememberLayout(_ scan:Review) {
        quoteChecks=scan.quoteChecks
        groupHeader = scan.findings.first { $0.kind=="群标题整行" || $0.kind=="群聊标题" || $0.kind=="聊天联系人／备注名" }
        sideAreas = scan.findings.filter { ["会话列表区","群成员区"].contains($0.kind) }
        guard scan.groupLayout else { groupNotice=nil; return }
        if groupHeader?.kind=="聊天联系人／备注名" {
            groupNotice="请核对备注、左侧会话列表、双方头像和正文中的身份线索。"
            return
        }
        if scan.findings.contains(where:{$0.kind=="聊天头像"}) {
            groupNotice="请逐行核对灰色署名、头像、昵称和引用。仅向获授权者分享。"
            return
        }
        let left = sideAreas.contains { $0.kind == "会话列表区" }
        let right = sideAreas.contains { $0.kind == "群成员区" }
        let status = (left ? "左栏有选区" : "未划出左侧会话区") + "，" + (right ? "右栏有选区" : "未划出右侧成员区")
        groupNotice = status + "。请核对头像、群名、发言人、引用和预览中的重复姓名，必要时手动画框。正文需另审，仅向获授权者分享。"
    }
    func maskSideAreas() {
        guard busy == nil else { return }
        for area in sideAreas where !selected(area) { toggle(area) }
    }
    private var originalLinks = [Finding]()
    private var sourceURL: URL?

    var card: SidebarCard {
        if let busy { return SidebarCard(title:"正在检查…", detail:busy, tone:.progress, icon:"hourglass") }
        if let error { return SidebarCard(title:"这次没有完成检查", detail:error, tone:.danger, icon:"exclamationmark.octagon") }
        guard image != nil else { return SidebarCard(title:"尚未开始检查", detail:"拖入一张截图、点「打开图片」，或用虚构示例体验。", tone:.idle, icon:"photo.badge.plus") }
        if dirty { return SidebarCard(title:"需要重新检查", detail:"敏感词已修改。按回车或点「重新识别」。", tone:.caution, icon:"arrow.clockwise") }
        if stale { return SidebarCard(title:"遮挡选区已更新", detail:"预检会重新识别遮挡后的像素，不写文件。", tone:.idle, icon:"square.dashed") }
        guard let review else { return SidebarCard(title:"等待检查", detail:"点「重新识别」开始。", tone:.idle, icon:"magnifyingglass") }
        if basis != .original && originalLinks.contains(where: { $0.partiallyCovered(by:masks.flatMap(\.boxes)) }) {
            return SidebarCard(title:"网址可能只遮住了一部分",detail:"请核对每行尾部。没有格式的残片可能无法再次识别。",tone:.caution,icon:"eye")
        }
        if manualChat || groupNotice != nil || review.groupLayout || !quoteChecks.isEmpty {
            return SidebarCard(title:basis.finished+"，请核对群聊身份信息",detail:"必须遮挡 \(review.high) 项 · 建议遮挡 \(review.medium) 项。区域建议不代表逐名识别。", tone:review.high>0 ? .danger : .caution, icon:"eye")
        }
        if review.checkHeader && review.high == 0 {
            return SidebarCard(title:"请人工核对聊天顶栏",detail:"识别到对话布局，未能确认联系人或备注名是否已遮全。",tone:.caution,icon:"eye")
        }
        if review.lines == 0 {
            return SidebarCard(title:basis.finished+"，未识别到文字", detail:"不代表图片安全。请人工核对小字、头像、二维码和遮挡边缘。", tone:.caution, icon:"text.viewfinder")
        }
        if review.high > 0 {
            let t = basis == .original ? "有 \(review.high) 项必须遮挡" : "还剩 \(review.high) 项必须遮挡"
            return SidebarCard(title:t, detail:"建议补遮后再分享，并核对聊天顶栏。", tone:.danger, icon:"exclamationmark.shield")
        }
        if review.medium > 0 {
            return SidebarCard(title:"有 \(review.medium) 项建议遮挡", detail:"请核对这些信息是否需要给接收人看。", tone:.caution, icon:"exclamationmark.triangle")
        }
        let t = basis == .original ? "检查完成，未发现明显隐私风险" : basis.finished+"，未发现明显残留风险"
        if basis != .original {
            return SidebarCard(title:t, detail:"残片可能无法识别。请逐行核对网址尾部、昵称和客户标题。", tone:.caution, icon:"eye")
        }
        let detail = review.low > 0 ? "下方仅有可保留项。仍请按实际分享对象人工核对。" : "请核对聊天顶栏、网址和客户标题，必要时添加自定义词。"
        return SidebarCard(title:t, detail:detail, tone:.pass, icon:"checkmark.circle")
    }
    var mayExport: Bool { !masks.isEmpty && !dirty && busy == nil && error == nil }
    func clear() {
        task?.cancel(); generation = UUID()
        manualChat=false; quoteChecks=[]; groupHeader=nil; groupNotice=nil; sideAreas=[]
        originalLinks = []
        image = nil; review = nil; sourceURL = nil; exportLabel = nil
        label = ""; words = ""; masks = []; error = nil; busy = nil; clipboardNotice = nil
        dirty = false; stale = false; drawing = false; basis = .original
    }
    func open(_ url: URL) {
        clear()
        startInitial("正在打开并识别本机图片。", url.lastPathComponent, url: url) { try Pixels.read(url) }
    }
    func openImageKeepingWords(_ url: URL) {
        let keep = words
        clear()
        words = keep
        startInitial("正在打开并识别本机图片。", url.lastPathComponent, url: url) { try Pixels.read(url) }
    }
    func pasteFromUserClipboard() {
        guard busy == nil else { return }
        paste(from:.general)
    }
    // Injectable board for isolated UI tests. The app never writes to .general.
    func paste(from board:NSPasteboard) {
        guard busy == nil else { return }
        switch ClipboardImage.from(board) {
        case .bytes(let data):
            let keep = words
            clear()
            words = keep
            startInitial("正在本地识别剪贴板图片。","剪贴板图片",url:nil) { try Pixels.read(data) }
        case .file(let url):
            openImageKeepingWords(url)
        case .empty:
            clipboardNotice = "剪贴板里没有可用的图片。请复制一张截图后再粘贴。"
        case .multiple:
            clipboardNotice = "一次只检查一张图。请选择一张图片再复制。"
        case .invalidFile:
            clipboardNotice = "剪贴板里的文件不是可用的图片。请复制一张截图或图片文件。"
        }
    }
    func dismissClipboardNotice() { clipboardNotice = nil }
    func demo() {
        clear()
        words = Fixtures.words.joined(separator: ", ")
        startInitial("正在识别内置虚构示例。", "虚构示例", url: nil) { try Fixtures.fake() }
    }
    private func startInitial(_ message: String, _ name: String, url: URL?, make: @escaping @Sendable () throws -> PixelImage) {
        let config = audience; let keys = Detector.keywords(words)
        let ticket = UUID(); generation = ticket; busy = message
        task = Task { [weak self] in
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    let data = try make()
                    return (data,try Detector.review(data,audience:config,words:keys))
                }.value
                guard let self, self.generation == ticket else { return }
                self.rememberLayout(result.1)
                self.originalLinks = result.1.findings.filter { $0.kind == "网址" }
                self.image = result.0; self.review = result.1; self.label = name; self.sourceURL = url
                self.busy = nil
            } catch {
                guard let self, self.generation == ticket else { return }
                self.error = error.localizedDescription; self.busy = nil
            }
        }
    }
    func markChanged() {
        guard image != nil, busy == nil else { return }
        dirty = true
    }
    func scanOriginal() {
        guard let image, busy == nil else { return }
        clipboardNotice = nil
        process(image, covers: [], save: nil, phase: .original)
    }
    func preview() {
        guard let image, !masks.isEmpty, busy == nil else { return }
        process(image, covers: masks.flatMap(\.boxes), save: nil, phase: .preview)
    }
    func export(_ url: URL) {
        guard let image, mayExport else { return }
        if let sourceURL, sourceURL.resolvingSymlinksInPath().standardizedFileURL == url.resolvingSymlinksInPath().standardizedFileURL {
            error = "不能覆盖原图。请选择新的文件名。"
            return
        }
        process(image, covers: masks.flatMap(\.boxes), save: url, phase: .exported)
    }
    private func process(_ image: PixelImage, covers: [CGRect], save: URL?, phase: Basis) {
        let audience = audience, keys = Detector.keywords(words)
        let ticket = UUID(); generation = ticket
        busy = switch phase {
        case .original: "正在本地识别原图。"
        case .preview: "正在识别遮挡后的像素，不写入文件。"
        case .exported: "正在生成 PNG、重新读取并复查副本。"
        }
        error = nil
        if phase == .exported { exportLabel = nil }
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (Review?,Bool,String?) in
                var wrote = false
                do {
                    let workImage: PixelImage
                    if let save {
                        try Pixels.write(Pixels.render(image,covers:covers), at:save)
                        wrote = true
                        workImage = try Pixels.read(save)
                    } else {
                        workImage = covers.isEmpty ? image : try Pixels.render(image,covers:covers)
                    }
                    return (try Detector.review(workImage,audience:audience,words:keys),wrote,nil)
                } catch {
                    return (nil,wrote,error.localizedDescription)
                }
            }.value
            guard let self, self.generation == ticket else { return }
            self.busy = nil
            if result.1 { self.exportLabel = save?.lastPathComponent }
            if let review = result.0 {
                self.review = review; self.basis = phase; self.stale = false; self.dirty = false
                // Re-associate prior masks with corresponding OCR geometry after scanning the original.
                if phase == .original {
                    self.rememberLayout(review)
                    self.originalLinks = review.findings.filter { $0.kind == "网址" }
                    self.masks = self.masks.map { mark in
                        guard mark.hitID != nil else { return mark }
                        var mark = mark
                        mark.hitID = review.findings.first { hit in
                            hit.boxes == mark.boxes
                        }?.id ?? mark.hitID
                        return mark
                    }
                }
            } else {
                self.review = nil
                self.error = (result.1 ? "副本已写出，但未完成复查。请勿直接发送。\n" : "") + (result.2 ?? "检查未完成。")
            }
        }
    }
    func selected(_ hit: Finding) -> Bool { masks.contains { $0.hitID == hit.id } }
    func toggle(_ hit: Finding) {
        guard busy == nil else { return }
        if let i = masks.firstIndex(where: {$0.hitID == hit.id}) { masks.remove(at:i) }
        else { masks.append(Mark(tails:hit.tails,rect:hit.rect,hitID:hit.id)) }
        stale = true
    }
    func maskHitLevels(_ pass: (Risk)->Bool) {
        guard busy == nil else { return }
        for h in review?.findings ?? [] where pass(h.risk) && !selected(h) {
            masks.append(Mark(tails:h.tails,rect:h.rect,hitID:h.id))
            stale = true
        }
    }
    func addManual(_ rect: CGRect) {
        guard let image, busy == nil else { return }
        let region = rect.standardized.intersection(unit)
        guard !region.isNull, region.width * CGFloat(image.width) >= 3, region.height * CGFloat(image.height) >= 3 else { return }
        masks.append(Mark(rect:region,hitID:nil)); stale = true
    }
    func remove(_ mark: Mark) {
        guard busy == nil else { return }
        masks.removeAll { $0.id == mark.id }; stale = true
    }
    func clearMasks() {
        guard busy == nil, !masks.isEmpty else { return }
        masks = []; stale = true
    }
    func selectFile() {
        let panel = NSOpenPanel()
        panel.title = "打开需要检查的本机图片"; panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { openImageKeepingWords(url) }
    }
    func selectExport() {
        guard mayExport else { return }
        if (review?.high ?? 0) > 0, basis != .original || review?.findings.contains(where: { $0.risk == .high && !selected($0) }) == true {
            let prompt = NSAlert()
            prompt.messageText = "还可能有必须遮挡的信息"
            prompt.informativeText = "可以先预检。仍要生成副本并检查时，请在复查结束后再决定是否发送。"
            prompt.addButton(withTitle: "返回检查")
            prompt.addButton(withTitle: "继续导出")
            guard prompt.runModal() == .alertSecondButtonReturn else { return }
        }
        let panel = NSSavePanel()
        panel.title = "导出遮挡副本并复查"; panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图-遮挡.png"
        if panel.runModal() == .OK, let url = panel.url { export(url) }
    }
    func awaitCurrent() async {
        await task?.value
    }
}


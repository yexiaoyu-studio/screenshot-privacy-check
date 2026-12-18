import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Vision

enum Audience: String, CaseIterable, Identifiable, Sendable {
    case everyone = "公开发帖"
    case team = "发给同事"
    var id: String { rawValue }
}
enum Risk: Int, Sendable {
    case low, medium, high
    var label: String {
        switch self { case .low: "可保留"; case .medium: "建议遮挡"; case .high: "必须遮挡" }
    }
}
struct RuleMatch {
    let text: String
    let range: NSRange
    let kind: String
    let risk: Risk
    let reason: String
}
struct Finding: Identifiable, Equatable, Sendable {
    let id = UUID()
    var tails: [CGRect] = []
    var boxes: [CGRect] { [rect] + tails }
    var rect: CGRect  // Normalized top-left image coordinates.
    let text: String
    let kind: String
    let risk: Risk
    let reason: String
    func partiallyCovered(by covers: [CGRect]) -> Bool {
        let touched = boxes.contains { box in covers.contains { $0.intersects(box) } }
        return touched && boxes.contains { box in !covers.contains { $0 == box || $0.contains(box) } }
    }
}
struct Review: Sendable {
    let findings: [Finding]
    let lines: Int
    let languages: [String]
    var checkHeader = false
    var groupLayout = false
    var quoteChecks: [CGRect] = []
    var high: Int { findings.filter { $0.risk == .high }.count }
    var medium: Int { findings.filter { $0.risk == .medium }.count }
    var low: Int { findings.filter { $0.risk == .low }.count }
}
struct PixelImage: @unchecked Sendable {
    // CGImage is immutable. A new CGContext is created on each processing operation.
    let cg: CGImage
    var width: Int { cg.width }
    var height: Int { cg.height }
}
enum EngineError: LocalizedError {
    case invalidImage, tooLarge, unsupportedLanguage, encodeFailed, notLocal, wrongSuffix
    var errorDescription: String? {
        switch self {
        case .invalidImage: "无法读取图片。请换一张受支持的本机图片。"
        case .tooLarge: "图片过大。请在本机另存一张较小的副本再试。"
        case .unsupportedLanguage: "系统的 Apple Vision 未提供所需的中英文识别。"
        case .encodeFailed: "没有生成有效的 PNG。"
        case .notLocal: "请选本机普通文件，程序不接受网络链接。"
        case .wrongSuffix: "导出文件请使用 .png 扩展名。"
        }
    }
}
private struct Rule {
    let kind: String
    let open: Risk
    let team: Risk
    let reason: String
    let teamReason: String?
    let rx: NSRegularExpression
    init(_ kind: String, _ open: Risk, _ team: Risk, _ reason: String, _ pattern: String, teamReason: String? = nil) {
        self.kind = kind; self.open = open; self.team = team; self.reason = reason; self.teamReason = teamReason
        // All patterns are compile-time literals. Custom phrases are literal, never regex.
        self.rx = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}
enum Detector {
    private static let rules: [Rule] = [
        Rule("客户／项目线索", .medium, .low, "建议遮挡或确认是否获准公开。", #"(?:客\s*户(?:\s*名\s*称)?|client)\s*[:=：]\s*[\w.-]+(?:\s*[-·|/]\s*[\w.-]+)*"#, teamReason: "仅限有权参与该项目的同事。"),
        Rule("邮箱", .high, .medium, "邮箱可用于联系或定位个人。", #"[\p{L}\p{N}._%+\-]+\s*@\s*[a-z0-9.-]+\s*\.\s*[a-z]{2,}(?![a-z])"#,
             teamReason: "确认同事确实需要这个邮箱，否则建议遮挡。"),
        Rule("手机号", .high, .high, "号码可直接联系本人，或关联其他账户。", #"(?<!\d)(?:\+?86[ -]?)?1[3-9]\d[ -]?\d{4}[ -]?\d{4}(?!\d)"#),
        Rule("疑似证件号", .high, .high, "符合证件号码格式，可能直接暴露身份。", #"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dX](?!\d)"#),
        Rule("账号", .high, .medium, "账号或学工号可能关联到个人。", #"(?<![\w.])@[\w.-]+|(?:用\s*户\s*名|登\s*录\s*名|账\s*[号户]|帐\s*号|学\s*工\s*号|工\s*号|学\s*号|手\s*机\s*号|username|user(?:\s?id)?|account(?:\s?id)?|login|handle|uid|id|qq|wechat|weixin)\s*[:：=]\s*(?<value>[\p{Han}](?:\s*(?!(?:项目|部门|学校|电话|邮箱|编号|标签|姓名)\s*[:：=])\p{Han})*|[^\s,，;；]+)"#,
             teamReason: "可能关联个人，只有收件人确实需要时才考虑保留。"),
        Rule("访问凭据", .high, .high, "可能用于访问服务或验证身份；不要通过截图分享。", #"(?:api[ _-]?key|access[ _-]?token|session[ _-]?id|secret|password|token|密\s*码|验\s*证\s*码)\s*[:：=]\s*[^\s,，;；]+|(?:bearer\s+|sk[-_]|gh[pousr]_)[\w.+/=-]{8,}"#),
        Rule("路径", .medium, .low, "可能暴露磁盘目录和项目结构。", #"(?:[a-z]\s*[:：]\s*[\\/]|\\\\|(?<![\w:/])/(?:[\w.~%\-]+/)+)[\w.~/\\%()\[\]-]+(?:[ ]+[\w.~\-]+(?=[\\/\.]))*[\w.~/\\%()\[\]-]*"#,
             teamReason: "普通目录协作时通常可保留，仍留意用户名和客户名。"),
        Rule("本机地址", .low, .low, "回环地址只指向本机；另看后面的路径和参数。", #"(?<![\w.])(?:localhost|127(?:\.\d{1,3}){3}|\[?::1\]?)(?::\d{1,5})?(?![\w.])"#),
        Rule("内网地址", .high, .medium, "会透露内网网段或服务端口。", #"(?<![\w.])(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))(?:\.\d{1,3}){2}(?::\d{1,5})?(?![\w.])"#,
             teamReason: "只向需要排查该服务的同事展示内网地址。"),
        Rule("模型名", .low, .low, "常规模型名本身不代表私密内容；另看旁边的标签。", #"(?:\b(?:sdxl|qwen|llama|flux|gemma)[a-z0-9_.-]*|[\p{L}\p{N}_+().-]+\s*\.\s*(?:safetensors|ckpt|gguf|onnx))(?![\w])"#),
        Rule("文件名", .low, .low, "只识别到文件名；仍请核对客户名、项目名和用途。", #"[\p{L}\p{N}_@+().-]+\s*\.\s*(?:png|jpe?g|gif|webp|bmp|tiff?|heic|pdf|docx?|xlsx?|pptx?|csv|tsv|txt|md|zip|rar|7z|json|ya?ml|psd|fig|svg|mp[34]|mov|wav|py|js|ts|html?|css|exe|dll|log|ini|conf|sql|ps1|bat)(?![\w])"#),
        Rule("保密标记", .high, .high, "含保密提示，遮掉扩展名仍会暴露性质。", #"(?<![a-z])(?:s[\s._-]*e[\s._-]*c[\s._-]*r[\s._-]*e[\s._-]*t|confidential|top[\s._-]*secret)(?![a-z])"#),
        Rule("敏感标签", .high, .high, "标签可能透露私密内容，只剩文件名一段也可能看出。", #"(?<![a-z0-9])(?:r[._ -]?18|18\s*\+|porn|hentai)(?![a-z0-9])"#),
        Rule("内容线索", .medium, .medium, "标签可能透露私人主题或偏好，核对后再决定。", #"(?<![a-z])(?:adult|explicit|fetish|lingerie|uncensored|body[\s._-]*swap|thigh[\s._-]*gap|pantyhose)(?![a-z])"#)
    ]
    private static let userPath = try! NSRegularExpression(pattern: #"[\\/](?:Users|home|用户)[\\/][^\\/]+"#, options: [.caseInsensitive])
    private static let keepCharacters = try! NSRegularExpression(pattern: #"[\p{L}\p{N}\p{M}]"#)
    private static let markers: [([String], String, Risk, Risk, String)] = [
        (["nsfw", "r18plus", "色情", "成人内容", "裸露", "限制级"], "敏感标签", .high, .high, "标记透露私密主题，即使没有文件扩展名也可能看出。"),
        (["clientinternal","internalonly","notforrelease","私有项目","客户内部","内部资料","内部专用","仅供内部","未公开","请勿外传"], "内部信息", .high, .medium, "可能泄露客户或内部项目，先确认接收人权限。"),
        (["涉密","机密","绝密","禁止外传","保密文件"], "保密标记", .high, .high, "带保密提示，先确认是否允许外发。")
    ]
    private static func compact(_ s: String) -> (String, [NSRange]) {
        let ns = s as NSString
        let span = NSRange(location: 0, length: ns.length)
        var compact = ""
        var backMap: [NSRange] = []
        for m in keepCharacters.matches(in: s, range: span) {
            let folded = ns.substring(with: m.range).precomposedStringWithCompatibilityMapping.lowercased()
            compact += folded
            backMap.append(contentsOf: repeatElement(m.range, count: folded.utf16.count))
        }
        return (compact, backMap)
    }
    static func keywords(_ text: String) -> [String] {
        text.split(whereSeparator: { ",，;；、\n\r".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
    static func matches(_ line: String, audience: Audience, words: [String]) -> [RuleMatch] {
        let ns = line as NSString
        let span = NSRange(location: 0, length: ns.length)
        var out: [RuleMatch] = []
        for rule in rules {
            for m in rule.rx.matches(in: line, range: span) {
                let v = rule.kind == "账号" && m.range(withName: "value").location != NSNotFound
                    ? m.range(withName: "value") : m.range
                let value = ns.substring(with: v)
                let isUserPath = rule.kind == "路径" && userPath.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) != nil
                let kind = isUserPath ? "用户目录" : rule.kind
                let risk = isUserPath ? (audience == .team ? Risk.medium : .high) : (audience == .team ? rule.team : rule.open)
                let why = isUserPath ? "路径含系统用户名，可能把设备或业务关联到个人。" : (audience == .team ? rule.teamReason ?? rule.reason : rule.reason)
                out.append(RuleMatch(text: value, range: v, kind: kind, risk: risk, reason: why))
            }
        }
        let (flattened,index) = compact(line)
        let haystack = flattened as NSString
        func scan(_ needles: [String], _ kind: String, _ level: Risk, _ why: String) {
            for phrase in Set(needles) {
                let needle = compact(phrase).0
                guard !needle.isEmpty else { continue }
                var start = 0
                while start < haystack.length {
                    let match = haystack.range(of: needle, options: .literal, range: NSRange(location: start, length: haystack.length - start))
                    guard match.location != NSNotFound else { break }
                    start = NSMaxRange(match)
                    let range = NSUnionRange(index[match.location], index[start-1])
                    out.append(RuleMatch(text: ns.substring(with: range), range: range, kind: kind, risk: level, reason: why))
                }
            }
        }
        for (words, kind, open, team, why) in markers {
            scan(words, kind, audience == .team ? team : open, why)
        }
        scan(words, "自定义词", .high, "与本次自定义的敏感词相符，已忽略大小写和分隔符。")
        // Prefer the stronger explanation when matches describe the same visible item.
        let ranked = out.sorted {
            if $0.risk != $1.risk { return $0.risk.rawValue > $1.risk.rawValue }
            if ($0.kind == "自定义词") != ($1.kind == "自定义词") { return $0.kind == "自定义词" }
            return $0.range.length > $1.range.length
        }
        var reduced: [RuleMatch] = []
        for hit in ranked {
            if !reduced.contains(where: {
                let overlap = NSIntersectionRange($0.range, hit.range).length
                let coverage = Double(overlap) / Double(max(1, min($0.range.length, hit.range.length)))
                let almostIdentical = Double(overlap) >= Double(max($0.range.length, hit.range.length)) * 0.80
                return coverage >= 0.85 && (almostIdentical || ($0.risk.rawValue >= hit.risk.rawValue && $0.range.length > hit.range.length && hit.risk != .high))
            }) { reduced.append(hit) }
        }
        return reduced
    }
    // Pixel coordinates, top left. Keep each span tied to its OCR observation.
    struct Row {
        let text: String
        let box: CGRect
        let locate: (NSRange) -> CGRect
    }
    static func scanRows(_ rows: [Row], size: CGSize, audience: Audience, words: [String]) -> [Finding] {
        let link = try! NSRegularExpression(pattern: #"(?i)https?\s*:\s*/\s*/\s*[a-z0-9\[][a-z0-9._~:/?#\[\]@!$&'()*+,;=%-]*"#)
        let name = try! NSRegularExpression(pattern: #"(?:[“「"]\s*([^”」"\n]{1,24})[”」"]\s*撤\s*回\s*了\s*一\s*条\s*消\s*息|姓\s*名\s*[:：=]\s*(\p{Han}{2,4})(?!\p{Han}))"#)
        let order = rows.indices.sorted { rows[$0].box.midY < rows[$1].box.midY }
        var found = [Finding]()
        func normalized(_ b: CGRect) -> CGRect {
            let pad = min(5, b.height * 0.2)
            return CGRect(x:(b.minX-pad)/size.width, y:(b.minY-pad)/size.height,
                          width:(b.width+2*pad)/size.width,height:(b.height+2*pad)/size.height).intersection(unit)
        }
        func centered(_ b: CGRect) -> Bool { abs(b.midX-size.width/2) < size.width*0.09 }
        let noticeY = rows.filter { centered($0.box) && $0.text.replacingOccurrences(of:" ",with:"").contains("撤回了一条消息") }.map { $0.box.midY }.max() ?? 0
        var used = Set<Int>()
        for i in order {
            let row = rows[i], ns = row.text as NSString
            let span = NSRange(location:0,length:ns.length)
            let urls = link.matches(in:row.text,range:span)
            for url in urls {
                var text = ns.substring(with:url.range).replacingOccurrences(of:" ",with:"")
                var last = row.locate(url.range)
                var parts = [normalized(last)]
                let start = last
                if NSMaxRange(url.range) == ns.length {
                    for j in order where rows[j].box.midY > last.midY + last.height*0.45 {
                        let b = rows[j].box, h = last.height
                        if b.midY-last.midY > 2.22*h { break }
                        if abs(b.minX-row.box.minX) > 0.8*h { continue }
                        let tail = rows[j].text.trimmingCharacters(in:.whitespaces)
                        let boundary = "/?&=#%_-".contains(text.last ?? " ")
                        let explicitJoin = boundary || "/?&=#%_-".contains(tail.first ?? " ")
                        // Vision reports tight glyph bounds. Allow wider leading only for a
                        // structured continuation, never for a plain next message.
                        let structured = explicitJoin || tail.contains("-") || tail.contains("=")
                        let gapLimit: CGFloat = structured ? 1.02 : 0.68
                        guard !used.contains(j), b.minY-last.maxY >= -0.18*h, b.minY-last.maxY <= gapLimit*h,
                              b.height >= 0.65*h, b.height <= 1.45*h, b.maxX <= row.box.maxX+h,
                              last.width >= start.width*0.78 || boundary,
                              tail.range(of:#"(?i)^(?!https?:)[a-z0-9._~/?#%=&+:-]+$"#,options:.regularExpression) != nil,
                              explicitJoin || (text.dropFirst(8).contains("/") && tail.range(of:#"[-_/?#%=&.]"#,options:.regularExpression) != nil) ||
                              (text.dropFirst(8).contains("/") && text.count >= 24 && tail.count >= 6 && last.width >= 10*h)
                        else { break }
                        text += tail
                        used.insert(j)
                        parts.append(normalized(b))
                        last = b
                    }
                }
                let strong = matches(text,audience:audience,words:words).filter { $0.kind != "路径" && $0.risk != .low }.first
                let risk = strong?.risk ?? (audience == .everyone ? .medium : .low)
                let why = strong.map { $0.kind + "：" + $0.reason } ?? "网址可能包含分享参数，请核对折行末尾和公开范围。"
                found.append(Finding(tails:Array(parts.dropFirst()),rect:parts[0],text:text,kind:"网址",risk:risk,reason:why))
            }
            if audience == .everyone {
                for m in name.matches(in:row.text,range:span) {
                    let r = m.range(at:1).location == NSNotFound ? m.range(at:2) : m.range(at:1)
                    found.append(Finding(rect:normalized(row.locate(r)),text:ns.substring(with:r),kind:"姓名／昵称",risk:.medium,reason:"撤回通知或姓名字段可能标明个人身份。"))
                }
                if row.box.midY < noticeY && centered(row.box) && row.box.midY < size.height*0.16 &&
                    row.text.range(of:#"^(?!(?:聊天记录|文件传输|消息列表|工作群|星期[一二三四五六日])$)\p{Han}{2,4}$"#,options:.regularExpression) != nil {
                    // Recover at most one missing edge glyph in a centered short title.
                    let offset = size.width/2 - row.box.midX
                    let extra = min(row.box.height*1.25,abs(offset)*2)
                    let title = row.box.union(row.box.offsetBy(dx:offset > 0 ? extra : -extra,dy:0))
                    found.append(Finding(rect:normalized(title),text:row.text,kind:"聊天标题",risk:.medium,reason:"顶部居中短标题，下方有聊天撤回通知，可能是昵称。"))
                }
            }
            for m in matches(row.text,audience:audience,words:words) {
                if urls.contains(where:{ NSLocationInRange(m.range.location,$0.range) && NSMaxRange(m.range) <= NSMaxRange($0.range) }) { continue }
                if used.contains(i) && m.kind == "路径" { continue }
                let b = normalized(row.locate(m.range))
                if !b.isEmpty { found.append(Finding(rect:b,text:m.text,kind:m.kind,risk:m.risk,reason:m.reason)) }
            }
        }
        return found
    }
    // Relative geometry only. No dependence on a specific avatar, icon or theme.
    private static func desktopChat(_ rows:[Row], image:PixelImage, audience:Audience) -> (Finding?,Bool) {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = min(1, 1400/max(w,h))
        let width = Int(w*scale), height = Int(h*scale)
        guard rows.count >= 2, let ctx = try? Pixels.context(width,height), let data = ctx.data else { return (nil,false) }
        ctx.draw(image.cg,in:CGRect(x:0,y:0,width:width,height:height))
        let bytes = data.assumingMemoryBound(to:UInt8.self)
        func pixel(_ x:CGFloat,_ y:CGFloat) -> Int {
            let col = max(0,min(width-1,Int(x*scale)))
            let row = max(0,min(height-1,Int(y*scale)))
            let k = row*ctx.bytesPerRow+4*col
            return (Int(bytes[k])+2*Int(bytes[k+1])+Int(bytes[k+2]))/4
        }
        struct Bubble { let avatar:CGFloat; let y:CGFloat; let font:CGFloat; let incoming:Bool }
        var bubbles = [Bubble]()
        for row in rows {
            let b = row.box, f = b.height
            guard f*scale >= 6, b.midY > h*0.1, b.width > f, b.width < 0.73*w else { continue }
            // Find a flat strip inside the message and contrast above/below it.
            for direction:CGFloat in [-1,1] {
                let y = b.midY+direction*f*0.69
                let shade = pixel(b.midX,y)
                let background = pixel(b.midX,b.midY+direction*f*1.63)
                guard abs(shade-background) >= 9 else { continue }
                func edge(_ sign:CGFloat) -> CGFloat {
                    var x = b.midX
                    while x>0 && x<w && abs(pixel(x,y)-shade)<7 { x += sign*max(1,f/14) }
                    return x
                }
                let l=edge(-1), r=edge(1)
                guard l < b.minX-f*0.09, r > b.maxX+f*0.09, r-l < 0.76*w else { continue }
                var paired = false
                for side:CGFloat in [-1,1] {
                    let x = side < 0 ? l : r
                    guard abs(x-(side < 0 ? b.minX : b.maxX)) < 1.8*f else { continue }
                    let avatar = x+side*1.57*f
                    guard avatar > f*0.6 && avatar < w-f*0.6 else { continue }
                    let gap = pixel(x+side*f*0.29,b.midY-f*0.45)
                    guard abs(gap-background)<9 else { continue }
                    var contrast = 0
                    for dx:CGFloat in [-0.47,0,0.47] {
                        for dy:CGFloat in [-0.52,0,0.52] {
                            if abs(pixel(avatar+dx*f,b.midY+dy*f)-background)>18 { contrast += 1 }
                        }
                    }
                    guard contrast >= 5, abs(pixel(avatar,b.midY+1.55*f)-background)<12 else { continue }
                    bubbles.append(Bubble(avatar:avatar,y:b.midY,font:f,incoming:side<0))
                    paired = true
                    break
                }
                if paired { break }
            }
        }
        let recall = rows.contains { $0.text.replacingOccurrences(of:" ",with:"").contains("撤回了一条消息") }
        guard let anchor = bubbles.first(where: { a in
            a.incoming && (recall || bubbles.contains { b in
                abs(b.y-a.y)>2*a.font && (b.incoming ? abs(b.avatar-a.avatar)<a.font : b.avatar-a.avatar>6*a.font)
            })
        }) else { return (nil,false) }
        let f=anchor.font
        let candidates = rows.filter {
            let b=$0.box
            return b.midY < min(h*0.17,anchor.y-f*2) && abs(b.minX-(anchor.avatar-f))<1.45*f &&
                b.height > f*0.62 && b.height < f*2.2 && b.width < w*0.52 &&
                $0.text.count <= 36 && !$0.text.contains("://") && !$0.text.contains("撤回")
        }.sorted { $0.box.minY < $1.box.minY }
        guard let first=candidates.first else { return (nil,true) }
        var title=first.box
        var text=first.text
        for next in candidates.dropFirst() where abs(next.box.midY-title.midY)<0.45*f && next.box.minX-title.maxX < f {
            title=title.union(next.box); text+=next.text
        }
        // Include nearby title fragments (Latin suffix, emoji) but stop at a gap.
        for next in rows.sorted(by:{$0.box.minX<$1.box.minX}) where next.box.minX >= title.maxX &&
            next.box.minX-title.maxX < f && abs(next.box.midY-title.midY) < f*0.5 && next.box.maxX < w*0.78 {
            title=title.union(next.box); text+=" "+next.text
        }
        // Vision may omit emoji or one edge glyph. Extend through nearby ink
        // only, bounded to two glyph widths and clear of the toolbar.
        let glyph = title.height
        let bg = pixel(title.midX,max(0,title.minY-glyph*0.25))
        for sign:CGFloat in [-1,1] {
            let edge = sign < 0 ? title.minX : title.maxX
            var x=edge, last=edge
            while abs(x-edge)<glyph*2 && abs(x-last)<glyph*0.83 && x>0 && x<w*0.79 {
                var ink=0
                for n in 1...12 {
                    if abs(pixel(x,title.minY+glyph*CGFloat(n)/13)-bg)>16 { ink+=1 }
                }
                if ink>=2 { last=x }
                x += sign*max(1,1/scale)
            }
            title=title.union(CGRect(x:last,y:title.minY,width:1,height:title.height))
        }
        let pad=title.height*0.25
        let rect=CGRect(x:(title.minX-pad)/w,y:(title.minY-pad)/h,
                        width:(title.width+pad*2)/w,height:(title.height+pad*2)/h).intersection(unit)
        return (Finding(rect:rect,text:text,kind:"聊天联系人／备注名",risk:audience == .everyone ? .medium : .low,
                        reason:"左侧顶栏与下方头像和对话气泡对齐。请核对备注名、后缀和表情。"),false)
    }
    // Panel proposals are independent of the text rules. Never infer a person
    // from word length alone, or extend an area into an uncertain conversation.
    // Layout in original image coordinates. Components establish a local frame
    // even for an asymmetric inset or a crop without the viewer chrome.
    private static func portraitChat(_ rows:[Row], image:PixelImage, audience:Audience, panel:CGFloat=0) -> ([Finding],Bool) {
        let w=CGFloat(image.width), h=CGFloat(image.height)
        guard h>(w-panel)*0.72, rows.count>=3 else { return ([],false) }
        func first(_ s:String,_ pattern:String)->NSRange? {
            guard let r=s.range(of:pattern,options:.regularExpression) else { return nil }
            return NSRange(r,in:s)
        }
        let heading=rows.filter { $0.box.midY < 0.32*h && $0.box.minX < 0.53*w &&
            first($0.text,#".{2,}\s*[(（]\s*\d{1,4}\s*[）)]\s*$"#) != nil
        }.min { $0.box.midY<$1.box.midY }
        let mention=#"@[A-Za-z0-9_.-]+\s*[(（][^()（）\n]{1,18}[）)]"#
        let mentions=rows.filter { first($0.text,mention) != nil }
        let k=min(1,820/max(w,h)), nx=Int(w*k), ny=Int(h*k)
        guard nx>=60,ny>=90,let ctx=try? Pixels.context(nx,ny),let data=ctx.data else { return ([],false) }
        ctx.draw(image.cg,in:CGRect(x:0,y:0,width:nx,height:ny))
        let p=data.assumingMemoryBound(to:UInt8.self)
        let n=nx*ny
        var gray=[Int](repeating:0,count:n), hist=[Int](repeating:0,count:256)
        var chroma=[Int](repeating:0,count:n)
        for y in 0..<ny {
            for x in 0..<nx {
                let a=y*ctx.bytesPerRow+x*4, j=y*nx+x
                let r=Int(p[a]), g=Int(p[a+1]), b=Int(p[a+2])
                gray[j]=(r+g*2+b)/4
                chroma[j]=max(r,g,b)-min(r,g,b)
                if x>max(nx/4,Int(panel*k)) && x<3*nx/4 && chroma[j]<15 { hist[gray[j]]+=1 }
            }
        }
        let ground=hist.indices.max {hist[$0]<hist[$1]} ?? 255
        var ink=(0..<n).map { abs(gray[$0]-ground)>3 || chroma[$0]>24 }
        var squares=[CGRect](), bubbles=[CGRect]()
        var queue=[Int]()
        for j in 0..<n where ink[j] {
            ink[j]=false; queue.removeAll(keepingCapacity:true); queue.append(j)
            var left=nx,right=0,top=ny,bottom=0,head=0
            while head<queue.count {
                let z=queue[head]; head+=1
                let x=z%nx, y=z/nx
                left=min(left,x); right=max(right,x); top=min(top,y); bottom=max(bottom,y)
                func visit(_ q:Int) { if ink[q] { ink[q]=false;queue.append(q) } }
                if x>0 {visit(z-1)}; if x+1<nx {visit(z+1)}
                if y>0 {visit(z-nx)}; if y+1<ny {visit(z+nx)}
            }
            let dx=right-left+1,dy=bottom-top+1
            guard dy>=max(8,ny/63), dy<ny/3, dx<nx*4/5, head*100>dx*dy*38 else {continue}
            let b=CGRect(x:CGFloat(left)/k,y:CGFloat(top)/k,width:CGFloat(dx)/k,height:CGFloat(dy)/k)
            // Previously applied black masks can have the same shape as avatars.
            if dy<ny/8 && abs(dx-dy)*4<dy {
                var dark=0
                for j in 1...7 { for i in 1...7 {
                    if gray[(top+dy*j/8)*nx+left+dx*i/8] == 0 {dark+=1}
                }}
                if dark==49 {continue}
            }
            if b.minX>=panel && dy>=ny/30 && dy<ny/8 && abs(dx-dy)*4<dy { squares.append(b) }
            if b.minX>=panel && dx*10>dy*13 { bubbles.append(b) }
        }
        struct Pair {let icon, bubble:CGRect; let incoming:Bool}
        var pairs=[Pair]()
        for icon in squares {
            let f=icon.height
            for bubble in bubbles {
                let incoming=icon.midX<bubble.midX
                let gap=incoming ? bubble.minX-icon.maxX : icon.minX-bubble.maxX
                guard gap>0, gap<f*0.86, bubble.height>0.53*f,
                      abs(bubble.minY-icon.minY)<f, bubble.minY>=icon.minY-0.3*f,
                      rows.contains(where:{bubble.contains(CGPoint(x:$0.box.midX,y:$0.box.midY))}) else {continue}
                pairs.append(Pair(icon:icon,bubble:bubble,incoming:incoming))
                break
            }
        }
        var valid=pairs.filter { a in pairs.contains { b in
            abs(a.icon.midY-b.icon.midY)>a.icon.height && abs(a.icon.height-b.icon.height)<0.38*a.icon.height &&
            (a.incoming==b.incoming ? abs(a.icon.midX-b.icon.midX)<a.icon.height*0.6 :
                (a.incoming ? b.icon.midX-a.icon.midX : a.icon.midX-b.icon.midX)>4*a.icon.height)
        }}
        guard valid.count>=2, let left=valid.filter({$0.incoming}).map({$0.icon.minX}).min(),
              let top=valid.map({$0.icon.minY}).min() else { return ([],false) }
        let f=valid[0].icon.height
        let right=valid.filter{!$0.incoming}.map{$0.icon.maxX}.max() ?? w
        let title=heading.flatMap { a -> Row? in
            guard a.box.midY<top, abs(a.box.minX-left)<1.7*f, a.box.maxX<right else {return nil}
            return a
        }
        // Repeated staggered bubbles with separate avatar columns suffice even
        // if the header OCR was split, lost or clipped away.
        let staggered=valid.filter { $0.bubble.minY-$0.icon.minY > $0.icon.height*0.23 }
        let bilateral=valid.contains{!$0.incoming}
        let strong=valid.count>=3 && staggered.count>=2 && (bilateral || staggered.count>=3)
        if panel>0 && valid.count>=3 && bilateral {
            // A photo can blend into the window edge. Project a missing slot
            // only beside a same-column message with contrasting avatar pixels.
            for side in [false,true] {
                let column=valid.filter{$0.incoming==side}
                guard column.count>=2,let ref=column.first else {continue}
                for row in rows {
                    let b=row.box
                    let aligned=side ? abs(b.minX-ref.icon.maxX-0.7*f)<0.48*f : abs(b.maxX-ref.icon.minX+0.7*f)<0.48*f
                    guard aligned, b.midY>h*0.09,b.midY<h*0.89, b.height>0.3*f,
                          !valid.contains(where:{abs($0.icon.midY-b.midY)<1.1*f}) else {continue}
                    let box=CGRect(x:ref.icon.minX,y:b.midY-f/2,width:ref.icon.width,height:f)
                    var score=0
                    for ix in 1...5 { for iy in 1...5 {
                        let x=Int((box.minX+box.width*CGFloat(ix)/6)*k),y=Int((box.minY+f*CGFloat(iy)/6)*k)
                        if x>=0 && x<nx && y>=0 && y<ny && abs(gray[y*nx+x]-ground)>16 {score+=1}
                    }}
                    if score>=7 {valid.append(Pair(icon:box,bubble:b,incoming:side))}
                }
            }
            var hits=[Finding]()
            for a in valid {
                let b=a.icon.insetBy(dx:-5,dy:-5)
                hits.append(Finding(rect:CGRect(x:b.minX/w,y:b.minY/h,width:b.width/w,height:b.height/h).intersection(unit),
                    text:"对话区头像位置",kind:"聊天头像",risk:audience == .everyone ? .medium:.low,reason:"对齐的头像与对话气泡，请检查边缘。"))
            }
            // A clipped top avatar must line up with the repeated outgoing
            // column and the occupied edge of a bubble directly below a divider.
            if let ref=valid.first(where:{!$0.incoming}), valid.filter({!$0.incoming}).count>=2 {
                let cx=Int(ref.icon.midX*k), step=max(1,Int(f*k/10))
                let limit=min(ny-3,Int(min(h*0.18,top-f*0.12)*k))
                let start=max(3,Int(h*0.04*k))
                if limit>start {
                    for y in start..<limit {
                        let ink=(0..<14).filter{ j in
                            let x=min(nx-1,max(0,Int((panel+(w-panel)*CGFloat(j+1)/16)*k)))
                            return abs(gray[y*nx+x]-gray[(y-3)*nx+x])>8
                        }
                        guard ink.count>=11 else {continue}
                        var bottom=y
                        for r in (y+1)..<limit {
                            func occupied(_ at:Int)->Bool {
                                at>=0 && at<nx && abs(gray[r*nx+at]-ground)>12
                            }
                            let photo=(-3...3).filter{occupied(cx+$0*step)}.count
                            let message=(12...18).filter{occupied(cx-$0*step)}.count
                            if photo>=3 && message>=4 {bottom=r}
                            else if r>bottom+3 {break}
                        }
                        if bottom-y>=max(3,step) && bottom-y<8*step {
                            let b=CGRect(x:(ref.icon.minX-4)/w,y:CGFloat(y)/k/h,width:(ref.icon.width+8)/w,height:(CGFloat(bottom-y+1)/k+3)/h)
                            hits.append(Finding(rect:b.intersection(unit),text:"顶栏下的局部头像",kind:"聊天头像",risk:audience == .everyone ? .medium:.low,reason:"与下方头像及气泡对齐，请检查裁切边缘。"))
                        }
                        break
                    }
                }
            }
            return (hits,true)
        }
        guard title != nil || (valid.count>=3 && !mentions.isEmpty) || strong else {return ([],false)}
        var result=[Finding]()
        func add(_ box:CGRect,_ kind:String,_ text:String,_ reason:String,_ pad:CGFloat=4) {
            let b=box.insetBy(dx:-pad,dy:-pad)
            let rect=CGRect(x:b.minX/w,y:b.minY/h,width:b.width/w,height:b.height/h).intersection(unit)
            guard !rect.isEmpty else {return}
            result.append(Finding(rect:rect,text:text,kind:kind,risk:kind=="提及账号及昵称" ? (audience == .everyone ? .high : .medium) : (audience == .everyone ? .medium : .low),reason:reason))
        }
        // Locate a horizontal rule above the first avatar, measuring contrast
        // against both neighboring rows, not against a fixed light theme.
        let panelLeft=max(0,left-0.24*f), panelRight=min(w,right+0.24*f)
        let x0=max(0,Int(panelLeft*k)), x1=min(nx,Int(panelRight*k))
        let low=max(3,Int((top-1.2*f)*k)), high=min(ny-4,Int((top-0.08*f)*k))
        var divider:CGFloat?
        if low<=high && x1-x0>40 {
            for y in (low...high).reversed() {
                var count=0
                for x in stride(from:x0,to:x1,by:3) {
                    let c=gray[y*nx+x]
                    if abs(c-gray[(y-3)*nx+x])>=5 && abs(c-gray[(y+3)*nx+x])>=5 {count+=1}
                }
                if count*3*10>(x1-x0)*7 {divider=CGFloat(y)/k;break}
            }
        }
        var header:CGRect?
        if let line=divider, line>f*0.64, line<h*0.33 {
            let y0=max(0,line-f*1.12)
            let sampleX=Int(min(CGFloat(nx-1),(panelLeft+f*0.24)*k))
            let sampleY=max(0,Int((line-0.16*f)*k))
            let background=gray[sampleY*nx+sampleX]
            var a=ny,b=0, pixels=0
            for y in Int(y0*k)..<Int((line-f*0.1)*k) {
                for x in x0..<(x0+(x1-x0)*2/3) where abs(gray[y*nx+x]-background)>10 {
                    a=min(a,y); b=max(b,y); pixels+=1
                }
            }
            if pixels>12 && CGFloat(b-a)>0.12*f*k && CGFloat(b-a)<0.88*f*k {
                let y=max(y0,CGFloat(a)/k-0.17*f)
                let bottom=min(line,CGFloat(b+1)/k+0.17*f)
                header=CGRect(x:panelLeft,y:y,width:panelRight-panelLeft,height:bottom-y)
            }
        }
        if header==nil && top>0.8*f {
            // Without a divider require aligned header fragments above all messages.
            let candidates=rows.filter { r in
                r.box.midY<top-0.35*f && r.box.midY>top-2.2*f && r.box.minX>=panelLeft &&
                r.box.maxX<=panelRight && r.box.height>0.23*f && r.text != "图片"
            }
            if let firstRow=candidates.first(where:{abs($0.box.minX-left)<0.9*f}) {
                let line=candidates.filter{abs($0.box.midY-firstRow.box.midY)<0.26*f}
                let joined=line.sorted{$0.box.minX<$1.box.minX}.map{$0.text}.joined()
                if first(joined,#"群|[（(]\s*\d+\s*[)）]"#) != nil || title != nil {
                    let band=line.reduce(firstRow.box){$0.union($1.box)}.insetBy(dx:0,dy:-0.14*f)
                    header=CGRect(x:panelLeft,y:max(0,band.minY),width:panelRight-panelLeft,height:min(top-4,band.maxY)-max(0,band.minY))
                }
            }
        }
        if let band=header, band.height>0 {
            add(band,"群标题整行","群名、客户／项目线索及人数","整行遮挡包含同排图标。请确认名称和项目获准公开。",0)
        }
        var names=Set<String>()
        for a in valid {
            add(a.icon,"聊天头像","气泡旁的头像区域","按对话布局估计，请核对头像边缘。",3)
            let z=a.icon.height
            let start=a.incoming ? a.bubble.minX-z*0.12 : max(panelLeft,a.bubble.maxX-z*5.6)
            let end=a.incoming ? min(panelRight,a.bubble.minX+z*5.6) : a.bubble.maxX+z*0.12
            let y0=max(a.icon.minY-z*0.18,a.bubble.minY-z*0.71), y1=a.bubble.minY-2
            guard y1>y0+z*0.19 else {continue}
            let labels=rows.filter { $0.box.midY>y0 && $0.box.midY<y1 && $0.box.midX>=start &&
                $0.box.midX<=end && $0.box.height<z*0.65 && $0.text.count<=25 && !$0.text.contains("：") }
            // Merge all OCR fragments with the actual ink, even when Vision
            // returned just the first character. Never extend into the bubble.
            let topRow=max(0,Int(y0*k)), bottomRow=min(ny,Int(y1*k))
            let l=max(0,Int(start*k)), r=min(nx,Int(end*k))
            guard l<r && topRow<bottomRow else {continue}
            var strip=CGRect.null
            for y in topRow..<bottomRow {
                for x in l..<r where abs(gray[y*nx+x]-ground)>10 {
                    strip=strip.union(CGRect(x:CGFloat(x)/k,y:CGFloat(y)/k,width:1/k,height:1/k))
                }
            }
            for label in labels { strip=strip.union(label.box) }
            let full=labels.sorted{$0.box.minX<$1.box.minX}.map{$0.text}.joined()
            if !full.isEmpty {names.insert(full)}
            if !strip.isNull && strip.width>0.28*z && strip.height>z*0.09 {
                let band=strip.insetBy(dx:-5,dy:-4).intersection(CGRect(x:start-5,y:max(0,y0-3),width:end-start+10,height:y1-max(0,y0-3)))
                add(band,full.isEmpty ? "疑似署名区":"群聊发言人",full.isEmpty ? "气泡上方小字":full,
                    "合并头像旁同一行的署名片段。请核对边界与引用。",0)
            }
        }
        for row in rows where row.box.minX>=left && row.box.midY>top && row.box.maxX<right {
            func prefix(_ range:NSRange,_ kind:String) {
                let b=row.locate(range)
                guard b.width>0, NSMaxRange(range)==row.text.utf16.count || b.width<row.box.width*0.93 else {return}
                var mask=b.insetBy(dx:-3,dy:-3)
                // Vision can include the first strokes of the following word.
                // Snap to a real whitespace valley near the substring boundary.
                if NSMaxRange(range)<row.text.utf16.count {
                    let mid=Int(b.maxX*k), span=max(3,Int(0.51*row.box.height*k))
                    let start=max(0,mid-span), end=min(nx,mid+span)
                    let y0=max(0,Int(row.box.minY*k)), y1=min(ny,Int(row.box.maxY*k))
                    guard start<end, y0<y1 else { return }
                    var best = -Double.infinity, cut=mid, gap=0
                    for x in start..<end {
                        let occupied=(y0..<y1).contains { gray[$0*nx+x]<145 }
                        gap = occupied ? 0 : gap+1
                        if gap>=2 {
                            let center=x-gap/2
                            let score=Double(gap)-0.25*Double(abs(mid-center))
                            if score>best {best=score; cut=center}
                        }
                    }
                    if best.isFinite && CGFloat(cut)/k>mask.minX {
                        mask.size.width=CGFloat(cut)/k-mask.minX
                    } else { mask.size.width=b.maxX-mask.minX }
                }
                if kind=="引用署名" { mask.size.width += 2 }
                add(mask,kind,(row.text as NSString).substring(with:range),"仅选中称呼或引用署名，请核对后续正文。",0)
            }
            if let r=first(row.text,mention) { prefix(r,"提及账号及昵称") }
            if let r=first(row.text,#"^[^:：\n]{2,20}(?=[:：])"#), names.contains((row.text as NSString).substring(with:r)) {
                prefix(r,"引用署名")
            }
        }
        return (result,true)
    }
    private static func groupChat(_ rows:[Row], image:PixelImage, audience:Audience) -> ([Finding],Bool) {
        let w=CGFloat(image.width), h=CGFloat(image.height)
        func has(_ row:Row,_ pattern:String)->Bool {
            row.text.replacingOccurrences(of:" ",with:"").range(of:pattern,options:.regularExpression) != nil
        }
        let member=rows.first { $0.box.minX > 0.53*w && has($0,#"^(?:本)?群成员[·•:：()（）\d]*$"#) }
        let search=rows.first { $0.box.minX < 0.34*w && $0.box.midY < 0.17*h && has($0,"^搜索") }
        var times=rows.filter { $0.box.minX < 0.49*w && has($0,#"^(?:昨天|今天|周[一二三四五六日])?\d{1,2}[:：]\d\d$"#) }
        if member != nil && search != nil {
            // Dates and weekdays may occupy the time column instead of HH:mm.
            let short=rows.filter { $0.box.minX>w*0.20 && $0.box.maxX<w*0.48 && $0.box.midY>h*0.1 && $0.box.width<4.4*$0.box.height }
            let repeated=short.filter { a in short.filter{ abs($0.box.maxX-a.box.maxX)<a.box.height*0.4 }.count>=4 }
            if repeated.count>=4 {times=repeated}
        }
        let clock=times.max { a,b in
            times.filter{abs($0.box.maxX-a.box.maxX)<a.box.height}.count <
            times.filter{abs($0.box.maxX-b.box.maxX)<b.box.height}.count
        }
        let aligned=times.filter { abs($0.box.maxX-(clock?.box.maxX ?? 0)) < 1.6*$0.box.height }
        let list=aligned.count >= 3 && (search != nil || aligned.count >= 5)
        let top=rows.filter { $0.box.midY < h*0.119 && $0.box.minX < 0.67*w &&
            $0.box.minX > (list ? (clock?.box.maxX ?? 0) : 0) &&
            $0.text.count >= 2 && !has($0,"^(搜索|群成员|群信息|群公告)") }
        let title=top.max { $0.box.height < $1.box.height }
        let groupTitle=title.map { has($0,#"群(?:聊)?(?:[（(]\d+[）)])?$|[（(]\d+[）)]$"#) } ?? false
        guard member != nil || (list && title != nil) else { return ([],false) }
        let k=min(1,1500/max(w,h))
        let nx=Int(w*k), ny=Int(h*k)
        guard nx>0,ny>0,let ctx=try? Pixels.context(nx,ny),let data=ctx.data else { return ([],true) }
        ctx.draw(image.cg,in:CGRect(x:0,y:0,width:nx,height:ny))
        let bytes=data.assumingMemoryBound(to:UInt8.self)
        func value(_ x:Int,_ y:Int)->Int {
            let i=min(ny-1,max(0,y))*ctx.bytesPerRow+4*min(nx-1,max(0,x))
            return (Int(bytes[i])+2*Int(bytes[i+1])+Int(bytes[i+2]))/4
        }
        // Persistent vertical divider or a background change across most scan lines.
        func split(_ lo:CGFloat,_ hi:CGFloat)->CGFloat? {
            let l=max(2,Int(lo*k)), r=min(nx-3,Int(hi*k))
            guard l<r else { return nil }
            var best=0, edge=0
            for x in l...r {
                var score=0
                for j in 1...35 {
                    let y=j*ny/36
                    let d=abs(value(x-2,y)-value(x+2,y))
                    let contrast=max(d,abs(value(x,y)-value(x-2,y)))
                    if contrast>=5 { score+=min(contrast,32) }
                }
                if score>best { best=score;edge=x }
            }
            return best>=190 ? CGFloat(edge)/k : nil
        }
        var result=[Finding]()
        let level:Risk=audience == .everyone ? .medium : .low
        func add(_ b:CGRect,_ kind:String,_ text:String,_ why:String) {
            let box=CGRect(x:b.minX/w,y:b.minY/h,width:b.width/w,height:b.height/h).intersection(unit)
            if !box.isEmpty {
                result.append(Finding(rect:box,text:text,kind:kind,risk:level,reason:why))
            }
        }
        var right=w, left:CGFloat=0
        if let r=member?.box {
            let below=rows.filter { $0.box.midY>r.maxY && $0.box.minX>r.minX-r.height && $0.box.minX<r.minX+7*r.height }
            if let edge=split(max(w*0.54,r.minX-5*r.height),r.minX), below.count>=2 {
                right=edge
                add(CGRect(x:edge,y:0,width:w-edge,height:h),"群成员区","右栏名单和头像（整区）","按群成员标题和名单位置划区，未逐个确认身份。")
            } else { right=max(w*0.53,r.minX-3*r.height) }
        }
        if list, let t=clock?.box, let edge=split(t.maxX,min(t.maxX+6*t.height,title?.box.minX ?? 0.55*w)),
           edge<0.56*w && edge<right-0.25*w {
            left=edge
            add(CGRect(x:0,y:0,width:left,height:h),"会话列表区","左栏会话名、预览、头像和导航（整区）","根据多行时间和分栏位置建议整区遮挡，包含未识别的小字。")
        }
        let center=rows.filter { $0.box.minX > left && $0.box.maxX < right && $0.box.midY>h*0.09 }
        var speakers=[Row]()
        for a in center where a.box.minX < left+0.42*(right-left) && a.box.width < 0.42*(right-left) && a.text.count<=28 {
            let b=a.box, f=b.height
            guard f*k>5, b.minX > 2*f, center.contains(where: { row in
                let c=row.box
                return c.midY-b.midY>1.1*f && c.midY-b.midY<5.7*f && c.height>=f*1.02 &&
                    c.minX-b.minX > -0.22*f && c.minX-b.minX<2.7*f
            }) else { continue }
            let y=Int(b.midY*k)
            let ground=value(Int((b.minX-0.55*f)*k),y)
            let contrast=(3...10).filter { n in
                let x=Int((b.minX-CGFloat(n)*0.55*f)*k)
                return abs(value(x,y)-ground)>18 && abs(value(x,y+Int(f*k*0.55))-ground)>18
            }
            let axis=Int((b.minX+f*0.3)*k)
            let below=Int((b.maxY+f*0.7)*k)
            let flatBubble=member != nil && left>0 && b.minX-left<2.2*f &&
                abs(value(axis,below)-ground)>10 && abs(value(axis+Int(4*f*k),below)-ground)>10
            // Reject lines already inside a filled message or quotation.
            let margin=value(Int((left+f*0.70)*k),y)
            let before=value(Int((b.minX-f*0.16)*k),y)
            let above=value(Int((b.minX+f*0.5)*k),Int((b.minY-f*0.14)*k))
            if (contrast.count>=2 || flatBubble) && (abs(before-margin)<9 || abs(above-margin)<9) {
                speakers.append(a)
            }
        }
        let matched=speakers.filter { a in speakers.contains { b in
            abs(a.box.midY-b.box.midY)>3*a.box.height && abs(a.box.minX-b.box.minX)<1.5*a.box.height
        }}
        if member == nil && matched.isEmpty {
            if left>0 && !groupTitle {
                let (icons,ok)=portraitChat(rows,image:image,audience:audience,panel:left)
                if ok && icons.contains(where:{$0.kind=="聊天头像"}) {
                    return (result+icons,true)
                }
            }
            return ([],groupTitle)
        }
        if let t=title, t.box.minX >= left, t.box.maxX<right, t.box.minX < left+0.48*(right-left) && (left>0 || !list) {
            add(t.box.insetBy(dx:-t.box.height*0.32,dy:-5),"群聊标题",t.text,"群名可能透露部门或业务关系。")
        }
        for speaker in matched {
            add(speaker.box.insetBy(dx:-6,dy:-4),"群聊发言人",speaker.text,"头像旁、气泡上方的小字。请核对正文引用与同名预览。")
        }
        let speakerNames=Set(matched.map{$0.text.trimmingCharacters(in:.whitespaces)})
        for row in center {
            guard let colon=row.text.firstIndex(where:{ "：:".contains($0) }) else { continue }
            let name=String(row.text[..<colon])
            guard speakerNames.contains(name),name.count>1 else {continue}
            let box=row.locate(NSRange(location:0,length:name.utf16.count))
            guard box.width<=row.box.width*0.95 else {continue}
            add(box.insetBy(dx:-3,dy:-3),"引用署名",name,"引文开头与发言人一致，核对后续正文。")
        }
        for row in rows where ((row.box.maxX<left && aligned.contains(where:{abs($0.box.midY-row.box.midY)<row.box.height*0.78})) || row.box==title?.box) &&
            has(row,#"^[\[【［][^\]】］]{2,28}[\]】］].{2,}"#) {
            add(row.box.insetBy(dx:-5,dy:-4),"客户／项目线索",row.text,"会话标题中的机构标签和项目可能相关，请确认是否获准公开。")
        }
        return (result,true)
    }
    // Work at source resolution in the strip below an incoming bubble.
    // A quote rule is a narrow, low-contrast vertical stroke with clear
    // gutters on both sides. Text alone (including a colon) never triggers it.
    static func quoteStrips(_ image:PixelImage, rows:[Row], items:[Finding], audience:Audience) -> ([Finding],[CGRect]) {
        let w=CGFloat(image.width), h=CGFloat(image.height)
        let icons=items.filter{$0.kind=="聊天头像"}.map{$0.rect}
        guard let left=icons.map({$0.midX}).min(), left<0.65 else {return ([],[])}
        var hits=[Finding](), checks=[CGRect]()
        func normalized(_ b:CGRect)->CGRect {
            CGRect(x:b.minX/w,y:b.minY/h,width:b.width/w,height:b.height/h).intersection(unit)
        }
        for icon in icons where abs(icon.midX-left)<icon.width*0.55 {
            let f=icon.height*h*0.88
            let origin=icon.maxX*w
            guard f>=20, f<600 else {continue}
            let next=icons.filter{$0.minY>icon.maxY && abs($0.midX-icon.midX)<icon.width}.map{$0.minY*h}.min() ?? h
            let begin=icon.maxY*h-0.16*f
            let region=CGRect(x:origin,y:begin,width:8.6*f,height:min(2.45*f,next-begin))
                .intersection(CGRect(x:0,y:0,width:w,height:h)).integral
            guard region.width>2*f, region.height>f*0.45, let crop=image.cg.cropping(to:region),
                  let ctx=try? Pixels.context(crop.width,crop.height),let data=ctx.data else {continue}
            let width=crop.width,height=crop.height
            ctx.draw(crop,in:CGRect(x:0,y:0,width:width,height:height))
            let p=data.assumingMemoryBound(to:UInt8.self)
            func lum(_ x:Int,_ y:Int)->Int {
                let j=y*ctx.bytesPerRow+x*4
                return (Int(p[j])+2*Int(p[j+1])+Int(p[j+2]))/4
            }
            let flank=max(3,Int(f*0.105))
            var best:(Int,Int,Int,Int)?
            for x in flank..<min(width-flank,Int(f*1.13)) {
                var start=0
                for y in 0...height {
                    if y<height {
                        let l=lum(x-flank,y),r=lum(x+flank,y)
                        let c=abs(lum(x,y)-l)
                        if abs(l-r)<8 && c>=9 && c<125 {continue}
                    }
                    let length=y-start
                    if length>=Int(f*0.32) && length<=Int(f*0.94) && length>(best?.2 ?? 0) {
                        best=(x,start,length,lum(x-flank,start+length/2))
                    }
                    start=y+1
                }
            }
            guard let (bar,top,length,bg)=best else {continue}
            let midY=region.minY+CGFloat(top+length/2)
            let x0=bar+flank, x1=min(width,x0+Int(7.4*f))
            let y0=max(0,top-length/10),y1=min(height,top+length+length/10)
            guard x1>x0 else {continue}
            let stripe=CGRect(x:region.minX+CGFloat(x0),y:region.minY+CGFloat(y0),width:CGFloat(x1-x0),height:CGFloat(y1-y0))
            let preceding=rows.contains { r in
                let dy=midY-r.box.midY
                return dy>f*0.48 && dy<3*f && r.box.minX>origin && r.box.minX<origin+f*1.95
            }
            guard preceding, !checks.contains(where:{$0.intersects(normalized(stripe))}),
                  !hits.contains(where:{$0.rect.intersects(normalized(stripe))}) else {continue}
            let line=rows.filter{abs($0.box.midY-midY)<CGFloat(length)*0.65 && $0.box.intersects(stripe)}
            let colonRead=line.contains{$0.text.contains(":") || $0.text.contains("：")}
            // Projection joins fragmented names. Only the two isolated, aligned
            // dots of a delimiter may terminate the mask before the quoted text.
            var spans=[Range<Int>](), start=x0
            for x in x0...x1 {
                if x<x1 && (y0..<y1).contains(where:{abs(lum(x,$0)-bg)>7}) {continue}
                if x>start {spans.append(start..<x)}
                start=x+1
            }
            guard let first=spans.first, first.lowerBound-x0<Int(f*0.7), spans.count>=2 else {continue}
            var cut:Int?
            for index in 1..<(spans.count-1) {
                let s=spans[index]
                if s.lowerBound-first.lowerBound>Int(f*4.6) {break}
                guard s.lowerBound-first.lowerBound>Int(f*0.18), s.count<=max(3,length/5),
                      s.lowerBound>spans[index-1].upperBound else {continue}
                var dots=[Range<Int>](), a=y0
                for y in y0...y1 {
                    if y<y1 && s.contains(where:{abs(lum($0,y)-bg)>12}) {continue}
                    if y>a {dots.append(a..<y)}
                    a=y+1
                }
                guard dots.count==2, dots.allSatisfy({$0.count<=max(3,length/5)}),
                      dots[1].lowerBound-dots[0].upperBound>=max(2,length/9),
                      dots[1].upperBound-dots[0].lowerBound>=length/3,
                      dots[1].upperBound-dots[0].lowerBound<=length*4/5 else {continue}
                let after=spans[index+1].lowerBound
                if !colonRead && (s.count<2 || after-s.upperBound<2) {continue}
                cut=(s.lowerBound+spans[index-1].upperBound)/2
                break
            }
            if let cut {
                let mask=CGRect(x:stripe.minX,y:stripe.minY,width:CGFloat(cut-x0),height:stripe.height)
                let rect=normalized(mask)
                if !items.contains(where:{$0.kind=="引用署名" && $0.rect.intersects(rect)}) {
                    hits.append(Finding(rect:rect,text:"竖线后的署名",kind:"引用署名",risk:audience == .everyone ? .medium:.low,
                        reason:"按引用竖线和冒号划定整段署名。请核对后面的引文。"))
                }
            } else {
                checks.append(normalized(stripe))
            }
        }
        return (hits,checks)
    }
    static func review(_ image: PixelImage, audience: Audience, words: [String]) throws -> Review {
        func recognize(_ languages: [String]) throws -> [VNRecognizedTextObservation] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = languages
            let handler = VNImageRequestHandler(cgImage: image.cg, orientation: .up)
            try handler.perform([request])
            return request.results ?? []
        }

        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        let supported = try probe.supportedRecognitionLanguages()
        let picks = ["zh-Hans", "en-US"].compactMap { prefix in supported.first(where: { $0 == prefix || $0.hasPrefix(prefix + "-") }) }
        guard picks.count == 2 else { throw EngineError.unsupportedLanguage }

        // The mixed-language model can confuse an ASCII filename fragment adjacent
        // to a solid black mask; the independent English pass reads the same pixels.
        let batches = [try recognize(picks), try recognize([picks[1]])]
        var findings: [Finding] = []
        var lines = 0
        var checkHeader = false
        var quoteChecks=[CGRect]()
        var groupItems=[Finding](), groupLayout=false
        for (pass,observations) in batches.enumerated() {
            let size = CGSize(width:image.width,height:image.height)
            func pixel(_ b: CGRect) -> CGRect {
                CGRect(x:b.minX*size.width,y:(1-b.maxY)*size.height,width:b.width*size.width,height:b.height*size.height)
            }
            let rows = observations.compactMap { observation -> Row? in
                guard let item = observation.topCandidates(1).first, !item.string.isEmpty else { return nil }
                let folded = item.string.precomposedStringWithCompatibilityMapping
                let text = folded.utf16.count == item.string.utf16.count ? folded : item.string
                return Row(text:text, box:pixel(observation.boundingBox)) { range in
                    let sub = Range(range,in:item.string)
                    return pixel(sub.flatMap { try? item.boundingBox(for:$0)?.boundingBox } ?? observation.boundingBox)
                }
            }
            if pass == 0 {
                let (contact,uncertain) = desktopChat(rows,image:image,audience:audience)
                checkHeader = uncertain
                (groupItems,groupLayout)=groupChat(rows,image:image,audience:audience)
                if !groupLayout { (groupItems,groupLayout)=portraitChat(rows,image:image,audience:audience) }
                let (quotes,checks)=quoteStrips(image,rows:rows,items:groupItems,audience:audience)
                groupItems += quotes
                quoteChecks=checks
                if let contact, !groupLayout || (groupItems.contains{$0.kind=="会话列表区"} && groupItems.contains{$0.kind=="聊天头像"} && !groupItems.contains{$0.kind=="群标题整行"}) { findings.append(contact) }
            }
            findings += scanRows(rows,size:size,audience:audience,words:words)
            lines = max(lines,rows.count)
        }
        findings.removeAll { $0.rect.isEmpty }
        findings.sort {
            if $0.risk != $1.risk { return $0.risk.rawValue > $1.risk.rawValue }
            if ($0.kind == "自定义词") != ($1.kind == "自定义词") { return $0.kind == "自定义词" }
            if $0.rect.width != $1.rect.width { return $0.rect.width > $1.rect.width }
            return $0.rect.minY < $1.rect.minY
        }
        var merged: [Finding] = []
        for h in findings {
            let duplicate = merged.firstIndex {
                if ($0.kind == "网址") != (h.kind == "网址") { return false }
                let intersection = $0.rect.intersection(h.rect)
                let a = $0.rect.width * $0.rect.height, b = h.rect.width * h.rect.height
                let overlap = intersection.width * intersection.height
                return !intersection.isNull && overlap >= 0.70 * min(a,b) &&
                    (($0.kind == h.kind && overlap >= 0.56 * max(a,b)) ||
                     ($0.risk.rawValue > h.risk.rawValue && overlap >= 0.75 * max(a,b)))
            }
            if let duplicate {
                for tail in h.tails where !merged[duplicate].tails.contains(tail) { merged[duplicate].tails.append(tail) }
                if merged[duplicate].kind == h.kind { merged[duplicate].rect = merged[duplicate].rect.union(h.rect) }
            } else {
                merged.append(h)
            }
        }
        let links = merged.filter { $0.kind == "网址" }
        merged.removeAll { hit in
            hit.kind == "路径" && links.contains { link in
                link.boxes.contains {
                    let common = $0.intersection(hit.rect)
                    return !common.isNull && common.width > hit.rect.width*0.85 && common.height > hit.rect.height*0.7
                }
            }
        }
        for item in groupItems where item.kind == "提及账号及昵称" {
            merged.removeAll { hit in
                hit.kind == "账号" && hit.text.hasPrefix("@") &&
                    item.rect.contains(CGPoint(x:hit.rect.midX,y:hit.rect.midY))
            }
        }
        merged += groupItems
        merged.sort {
            if $0.risk != $1.risk { return $0.risk.rawValue > $1.risk.rawValue }
            if $0.rect.minY != $1.rect.minY { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }
        return Review(findings: merged, lines: lines, languages: picks,checkHeader:checkHeader,groupLayout:groupLayout,quoteChecks:quoteChecks)
    }

}
let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
enum Pixels {
    static func localFile(_ url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw EngineError.notLocal }
    }
    static func read(_ url: URL) throws -> PixelImage {
        try localFile(url)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, options) else { throw EngineError.invalidImage }
        return try decode(src)
    }
    static func read(_ data: Data) throws -> PixelImage {
        guard data.count <= 64*1024*1024 else { throw EngineError.tooLarge }
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache:false] as CFDictionary) else { throw EngineError.invalidImage }
        return try decode(src)
    }
    private static func decode(_ src: CGImageSource) throws -> PixelImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let info = CGImageSourceCopyPropertiesAtIndex(src, 0, options) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { throw EngineError.invalidImage }
        guard w <= 16_384, h <= 16_384, w*h <= 40_000_000 else { throw EngineError.tooLarge }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        let decoded: CGImage?
        if orientation == 1 {
            decoded = CGImageSourceCreateImageAtIndex(src, 0, options)
        } else {
            decoded = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(w,h)
            ] as CFDictionary)
        }
        guard let decoded else { throw EngineError.invalidImage }
        return try self.render(PixelImage(cg: decoded), covers: [])
    }
    static func context(_ width: Int, _ height: Int) throws -> CGContext {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw EngineError.encodeFailed
        }
        return ctx
    }
    static func render(_ image: PixelImage, covers: [CGRect]) throws -> PixelImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let ctx = try context(image.width, image.height)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(full)
        ctx.interpolationQuality = .none
        ctx.draw(image.cg, in: full)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.setAllowsAntialiasing(false)
        for normalized in covers {
            let box = normalized.intersection(unit)
            guard !box.isEmpty, !box.isNull else { continue }
            let left = floor(box.minX*w), right = ceil(box.maxX*w)
            let bottom = h-ceil(box.maxY*h), top = h-floor(box.minY*h)
            ctx.fill(CGRect(x: left, y: bottom, width: right-left, height: top-bottom))
        }
        guard let output = ctx.makeImage() else { throw EngineError.encodeFailed }
        return PixelImage(cg: output)
    }
    static func write(_ image: PixelImage, at url: URL) throws {
        try localFile(url)
        guard url.pathExtension.lowercased() == "png" else { throw EngineError.wrongSuffix }
        let data = NSMutableData()
        guard let sink = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw EngineError.encodeFailed }
        CGImageDestinationAddImage(sink, image.cg, nil)
        guard CGImageDestinationFinalize(sink) else { throw EngineError.encodeFailed }
        // Never write over an existing path, including a user's source or a previous copy.
        try (data as Data).write(to: url, options: .withoutOverwriting)
    }
}
enum Fixtures {
    static let words = ["Amber Lantern", "琥珀灯塔"]
    static func fake(_ texts: [String] = [
        "MOCK SCREENSHOT   /   Rendering console",
        "File: autumn-preview.safetensors",
        #"Path: C:\MockStudio\Assets\Drafts"#,
        "Account: demo-operator",
        "Email: demo.operator@example.com",
        "Preset: Amber Lantern",
        "File: demo_v2-nsfw-preview.safetensors",
        "File: client-internal-demo",
        "File: secret-demo",
        "Host: 127.0.0.1:8080",
        "Model: flux-dev.safetensors",
        "账号：虚构用户    项目：琥珀灯塔"
    ]) throws -> PixelImage {
        let w = 1150, h = max(200, 70*texts.count + 14)
        let ctx = try Pixels.context(w,h)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        let latin = CTFontCreateWithName("Helvetica" as CFString,35,nil)
        let han = CTFontCreateWithName("PingFangSC-Regular" as CFString,33,nil)
        for (idx,s) in texts.enumerated() {
            let hasHan = s.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            let attr = NSAttributedString(string: s, attributes:[
                NSAttributedString.Key(kCTFontAttributeName as String): hasHan ? han : latin,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ])
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x:35,y:CGFloat(h - 58 - 70*idx))
            CTLineDraw(CTLineCreateWithAttributedString(attr),ctx)
        }
        guard let image = ctx.makeImage() else { throw EngineError.encodeFailed }
        return PixelImage(cg: image)
    }
}


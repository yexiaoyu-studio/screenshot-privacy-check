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
    var rect: CGRect  // Normalized top-left image coordinates.
    let text: String
    let kind: String
    let risk: Risk
    let reason: String
}
struct Review: Sendable {
    let findings: [Finding]
    let lines: Int
    let languages: [String]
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
        for observations in batches {
            var readable = 0
            for observation in observations {
                guard let item = observation.topCandidates(1).first, !item.string.isEmpty else { continue }
                readable += 1
                let normalized = item.string.precomposedStringWithCompatibilityMapping
                let useFold = normalized.utf16.count == item.string.utf16.count
                let line = useFold ? normalized : item.string
                for match in matches(line, audience: audience, words: words) {
                    let sub = Range(match.range, in: item.string)
                    let region = sub.flatMap { try? item.boundingBox(for: $0)?.boundingBox } ?? observation.boundingBox
                    let rect = CGRect(x: region.minX, y: 1-region.maxY, width: region.width, height: region.height)
                        .insetBy(dx: -5 / CGFloat(image.width), dy: -5 / CGFloat(image.height)).intersection(unit)
                    if rect.isNull || rect.isEmpty { continue }
                    findings.append(Finding(rect: rect, text: match.text, kind: match.kind, risk: match.risk, reason: match.reason))
                }
            }
            lines = max(lines, readable)
        }
        findings.sort {
            if $0.risk != $1.risk { return $0.risk.rawValue > $1.risk.rawValue }
            if ($0.kind == "自定义词") != ($1.kind == "自定义词") { return $0.kind == "自定义词" }
            if $0.rect.width != $1.rect.width { return $0.rect.width > $1.rect.width }
            return $0.rect.minY < $1.rect.minY
        }
        var merged: [Finding] = []
        for h in findings {
            let duplicate = merged.firstIndex {
                let intersection = $0.rect.intersection(h.rect)
                let a = $0.rect.width * $0.rect.height, b = h.rect.width * h.rect.height
                let overlap = intersection.width * intersection.height
                return !intersection.isNull && overlap >= 0.70 * min(a,b) &&
                    (($0.kind == h.kind && overlap >= 0.56 * max(a,b)) ||
                     ($0.risk.rawValue > h.risk.rawValue && overlap >= 0.75 * max(a,b)))
            }
            if let duplicate {
                if merged[duplicate].kind == h.kind { merged[duplicate].rect = merged[duplicate].rect.union(h.rect) }
            } else {
                merged.append(h)
            }
        }
        merged.sort {
            if $0.risk != $1.risk { return $0.risk.rawValue > $1.risk.rawValue }
            if $0.rect.minY != $1.rect.minY { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }
        return Review(findings: merged, lines: lines, languages: picks)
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
            let bottom = floor((1-box.maxY)*h), top = ceil((1-box.minY)*h)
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


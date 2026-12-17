import Foundation
import AppKit
import SwiftUI
import CoreText
import CryptoKit
import ImageIO

struct CheckError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
enum Verify {
    static func need(_ condition: @autoclosure ()->Bool,_ msg:String) throws {
        if !condition() { throw CheckError(message:msg) }
    }
    static func temporary() throws -> URL {
        let parent = FileManager.default.temporaryDirectory
        let url = parent.appendingPathComponent("privacy-synthetic-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return url
    }
    static func clean(_ folder:URL,_ files:[URL]) {
        for url in files where FileManager.default.fileExists(atPath:url.path) { try? FileManager.default.removeItem(at:url) }
        // POSIX rmdir will never recursively remove a file.
        _ = folder.path.withCString { rmdir($0) }
    }
    static func core() throws {
        let pairs: [(String,String,Risk,Risk)] = [
            ("demo_v2-nsfw-preview","敏感标签",.high,.high),
            ("demo-v2_n.s.f.w","敏感标签",.high,.high),
            ("secret-demo","保密标记",.high,.high),
            ("CLIENT - internal_demo","内部信息",.high,.medium),
            ("客户 内部","内部信息",.high,.medium),
            ("xx_星-光/E_c.h O","自定义词",.high,.high),
            ("AMBER-LANTERN","自定义词",.high,.high),
            (#"C:\MockStudio\Assets\Drafts"#,"路径",.medium,.low),
            (#"C:\Users\fictional\demo"#,"用户目录",.high,.medium),
            ("/Users/fictional/gallery","用户目录",.high,.medium),
            ("127.0.0.1:8787","本机地址",.low,.low),
            ("localhost","本机地址",.low,.low),
            ("192.168.44.22:5000","内网地址",.high,.medium),
            ("annual.pdf","文件名",.low,.low),
            ("model-v2.gguf","模型名",.low,.low),
            ("Qwen3-8B","模型名",.low,.low),
            ("demo-operator@example.org","邮箱",.high,.medium),
            ("用户名: demo123","账号",.high,.medium),
            ("api_key: ONLY_A_SAMPLE","访问凭据",.high,.high)
        ]
        for (line,kind,publicRisk,teamRisk) in pairs {
            for (audience,want) in [(Audience.everyone,publicRisk),(.team,teamRisk)] {
                let hits = Detector.matches(line,audience:audience,words:["琥珀灯塔","Amber Lantern","星光Echo"])
                try need(hits.contains { $0.kind == kind && $0.risk == want && !$0.reason.isEmpty }, "missing rule: \(line), \(audience.rawValue)")
                try need(!hits.contains { $0.risk.rawValue > want.rawValue }, "over-escalated: \(line)")
            }
        }
        try need(Detector.matches("secretary approved here",audience:.everyone,words:[]).isEmpty,"ordinary text escalated")
        try need(Detector.matches("Blue sky",audience:.everyone,words:[]).isEmpty,"ordinary text escalated")
        print("PASS \(pairs.count) rule fixtures x 2 audiences, plus neutral controls")
        let dir=try temporary(), original=dir.appendingPathComponent("synthetic.png"), partial=dir.appendingPathComponent("partial.png"), complete=dir.appendingPathComponent("complete.png")
        defer { clean(dir,[original,partial,complete]) }
        try Pixels.write(Fixtures.fake(),at:original)
        let before = SHA256.hash(data:try Data(contentsOf:original))
        let source = try Pixels.read(original)
        let publicReview = try Detector.review(source,audience:.everyone,words:Fixtures.words)
        let team = try Detector.review(source,audience:.team,words:Fixtures.words)
        for kind in ["敏感标签","内部信息","保密标记","邮箱","自定义词","账号","模型名","本机地址","路径"] {
            try need(publicReview.findings.contains {$0.kind == kind}, "OCR missed: \(kind); synthetic hits = \(publicReview.findings.map{$0.kind+":"+$0.text})")
        }
        try need(publicReview.findings.contains {$0.kind == "自定义词" && $0.text.contains("琥")}, "Chinese OCR keyword missed")
        try need(publicReview.high > team.high, "audience did not change risk")
        print("PASS Vision \(publicReview.languages.joined(separator:",")): \(publicReview.lines) lines, open \(publicReview.high)/\(publicReview.medium)/\(publicReview.low), team \(team.high)/\(team.medium)/\(team.low)")
        let textStart = NSAttributedString(string:"File: demo_v2-nsfw-",attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("Helvetica" as CFString,35,nil)
        ])
        let prefixEnd = 35+CTLineGetTypographicBounds(CTLineCreateWithAttributedString(textStart),nil,nil,nil)
        let x=CGFloat(prefixEnd)/CGFloat(source.width)
        let y=CGFloat(70*6+5)/CGFloat(source.height)
        let cover=CGRect(x:x,y:y,width:1-x,height:70/CGFloat(source.height))
        let email = publicReview.findings.filter {$0.kind == "邮箱"}.map(\.rect)
        try Pixels.write(Pixels.render(source,covers:email+[cover]),at:partial)
        let remainder = try Detector.review(Pixels.read(partial),audience:.everyone,words:Fixtures.words)
        try need(!remainder.findings.contains{$0.kind == "邮箱"},"email survived mask")
        try need(remainder.findings.contains{$0.kind == "敏感标签" && $0.risk == .high}, "masked suffix hid an otherwise visible prefix")
        print("PASS reopened partial PNG: hidden email and filename tail, sensitive prefix remains")
        let highRects = publicReview.findings.filter{$0.risk == .high}.map(\.rect)
        let out = try Pixels.render(source,covers:highRects)
        do { try Pixels.write(out,at:original); throw CheckError(message:"original can be overwritten") }
        catch let fault as CheckError {throw fault}
        catch {}
        try Pixels.write(out,at:complete)
        let decoded=try Pixels.read(complete)
        let review=try Detector.review(decoded,audience:.everyone,words:Fixtures.words)
        try need(review.high == 0 && review.lines > 0,"decoded complete PNG still risky; \(review.findings.filter{$0.risk == .high}.map{$0.text})")
        try need(review.findings.contains{$0.kind == "本机地址"} && review.findings.contains{$0.kind == "模型名"},"neutral controls removed")
        try need(decoded.width == source.width && decoded.height == source.height, "PNG dimensions changed")
        let after = SHA256.hash(data:try Data(contentsOf:original))
        try need(before == after,"source bytes changed")
        func sample(_ img:PixelImage,_ x:Int,_ y:Int) throws -> [UInt8] {
            let crop=img.cg.cropping(to:CGRect(x:x,y:y,width:1,height:1))
            guard let crop else { throw CheckError(message:"invalid sample position") }
            var rgba=[UInt8](repeating:0,count:4)
            try rgba.withUnsafeMutableBytes { bytes in
                guard let ctx=CGContext(data:bytes.baseAddress,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
                    space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw EngineError.encodeFailed }
                ctx.draw(crop,in:CGRect(x:0,y:0,width:1,height:1))
            }
            return rgba
        }
        for r in highRects {
            let pixels = try sample(decoded,Int(r.midX*CGFloat(decoded.width)),Int(r.midY*CGFloat(decoded.height)))
            try need(pixels == [0,0,0,255],"cover is not opaque black or coordinates are wrong: \(pixels)")
        }
        let corner=try sample(decoded,0,0), reference=try sample(source,0,0)
        try need(corner == reference && corner == [255,255,255,255],"uncovered pixel changed")
        print("PASS reopened full PNG: 0 high findings; SHA-256 unchanged, overwrite blocked, original dimensions, black mask and unmasked pixels")
        let noText=try Detector.review(Fixtures.fake([]),audience:.everyone,words:[])
        let noRisk=try Detector.review(Fixtures.fake(["A quiet summer morning"]),audience:.everyone,words:[])
        try need(noText.lines == 0 && noText.findings.isEmpty, "blank fixture should have no text")
        try need(noRisk.lines > 0 && noRisk.findings.isEmpty, "neutral fixture should have OCR but no matches")
        print("PASS blank vs. OCR-readable neutral image")
    }
    @MainActor static func clipboard(_ model:ReviewModel, at neutralURL:URL) async throws {
        // Deliberately never reference NSPasteboard.general in tests.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editable = NSTextView(frame:.zero)
        let field = NSTextField(frame:.zero)
        let handler = PasteShortcutBridge.Filter.shouldImport
        try need(handler("V",.command,true,false,nil),"main-window Command-V should paste an image")
        try need(!handler("v",.command,true,false,editable),"native text editor paste must not be intercepted")
        try need(!handler("v",.command,true,false,field),"text field paste must not be intercepted")
        try need(!handler("v",.command,true,true,nil),"modal save panel paste must not be intercepted")
        try need(!handler("v",.command,false,false,nil),"paste in another window must not be intercepted")
        try need(!handler("v",[.command,.shift],true,false,nil),"alternate paste shortcut must not be intercepted")
        try need(board.setString("Only fictional text",forType:.string),"fixture pasteboard write failed")
        model.paste(from:board)
        try need(model.clipboardNotice?.contains("没有可用的图片") == true,"clipboard without image gives no explanation")
        try need(model.image?.width == 1150 && model.card.tone == .pass,"empty clipboard cleared an existing review")
        model.words = "Blue Star"
        let data = try Data(contentsOf:neutralURL)
        board.clearContents()
        try need(board.setData(data,forType:.png),"PNG pasteboard fixture failed")
        model.paste(from:board); await model.awaitCurrent()
        try need(model.error == nil && model.label == "剪贴板图片" && model.card.tone == .pass,"pasting PNG did not scan")
        try need(model.words == "Blue Star","pasting image lost the current custom keywords")
        board.clearContents()
        let virtualPicture = try Fixtures.fake(["A quiet summer morning"])
        let bitmap = NSBitmapImageRep(cgImage:virtualPicture.cg)
        guard let tiff = bitmap.tiffRepresentation else {throw CheckError(message:"can't create TIFF fixture")}
        try need(board.setData(tiff,forType:.tiff),"TIFF pasteboard fixture failed")
        model.paste(from:board); await model.awaitCurrent()
        try need(model.error == nil && model.label == "剪贴板图片" && model.review?.lines == 1,"pasting TIFF did not scan")
        board.clearContents()
        try need(board.writeObjects([neutralURL as NSURL]),"Finder URL fixture failed")
        model.paste(from:board); await model.awaitCurrent()
        try need(model.error == nil && model.label == "neutral.png" && model.card.tone == .pass,"Finder file clipboard did not open")
        board.clearContents()
        let bad = neutralURL.deletingPathExtension().appendingPathExtension("txt")
        try need(board.writeObjects([bad as NSURL]),"non-image fixture failed")
        model.paste(from:board)
        try need(model.clipboardNotice?.contains("不是可用的图片") == true, "copied non-image file not handled distinctly")
        try need(model.image != nil, "invalid clipboard erased the current image")
        print("PASS isolated pasteboard: text notice, PNG, TIFF, Finder image URL, non-image file; Command-V routes only on app canvas, not text inputs/modal/other windows")
    }
    @MainActor static func ui() async throws {
        let dir=try temporary()
        let neutralURL=dir.appendingPathComponent("neutral.png")
        let blankURL=dir.appendingPathComponent("blank.png")
        let exportURL=dir.appendingPathComponent("export.png")
        defer { clean(dir,[neutralURL,blankURL,exportURL]) }
        let model=ReviewModel()
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1070,height:685),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        let host=NSHostingView(rootView:PrivacyWindow(model:model))
        window.contentView=host
        window.isReleasedWhenClosed=false
        defer { window.orderOut(nil); window.close() }
        try need(model.card.title=="尚未开始检查","idle feedback missing")
        try Pixels.write(Fixtures.fake(["A quiet summer morning"]),at:neutralURL)
        model.open(neutralURL)
        try need(model.card.tone == .progress,"busy feedback missing")
        await model.awaitCurrent()
        try need(model.card.tone == .pass && model.review?.lines == 1,"no-risk sidebar state missing")
        host.layoutSubtreeIfNeeded()
        try await clipboard(model,at:neutralURL)
        try need(host.fittingSize.width >= 800 && host.fittingSize.height >= 500,"native host did not lay out")
        if let proof = ProcessInfo.processInfo.environment["PRIVACY_SYNTHETIC_PREVIEW"] {
            let capture=URL(fileURLWithPath:proof)
            try Pixels.localFile(capture)
            if let buffer=host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                host.cacheDisplay(in:host.bounds,to:buffer)
                if let png=buffer.representation(using:.png,properties:[:]) { try png.write(to:capture,options:.withoutOverwriting) }
            }
        }
        model.dismissClipboardNotice()
        model.addManual(CGRect(x:0.005,y:0.005,width:0.02,height:0.02))
        try need(model.stale && model.mayExport,"manual mask did not affect state")
        model.preview()
        await model.awaitCurrent()
        try need(model.basis == .preview && model.card.title.contains("未发现明显残留风险"), "no-risk preflight state missing")
        model.export(exportURL)
        await model.awaitCurrent()
        try need(model.basis == .exported && model.exportLabel == "export.png" && model.card.title.contains("未发现明显残留风险"), "no-risk export state missing")
        model.open(exportURL); await model.awaitCurrent()
        try need(model.card.tone == .pass,"opening a redacted image did not complete")
        try Pixels.write(Fixtures.fake([]),at:blankURL)
        model.open(blankURL); await model.awaitCurrent()
        try need(model.card.title.contains("未识别到文字") && model.card.tone == .caution,"absence of OCR results looks safe")
        model.open(dir.appendingPathComponent("absent.png")); await model.awaitCurrent()
        try need(model.card.tone == .danger && model.error != nil,"load failure state missing")
        model.demo(); await model.awaitCurrent()
        guard let a=model.review?.findings.first else {throw CheckError(message:"demo findings missing")}
        model.toggle(a); try need(model.selected(a),"toggle did not select")
        model.toggle(a); try need(!model.selected(a),"toggle did not clear")
        let high=model.review!.high
        model.audience = .team; model.scanOriginal(); await model.awaitCurrent()
        try need(model.review!.high < high,"team state did not rerun")
        model.maskHitLevels { $0 == .high }; try need(!model.masks.isEmpty,"must-mask control failed")
        model.words += ",Blue Star";model.markChanged()
        try need(!model.mayExport && model.dirty,"dirty review should not export")
        model.clear();try need(model.image == nil && model.words.isEmpty && model.masks.isEmpty,"clear did not remove state")
        print("PASS native SwiftUI host: visible statuses for idle, checking, no matches, preview/export no residual, no text and errors; drawing/selection model, recipient switch and reset")
    }
}


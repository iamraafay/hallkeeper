import CoreGraphics
import WebKit
import XCTest

@MainActor final class ProbeTests: XCTestCase {
    func testCanvas() async throws {
        let browser = Browser(CGSize(width: 390, height: 800))
        defer { browser.close() }
        browser.view.loadHTMLString("<canvas id=c></canvas>", baseURL: URL(string: "http://127.0.0.1")!)
        try await Task.sleep(for: .seconds(2))
        for (name, script) in [
            ("toBlob", "const k=document.createElement('canvas');k.width=40;k.height=80;k.getContext('2d').fillRect(0,0,20,20);window.b=await new Promise(r=>k.toBlob(r,'image/jpeg'));return 'size '+b?.size"),
            ("bitmap", "window.i=await createImageBitmap(b);return i.width+'x'+i.height"),
            ("draw", "const c=document.getElementById('c');c.width=40;c.height=80;c.getContext('2d').drawImage(i,0,0);return 'drawn'"),
            ("read", "return String(document.getElementById('c').getContext('2d').getImageData(0,0,1,1).data)"),
            ("visible", "return document.visibilityState+' '+devicePixelRatio+' '+('timeout' in AbortSignal)"),
        ] {
            let began = Date()
            let text = await withTaskGroup(of: String.self) { group in
                group.addTask { @MainActor in do { return "\(try await browser.view.callAsyncJavaScript(script, contentWorld: .page) ?? "nil")" } catch { return "ERROR \((error as NSError).userInfo)" } }
                group.addTask { try? await Task.sleep(for: .seconds(8)); return "HUNG" }
                let first = await group.next()!; group.cancelAll(); return first
            }
            print("PROBE", name, text, Date().timeIntervalSince(began))
        }
    }
}

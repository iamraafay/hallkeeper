import CoreImage
import WebKit
import XCTest

@MainActor final class ProbeTests: XCTestCase {
    func testCanvas() async throws {
        let image = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 780, height: 1600))
        let data = CIContext().jpegRepresentation(of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [:])!
        print("PROBE jpeg", data.count)
        for plain in [false, true] {
            let browser = Browser(CGSize(width: 390, height: 800))
            defer { browser.close() }
            if plain {
                for key in ["canvasUsesAcceleratedDrawing", "acceleratedDrawingEnabled", "useGPUProcessForCanvasRenderingEnabled"] {
                    let name = "_set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
                    let can = browser.view.configuration.preferences.responds(to: NSSelectorFromString(name))
                    print("PROBE can", key, can)
                    if can { browser.view.configuration.preferences.setValue(false, forKey: key) }
                }
            }
            browser.view.loadHTMLString("<canvas id=c></canvas>", baseURL: URL(string: "http://127.0.0.1")!)
            try await Task.sleep(for: .seconds(2))
            for (name, script) in [
                ("bitmap", "const a=Uint8Array.from(atob('\(data.base64EncodedString())'),c=>c.charCodeAt(0));window.i=await createImageBitmap(new Blob([a],{type:'image/jpeg'}));return i.width+'x'+i.height"),
                ("draw", "window.c=document.getElementById('c');c.width=i.width;c.height=i.height;c.getContext('2d').drawImage(i,0,0);return 'drawn'"),
                ("read", "return String(c.getContext('2d').getImageData(0,0,1,1).data)"),
                ("often", "const k=document.createElement('canvas');k.width=780;k.height=1600;const x=k.getContext('2d',{willReadFrequently:true});x.drawImage(i,0,0);return String(x.getImageData(0,0,1,1).data)"),
                ("small", "const k=document.createElement('canvas');k.width=1;k.height=1;const x=k.getContext('2d');x.drawImage(c,0,0,1,1);return String(x.getImageData(0,0,1,1).data)"),
            ] {
                let began = Date()
                let text = await withTaskGroup(of: String.self) { group in
                    group.addTask { @MainActor in do { return "\(try await browser.view.callAsyncJavaScript(script, contentWorld: .page) ?? "nil")" } catch { return "ERROR \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)" } }
                    group.addTask { try? await Task.sleep(for: .seconds(8)); return "HUNG" }
                    let first = await group.next()!; group.cancelAll(); return first
                }
                print("PROBE", plain, name, text, Date().timeIntervalSince(began))
            }
        }
    }
}

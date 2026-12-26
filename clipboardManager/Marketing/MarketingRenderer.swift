//
//  MarketingRenderer.swift
//  clipboardManager
//
//  DEBUG-only. Renders the real panel views with sample data to PNG stills and
//  animated GIFs (via ImageIO). Liquid Glass can't be sampled offline, so the
//  views draw a frosted stand-in (see `PanelGlass`). Triggered by
//  MAHMUT_RENDER_MARKETING=1; output lands in the app's tmp/marketing folder.
//

#if DEBUG
import AppKit
import ComposableArchitecture
import ImageIO
import StoreKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum MarketingRenderer {
    struct Still {
        var name: String
        var size: CGSize
        var scale: CGFloat
        var view: AnyView
    }

    struct Frame {
        var view: AnyView
        var delay: Double
    }

    struct Animation {
        var name: String
        var size: CGSize
        var frames: [Frame]
    }

    static func renderAll(to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let scenes = MarketingScenes()
        var manifest: [String] = []
        for still in scenes.stills() {
            if write(still, to: directory) { manifest.append("\(still.name).png  \(Int(still.size.width * still.scale))×\(Int(still.size.height * still.scale))") }
        }
        for animation in scenes.animations() {
            if writeGIF(animation, to: directory) { manifest.append("\(animation.name).gif  \(Int(animation.size.width))×\(Int(animation.size.height))  \(animation.frames.count) frames") }
        }
        try? manifest.joined(separator: "\n").write(to: directory.appending(path: "manifest.txt"), atomically: true, encoding: .utf8)
    }

    /// Design-review stills only, into `directory` (MAHMUT_RENDER_DESIGN=1).
    static func renderDesignReview(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // MAHMUT_RENDER_ONLY picks one half: "stills" or "windows".
        let only = ProcessInfo.processInfo.environment["MAHMUT_RENDER_ONLY"]
        if only != "windows" { for still in MarketingScenes().designReview() { _ = write(still, to: directory) } }
        guard only != "stills" else { return }
        for (name, size, view) in MarketingScenes().windowReview() {
            snapshot(name, size: size, view, dark: true, to: directory)
            // Light mode for real windows; the panel sits on a wallpaper either way.
            if !name.hasPrefix("panel"), !name.hasPrefix("queue") { snapshot(name, size: size, view, dark: false, to: directory) }
        }
    }

    /// The paywall with the price the App Store really returns, as the active window
    /// (MAHMUT_STORE_TEST=1 on a signed build). Doubles as the App Review screenshot.
    static func renderStorePaywall(to directory: URL) async -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let found = try? await StoreKit.Product.products(for: ["com.walhallaa.clipboardManager.pro"])
        print("     StoreKit returns: \(found.map { $0.map { "\($0.id) \($0.displayPrice)" }.joined() } ?? "an error")")
        let price: String
        do { price = try await PurchasesClient.liveValue.price() } catch {
            print("FAIL price: \(error)")
            return false
        }
        print("ok   price from the App Store: \(price)")
        var pro: Bool?
        for await value in PurchasesClient.liveValue.entitlement() { pro = value; break }
        print("ok   entitlement answers: \(pro.map(String.init) ?? "nothing")")
        let store = Store(initialState: PaywallFeature.State(price: price)) { PaywallFeature() } withDependencies: { $0.purchases = .previewValue }
        NSApp.setActivationPolicy(.regular)
        snapshot("paywall-live", size: CGSize(width: 640, height: 640), AnyView(PaywallView(store: store)), dark: true, active: true, to: directory)
        return true
    }

    /// Real windows, captured as the window server draws them: glass, lists and
    /// controls included. They open behind everything else, and only this app's
    /// own windows are read, which needs no permission.
    private static func snapshot(_ name: String, size: CGSize, _ view: AnyView, dark: Bool, active: Bool = false, to directory: URL) {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentViewController = NSHostingController(rootView: view)
        window.setFrameOrigin(CGPoint(x: 40, y: 60))
        if active {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderBack(nil)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1.1))
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue(),
           let data = ImageCoding.encodePNG(image) {
            try? data.write(to: directory.appending(path: "window-\(name)-\(dark ? "dark" : "light").png"))
        }
        window.orderOut(nil)
    }

    private static func write(_ still: Still, to directory: URL) -> Bool {
        guard let image = render(still.view, size: still.size, scale: still.scale),
              let data = ImageCoding.encodePNG(image)
        else { return false }
        do {
            try data.write(to: directory.appending(path: still.name + ".png"), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func writeGIF(_ animation: Animation, to directory: URL) -> Bool {
        let url = directory.appending(path: animation.name + ".gif")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, animation.frames.count, nil) else {
            return false
        }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for frame in animation.frames {
            guard let image = render(frame.view, size: animation.size, scale: 1) else { continue }
            let properties = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: frame.delay,
                    kCGImagePropertyGIFUnclampedDelayTime: frame.delay,
                ],
            ] as CFDictionary
            CGImageDestinationAddImage(destination, image, properties)
        }
        return CGImageDestinationFinalize(destination)
    }

    private static func render(_ view: AnyView, size: CGSize, scale: CGFloat) -> CGImage? {
        withDependencies {
            $0.clipboardStore = MarketingScenes.storeClient
            $0.imageLoader = .previewValue
        } operation: {
            let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
            renderer.proposedSize = ProposedViewSize(size)
            renderer.scale = scale
            renderer.isOpaque = true
            return renderer.cgImage
        }
    }
}
#endif

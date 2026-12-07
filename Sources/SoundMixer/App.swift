import AppKit
import CoreAudio
import ServiceManagement
import SwiftUI

@main
struct SoundMixerApp: App {
    @NSApplicationDelegateAdaptor(StatusBarController.self) private var statusBar

    init() {
        let args = CommandLine.arguments
        if args.contains("--list") {
            SelfTest.run()
            exit(0)
        }
        if args.contains("--register-login-item") {
            // Registers this copy of the app as a login item (same as the "开机自动启动" switch).
            do {
                try SMAppService.mainApp.register()
                print("login item: \(SMAppService.mainApp.status == .enabled ? "enabled" : "status \(SMAppService.mainApp.status.rawValue)")")
            } catch {
                print("login item FAILED: \(error)")
            }
            exit(0)
        }
        if args.contains("--unregister-login-item") {
            do {
                try SMAppService.mainApp.unregister()
                print("login item: removed")
            } catch {
                print("login item unregister FAILED: \(error)")
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--readme-image"), i + 1 < args.count {
            MainActor.assumeIsolated {
                GlassConfig.plainForRendering = true
                let mixer = Mixer(demo: true)
                let panel = NSHostingView(rootView: MixerView(previewExpanded: "demo.Safari").environmentObject(mixer))
                panel.frame.size = panel.fittingSize
                Showcase.render(.init(
                    title: "SoundMixer",
                    tagline: "Per-app volume, EQ and audio routing for your Mac's menu bar.",
                    bullets: ["Volume for every app, from mute up to a 400 % boost",
                              "Send any app to its own output device",
                              "10-band equalizer with presets, per app",
                              "Switch output / input devices in one click",
                              "No audio driver or kernel extension needed"],
                    colors: (NSColor(red: 0.23, green: 0.12, blue: 0.66, alpha: 1), NSColor(red: 0.18, green: 0.66, blue: 1, alpha: 1)),
                    icon: NSImage(contentsOfFile: "Icon/icon_1024.png") ?? NSApp.applicationIconImage,
                    panel: panel), to: args[i + 1])
            }
            exit(0)
        }
        if args.contains("--size-test") {
            MainActor.assumeIsolated { SelfTest.sizes() }
            exit(0)
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            MainActor.assumeIsolated { SelfTest.snapshot(to: args[i + 1]) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--tap-test"), i + 1 < args.count, let pid = pid_t(args[i + 1]) {
            let gain = i + 2 < args.count ? Float(args[i + 2]) ?? 0 : 0
            SelfTest.tapTest(pid: pid, gain: gain)
            exit(0)
        }
    }

    var body: some Scene {
        // The menu-bar UI lives in StatusBarController (an NSPopover); SwiftUI needs at least one scene.
        Settings { EmptyView() }
    }
}

/// Menu-bar icon + a transparent floating panel under it (like Control Center on macOS 26): only the
/// glass cards are visible, the panel follows their height, and it closes on an outside click or Esc.
@MainActor
final class StatusBarController: NSObject, NSApplicationDelegate {
    private final class GlassPanel: NSPanel {
        override var canBecomeKey: Bool { true }   // pickers and menus inside need key status
    }

    private var statusItem: NSStatusItem!
    private var mixer: Mixer!
    private var panel: GlassPanel!
    private var contentHeight: CGFloat = 400
    private var monitors: [Any] = []
    private var isShown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        mixer = Mixer()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.image
        statusItem.button?.setAccessibilityLabel("SoundMixer")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)

        panel = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: Style.width, height: contentHeight),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                     // the glass cards cast their own shadows
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false

        // The SwiftUI content reports its natural height; the panel resizes to it (top edge fixed).
        let root = MixerView()
            .environmentObject(mixer)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] h in self?.resize(to: h) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host

        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    /// Where the panel goes for a given height: right under the menu-bar icon, kept on screen.
    private func frame(height: CGFloat) -> NSRect {
        guard let button = statusItem.button, let win = button.window, let screen = win.screen ?? NSScreen.main else {
            return NSRect(x: 0, y: 0, width: Style.width, height: height)
        }
        let b = win.convertToScreen(button.convert(button.bounds, to: nil))
        let vf = screen.visibleFrame
        let x = min(max(b.midX - Style.width / 2, vf.minX + 6), vf.maxX - Style.width - 6)
        let top = min(b.minY - 2, vf.maxY)
        let h = min(height, top - vf.minY - 6)
        return NSRect(x: x, y: top - h, width: Style.width, height: h)
    }

    private func resize(to height: CGFloat) {
        guard abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        guard isShown else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1) // quick, soft landing
            panel.animator().setFrame(frame(height: contentHeight), display: true)
        }
    }

    @objc private func toggle() { isShown ? hide() : show() }

    private func show() {
        isShown = true
        var start = frame(height: contentHeight)
        start.origin.y += 8 // drops in from the menu bar
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame(height: contentHeight), display: true)
            panel.animator().alphaValue = 1
        }
        // Close on a click outside our app, or Esc.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            if e.keyCode == 53 { MainActor.assumeIsolated { self?.hide() }; return nil }
            return e
        }) { monitors.append(m) }
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        let p = panel!
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 0
        }, completionHandler: { if !self.isShown { p.orderOut(nil) } })
    }
}

/// Three faders at different heights, matching the app icon. A template image, so macOS
/// tints it like its own menu-bar icons (dark/light menu bar, highlighted state).
enum MenuBarIcon {
    static func draw(size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let u = size / 18 // drawn on an 18 pt grid
            let xs: [CGFloat] = [3.5, 9, 14.5]
            let knobs: [CGFloat] = [10, 6.3, 11.7] // same pattern as the app icon: mid, low, high
            NSColor.black.setFill()
            for (x, k) in zip(xs, knobs) {
                NSBezierPath(roundedRect: NSRect(x: (x - 0.75) * u, y: 2 * u, width: 1.5 * u, height: 14 * u),
                             xRadius: 0.75 * u, yRadius: 0.75 * u).fill()
                // Cut a small gap around the knob so it reads clearly at 18 pt.
                let knob = NSRect(x: (x - 2.5) * u, y: (k - 1.6) * u, width: 5 * u, height: 3.2 * u)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(roundedRect: knob.insetBy(dx: -1 * u, dy: -1 * u), xRadius: 2.6 * u, yRadius: 2.6 * u).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(roundedRect: knob, xRadius: 1.6 * u, yRadius: 1.6 * u).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    static let image = draw(size: 18)
}

/// `SoundMixer --list` prints what the app sees, without touching any audio.
enum SelfTest {
    static func run() {
        let devs = Devices.all()
        let dOut = Devices.defaultDevice(input: false)
        let dIn = Devices.defaultDevice(input: true)
        print("Output devices:")
        for d in devs where d.outputChannels > 0 { print("  \(d.id == dOut ? "*" : " ") \(d.name) [\(d.outputChannels) ch]") }
        print("Input devices:")
        for d in devs where d.inputChannels > 0 { print("  \(d.id == dIn ? "*" : " ") \(d.name) [\(d.inputChannels) ch]") }
        print("Main volume: \(Devices.volume(dOut).map { String(format: "%.0f%%", $0 * 100) } ?? "n/a")")
        print("Audio apps:")
        for g in Processes.groups() {
            print("  \(g.isPlaying ? "▶" : " ") \(g.name)  (\(g.id), \(g.processIDs.count) process\(g.processIDs.count == 1 ? "" : "es"))")
        }
    }

    /// `SoundMixer --size-test`: measures the popover's content size for a few states (demo data).
    @MainActor static func sizes() {
        func measure(_ name: String, apps: Int, expanded: String?) -> CGFloat {
            let mixer = Mixer(demo: true)
            mixer.demoKeepApps(apps)
            let host = NSHostingController(rootView: MixerView(liveExpanded: expanded).environmentObject(mixer))
            host.sizingOptions = [.preferredContentSize]
            let win = NSWindow(contentViewController: host)
            win.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            win.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8)) // let the list measure itself
            let h = host.preferredContentSize.height
            print(String(format: "  %-28@ %4.0f × %4.0f pt", name as NSString, host.preferredContentSize.width, h))
            win.orderOut(nil)
            return h
        }
        let none = measure("no apps", apps: 0, expanded: nil)
        let four = measure("4 apps", apps: 4, expanded: nil)
        let open = measure("4 apps, Safari expanded", apps: 4, expanded: "demo.Safari")
        let ok = none < four && four < open && open - four > 150
        print(ok ? "PASS: panel height follows its content" : "FAIL")
    }

    /// `SoundMixer --snapshot <dir>`: renders the panel (light + dark) to PNGs, for checking the layout.
    @MainActor static func snapshot(to dir: String) {
        // Menu-bar icon preview at 8× on light and dark bars.
        for (name, bg, fg) in [("menubar-light", NSColor(white: 0.92, alpha: 1), NSColor.black),
                               ("menubar-dark", NSColor(white: 0.15, alpha: 1), NSColor.white)] {
            let big: CGFloat = 144
            let icon = MenuBarIcon.draw(size: big)
            let out = NSImage(size: NSSize(width: big + 32, height: big + 32), flipped: false) { r in
                bg.setFill(); r.fill()
                let tinted = NSImage(size: icon.size, flipped: false) { ir in
                    icon.draw(in: ir); fg.set(); ir.fill(using: .sourceAtop); return true
                }
                tinted.draw(in: NSRect(x: 16, y: 16, width: big, height: big))
                return true
            }
            if let tiff = out.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
        let mixer = Mixer()
        for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let view = MixerView(previewExpanded: mixer.visibleApps.first?.id)
                .environmentObject(mixer)
                .background(scheme == .dark ? Color(white: 0.17) : Color(white: 0.93))
                .environment(\.colorScheme, scheme)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("panel-\(name).png"))
                print("wrote panel-\(name).png \(img.size)")
            }
        }
    }

    /// `SoundMixer --tap-test <pid> [gain]`: taps one process for 3 s at the given gain and reports levels.
    static func tapTest(pid: pid_t, gain: Float) {
        let ids = Processes.list().filter { $0.pid == pid }.map(\.objectID)
        guard !ids.isEmpty else { print("FAIL: pid \(pid) has no audio process object"); return }
        let dOut = Devices.defaultDevice(input: false)
        guard let uid = Devices.all().first(where: { $0.id == dOut })?.uid else { print("FAIL: no default output"); return }
        let dsp = DSPState()
        dsp.targetGain = gain
        do {
            let tap = try AppTap(name: "selftest", processIDs: ids, outputUID: uid, dsp: dsp)
            dsp.setEQ(gains: EQ.presets[1].gains, enabled: true, sampleRate: tap.sampleRate)
            RunLoop.main.run(until: Date().addingTimeInterval(3))
            print(String(format: "OK: rate=%.0f callbacks=%d inputPeak=%.4f outputPeak=%.4f gain=%.2f",
                         tap.sampleRate, dsp.callbackCount, dsp.inputPeak, dsp.outputPeak, gain))
            tap.stop()
        } catch {
            print("FAIL: \(error)")
        }
    }
}

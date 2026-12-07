import AppKit
import CoreAudio
import SwiftUI

// Control Center–style panel (macOS 26): separate floating Liquid Glass cards for volume, output,
// input and apps, in a transparent panel, so the desktop refracts through each card.

enum Style {
    static let width: CGFloat = 330
    static let outer: CGFloat = 8          // transparent margin around the cards (room for their shadows)
    static let cardGap: CGFloat = 10
    static let cardRadius: CGFloat = 24
    static let header = Font.system(size: 11, weight: .semibold)
    static let row = Font.system(size: 13)
    static let rowHover = Color.primary.opacity(0.07)
    static let track = Color.primary.opacity(0.12)
    /// The app list grows with its content up to this height, then scrolls.
    static var maxListHeight: CGFloat { max(260, (NSScreen.main?.visibleFrame.height ?? 900) - 420) }
    /// Spring for expanding / collapsing rows: opens a little past its size and settles (liquid-glass "Part").
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.74)
}

struct MixerView: View {
    @EnvironmentObject var mixer: Mixer
    @State private var expanded: String?
    @State private var listHeight: CGFloat = 0
    /// Snapshot mode only: render without a ScrollView and with one row expanded.
    private let previewExpanded: String?
    private let isPreview: Bool

    init(previewExpanded: String? = nil) {
        self.previewExpanded = previewExpanded
        self.isPreview = previewExpanded != nil
        _expanded = State(initialValue: previewExpanded)
    }

    /// Live layout (with the self-sizing list) but one row already open — for the size test.
    init(liveExpanded: String?) {
        self.previewExpanded = nil
        self.isPreview = false
        _expanded = State(initialValue: liveExpanded)
    }

    var body: some View {
        GlassGroup {
            VStack(spacing: Style.cardGap) {
                VStack(alignment: .leading, spacing: 10) {
                    titleBar
                    CapsuleSlider(value: Binding(get: { Double(mixer.masterVolume ?? 0) },
                                                 set: { mixer.setMasterVolume(Float($0)) }),
                                  icon: volumeSymbol(mixer.masterVolume ?? 0), height: 28)
                        .disabled(mixer.masterVolume == nil)
                        .opacity(mixer.masterVolume == nil ? 0.4 : 1)
                }
                .card()

                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader("输出")
                    ForEach(mixer.outputDevices) { d in
                        DeviceRow(device: d, selected: d.id == mixer.defaultOutput) { mixer.setDefaultOutput(d.id) }
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader("输入")
                    ForEach(mixer.inputDevices) { d in
                        DeviceRow(device: d, selected: d.id == mixer.defaultInput) { mixer.setDefaultInput(d.id) }
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader("应用", trailing: mixer.showAllApps ? "包括系统进程" : nil)
                    appList
                }
                .card()
            }
        }
        .padding(Style.outer)
        .frame(width: Style.width)
    }

    private var titleBar: some View {
        HStack {
            Text("声音").font(.system(size: 13, weight: .semibold))
            Spacer()
            Menu {
                Toggle("显示系统进程", isOn: $mixer.showAllApps)
                Toggle("开机自动启动", isOn: Binding(get: { mixer.launchAtLogin }, set: { mixer.launchAtLogin = $0 }))
                Divider()
                Button("退出 SoundMixer") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 15))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    @ViewBuilder private var appList: some View {
        let apps = mixer.visibleApps
        if apps.isEmpty {
            Text("暂时没有 App 使用音频")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 14)
        } else if isPreview {
            rows(apps)
        } else {
            // Size the list to its content (the popover follows), and only scroll when it would be too tall.
            ScrollView {
                rows(apps)
                    .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(listHeight <= Style.maxListHeight)
            .frame(height: min(max(listHeight, 1), Style.maxListHeight))
            .onPreferenceChange(HeightKey.self) { h in withAnimation(Style.spring) { listHeight = h } }
        }
    }
}

extension MixerView {
    fileprivate func rows(_ apps: [AppGroup]) -> some View {
        VStack(spacing: 2) {
            ForEach(apps) { app in
                AppRow(app: app, expanded: Binding(get: { expanded == app.id },
                                                  set: { expanded = $0 ? app.id : nil }))
            }
        }
    }
}

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private func volumeSymbol(_ v: Float) -> String {
    switch v {
    case ..<0.01: return "speaker.slash.fill"
    case ..<0.34: return "speaker.wave.1.fill"
    case ..<0.67: return "speaker.wave.2.fill"
    default: return "speaker.wave.3.fill"
    }
}

struct SectionHeader: View {
    let title: String
    var trailing: String?
    init(_ title: String, trailing: String? = nil) { self.title = title; self.trailing = trailing }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let trailing { Text(trailing).fontWeight(.regular) }
        }
        .font(Style.header)
        .foregroundStyle(.secondary)
        .padding(.bottom, 4).padding(.horizontal, 4)
    }
}

// MARK: - Device row

struct DeviceRow: View {
    let device: AudioDevice
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: device.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(selected ? Color.clear : Style.track))
                    // Selected device: a tinted glass circle, like Control Center.
                    .modifier(SelectedGlass(on: selected))
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: selected)
                Text(device.name).font(Style.row).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 4).padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Style.rowHover : .clear))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

private struct SelectedGlass: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        if on { content.glass(Circle(), tint: .accentColor, interactive: true, fallback: .accentColor) }
        else { content }
    }
}

// MARK: - App row

/// Slider position 0…1 ↔ volume 0…400 %, with 100 % at three quarters of the track.
private func sliderPosition(forVolume v: Float) -> Double { Double(v <= 1 ? v * 0.75 : 0.75 + (v - 1) / 3 * 0.25) }
private func sliderVolume(forPosition p: Double) -> Float {
    let v = p <= 0.75 ? Float(p / 0.75) : 1 + Float((p - 0.75) / 0.25) * 3
    return abs(v - 1) < 0.03 ? 1 : v
}

struct AppRow: View {
    @EnvironmentObject var mixer: Mixer
    let app: AppGroup
    @Binding var expanded: Bool
    @State private var hover = false

    var body: some View {
        let s = mixer.settings(for: app.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                // Click the icon to mute, like the Mac's own media controls.
                Button { mixer.update(app.id) { $0.muted.toggle() } } label: {
                    AppIcon(path: app.iconPath)
                        .frame(width: 28, height: 28)
                        .opacity(s.muted ? 0.35 : 1)
                        .overlay(alignment: .bottomTrailing) {
                            if s.muted {
                                Image(systemName: "speaker.slash.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white, .red)
                                    .offset(x: 3, y: 3)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(s.muted ? "取消静音" : "静音")

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        if app.isPlaying {
                            Image(systemName: "waveform")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.green)
                                .symbolEffect(.variableColor.iterative, options: .repeating)
                        }
                        if !summary(s).isEmpty {
                            Text(summary(s)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text("\(Int((s.volume * 100).rounded()))%")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(s.volume > 1 ? Color.orange : Color.secondary)
                        Button { withAnimation(Style.spring) { expanded.toggle() } } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .foregroundStyle(.secondary)
                                .frame(width: 16, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("输出设备和均衡器")
                    }
                    CapsuleSlider(value: Binding(get: { sliderPosition(forVolume: s.volume) },
                                                 set: { p in mixer.update(app.id) { $0.volume = sliderVolume(forPosition: p) } }),
                                  height: 6, marker: 0.75,
                                  // Untouched apps stay neutral; only changed ones take the accent colour.
                                  fill: s.muted ? Color.primary.opacity(0.15)
                                      : s.volume > 1 ? Color.orange
                                      : abs(s.volume - 1) > 0.005 ? Color.accentColor
                                      : Color.primary.opacity(0.35))
                }
            }
            if let err = mixer.errors[app.id] {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expanded {
                // Settings clear in from a blur as the row springs open.
                AppDetail(key: app.id).transition(.blurReplace.combined(with: .scale(0.96, anchor: .top)))
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover || expanded ? Style.rowHover : .clear))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }

    private func summary(_ s: AppSettings) -> String {
        [s.outputUID != nil ? mixer.outputName(for: app.id) : nil, s.eqEnabled ? "EQ" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct AppDetail: View {
    @EnvironmentObject var mixer: Mixer
    let key: String

    var body: some View {
        let s = mixer.settings(for: key)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("输出到").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(get: { s.outputUID ?? "" },
                                              set: { v in mixer.update(key) { $0.outputUID = v.isEmpty ? nil : v } })) {
                    Text("跟随系统").tag("")
                    Divider()
                    ForEach(mixer.outputDevices) { Text($0.name).tag($0.uid) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
            }

            HStack {
                Toggle(isOn: Binding(get: { s.eqEnabled }, set: { v in mixer.update(key) { $0.eqEnabled = v } })) {
                    Text("均衡器").font(.system(size: 12))
                }
                .toggleStyle(.switch).controlSize(.mini)
                Spacer()
                Picker("", selection: Binding(get: { presetName(s) },
                                              set: { name in
                                                  guard let p = EQ.presets.first(where: { $0.name == name }) else { return }
                                                  mixer.update(key) { $0.eqGains = p.gains; $0.eqEnabled = p.gains != EQ.flat }
                                              })) {
                    ForEach(EQ.presets, id: \.name) { Text($0.name).tag($0.name) }
                    if presetName(s) == "自定义" { Text("自定义").tag("自定义") }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
            }

            HStack(spacing: 0) {
                ForEach(0..<EQ.bandCount, id: \.self) { i in
                    VStack(spacing: 4) {
                        EQBar(value: Binding(get: { Double(s.eqGains[i]) },
                                             set: { v in mixer.update(key) { $0.eqGains[i] = Float(v); $0.eqEnabled = true } }),
                              range: Double(EQ.range.lowerBound)...Double(EQ.range.upperBound))
                            .frame(height: 76)
                        Text(EQ.labels[i]).font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .opacity(s.eqEnabled ? 1 : 0.45)

            if s.isModified {
                HStack {
                    Spacer()
                    Button("恢复默认") { mixer.reset(key) }.controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private func presetName(_ s: AppSettings) -> String {
        EQ.presets.first { $0.gains == s.eqGains }?.name ?? "自定义"
    }
}

// MARK: - Controls

/// Horizontal capsule slider (Control Center look). `value` is 0…1.
// MARK: - Liquid Glass

/// Groups glass shapes so they render together and morph into each other when they move (macOS 26+).
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, *), !GlassConfig.plainForRendering {
            GlassEffectContainer(spacing: Style.cardGap) { content }
        } else {
            content
        }
    }
}

/// One floating card: Liquid Glass on macOS 26+, material before that, plain white in offscreen renders.
struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Style.cardRadius, style: .continuous)
        if #available(macOS 26, *), !GlassConfig.plainForRendering {
            content.glassEffect(.regular, in: shape)
        } else if GlassConfig.plainForRendering {
            content.background(shape.fill(Color.white).shadow(color: .black.opacity(0.08), radius: 6, y: 2))
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

extension View {
    func card() -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(CardSurface())
    }
}

/// Offscreen renders (README image) can't show glass — the window server draws it live — so they
/// switch to the plain fallback look.
enum GlassConfig { nonisolated(unsafe) static var plainForRendering = false }

/// Native Liquid Glass on macOS 26+, a plain fill before that.
struct GlassSurface<S: Shape>: ViewModifier {
    var shape: S
    var tint: Color? = nil
    var interactive = false
    var fallback: Color

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !GlassConfig.plainForRendering {
            content.glassEffect(glass, in: shape)
        } else {
            content.background(shape.fill(fallback))
        }
    }

    @available(macOS 26, *)
    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

extension View {
    func glass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false, fallback: Color) -> some View {
        modifier(GlassSurface(shape: shape, tint: tint, interactive: interactive, fallback: fallback))
    }
}

/// A glass knob that swells into a lens while it's held (idea from liquid-glass's RangeSlider).
struct GlassKnob: View {
    var held: Bool
    var rest: CGFloat = 13
    var lens: CGFloat = 24

    var body: some View {
        Color.clear
            .frame(width: held ? lens : rest, height: held ? lens : rest)
            .glass(Circle(), tint: .white.opacity(held ? 0.15 : 0.75), interactive: true, fallback: .white)
            .shadow(color: .black.opacity(held ? 0.18 : 0.28), radius: held ? 4 : 1.5, y: 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: held)
    }
}

// MARK: - Controls

/// Horizontal slider. With an icon it's the Control Center–style volume bar (glass track that swells
/// while pressed); without, a thin track with a glass knob. `value` is 0…1.
struct CapsuleSlider: View {
    @Binding var value: Double
    var icon: String? = nil
    var height: CGFloat = 24
    var marker: Double? = nil
    var fill: Color = .white
    @State private var held = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let filled = icon == nil ? w * value : max(height, height + (w - height) * value)
            ZStack(alignment: .leading) {
                if icon != nil {
                    Capsule().fill(Color.clear).glass(Capsule(), fallback: Style.track)
                } else {
                    Capsule().fill(Style.track)
                }
                Capsule()
                    .fill(icon == nil ? fill : Color.white)
                    .frame(width: max(filled, icon == nil ? 0 : height))
                    .shadow(color: .black.opacity(icon == nil ? 0 : 0.15), radius: 1, y: 0.5)
                if let marker {
                    Rectangle().fill(Color.primary.opacity(0.35))
                        .frame(width: 1.5, height: height + 4)
                        .offset(x: w * marker - 0.75)
                }
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: height * 0.46, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.55))
                        .frame(width: height, height: height)
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    GlassKnob(held: held)
                        .position(x: min(max(w * value, 7), w - 7), y: height / 2)
                }
            }
            .frame(height: height)
            .scaleEffect(x: 1, y: icon != nil && held ? 1.12 : 1) // the big bar swells while pressed
            .frame(maxHeight: .infinity) // centre the thin track inside the taller hit area
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if !held { withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { held = true } }
                    let x = icon == nil ? g.location.x / w : (g.location.x - height / 2) / max(w - height, 1)
                    value = min(max(x, 0), 1)
                }
                .onEnded { _ in withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { held = false } })
        }
        .frame(height: max(height, 22)) // at least 22 pt to grab, even when the track is 6 pt
    }
}

/// Vertical EQ fader with a glass knob: fills from 0 dB toward the value; double-click resets.
struct EQBar: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    @State private var held = false

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let span = range.upperBound - range.lowerBound
            let y = h * (1 - (value - range.lowerBound) / span)
            let mid = h * (1 - (0 - range.lowerBound) / span)
            ZStack(alignment: .top) {
                Capsule().fill(Style.track).frame(width: 4)
                Rectangle().fill(Color.accentColor)
                    .frame(width: 4, height: abs(mid - y))
                    .offset(y: min(mid, y))
                GlassKnob(held: held, rest: 13, lens: 22)
                    .position(x: geo.size.width / 2, y: y)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if !held { held = true }
                    let v = range.upperBound - (g.location.y / h) * span
                    value = min(max(v.rounded(), range.lowerBound), range.upperBound)
                }
                .onEnded { _ in held = false })
            .onTapGesture(count: 2) { withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { value = 0 } }
            .help(String(format: "%+.0f dB", value))
        }
    }
}

struct AppIcon: View {
    let path: String?
    private static var cache: [String: NSImage] = [:]

    var body: some View {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
    }

    private var image: NSImage {
        guard let path else {
            return NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: nil) ?? NSImage()
        }
        if let img = Self.cache[path] { return img }
        let img = NSWorkspace.shared.icon(forFile: path)
        Self.cache[path] = img
        return img
    }
}

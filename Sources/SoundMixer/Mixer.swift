import AppKit
import CoreAudio
import Foundation
import ServiceManagement

struct AppSettings: Codable, Equatable {
    var volume: Float = 1
    var muted = false
    var outputUID: String? = nil      // nil = follow the system default output
    var eqEnabled = false
    var eqGains: [Float] = EQ.flat

    /// Only apps that differ from "untouched" get a tap; everything else plays normally.
    var isModified: Bool {
        abs(volume - 1) > 0.005 || muted || outputUID != nil || (eqEnabled && eqGains.contains { abs($0) >= 0.05 })
    }
}

@MainActor
final class Mixer: ObservableObject {
    @Published private(set) var outputDevices: [AudioDevice] = []
    @Published private(set) var inputDevices: [AudioDevice] = []
    @Published private(set) var defaultOutput = AudioObjectID(kAudioObjectUnknown)
    @Published private(set) var defaultInput = AudioObjectID(kAudioObjectUnknown)
    @Published private(set) var masterVolume: Float? = nil
    @Published private(set) var apps: [AppGroup] = []
    @Published private(set) var settings: [String: AppSettings] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published var showAllApps = false

    private var taps: [String: AppTap] = [:]
    private var dsps: [String: DSPState] = [:]
    private var failedSignatures: [String: String] = [:]
    private var timer: Timer?
    private let defaultsKey = "appSettings.v1"

    /// Sample data for screenshots: Apple's own apps and generic devices, nothing from this Mac.
    init(demo: Bool) {
        let speakers = AudioDevice(id: 1, uid: "demo.speakers", name: "MacBook Pro Speakers", outputChannels: 2, inputChannels: 0,
                                   transport: kAudioDeviceTransportTypeBuiltIn)
        let airpods = AudioDevice(id: 2, uid: "demo.airpods", name: "AirPods Pro", outputChannels: 2, inputChannels: 1,
                                  transport: kAudioDeviceTransportTypeBluetooth)
        let display = AudioDevice(id: 3, uid: "demo.display", name: "Studio Display", outputChannels: 2, inputChannels: 0,
                                  transport: kAudioDeviceTransportTypeDisplayPort)
        let mic = AudioDevice(id: 4, uid: "demo.mic", name: "MacBook Pro Microphone", outputChannels: 0, inputChannels: 1,
                              transport: kAudioDeviceTransportTypeBuiltIn)
        outputDevices = [speakers, airpods, display]
        inputDevices = [mic, airpods]
        defaultOutput = 1
        defaultInput = 4
        masterVolume = 0.62
        func app(_ name: String, _ path: String, playing: Bool) -> AppGroup {
            AppGroup(id: "demo." + name, name: name, iconPath: path, processIDs: [], isPlaying: playing, isApp: true)
        }
        apps = [app("Music", "/System/Applications/Music.app", playing: true),
                app("Safari", "/Applications/Safari.app", playing: true),
                app("FaceTime", "/System/Applications/FaceTime.app", playing: false),
                app("Podcasts", "/System/Applications/Podcasts.app", playing: false)]
        settings = [
            "demo.Music": AppSettings(volume: 0.8, outputUID: "demo.airpods"),
            "demo.Safari": AppSettings(volume: 1.6, eqEnabled: true, eqGains: EQ.presets[1].gains),
            "demo.Podcasts": AppSettings(muted: true),
        ]
    }

    /// Size test only: keep the first `n` demo apps.
    func demoKeepApps(_ n: Int) { apps = Array(apps.prefix(n)) }

    init() {
        load()
        refresh()
        listen(kAudioHardwarePropertyProcessObjectList)
        listen(kAudioHardwarePropertyDevices)
        listen(kAudioHardwarePropertyDefaultOutputDevice)
        listen(kAudioHardwarePropertyDefaultInputDevice)
        // Polls "is playing" and the system volume; cheap.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAll() }
        }
    }

    private func listen(_ sel: AudioObjectPropertySelector) {
        var a = CA.addr(sel)
        AudioObjectAddPropertyListenerBlock(systemObject, &a, DispatchQueue.main) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // MARK: State

    func refresh() {
        let devices = Devices.all()
        let outs = devices.filter { $0.outputChannels > 0 }
        let ins = devices.filter { $0.inputChannels > 0 }
        if outs != outputDevices { outputDevices = outs }
        if ins != inputDevices { inputDevices = ins }
        let dOut = Devices.defaultDevice(input: false)
        let dIn = Devices.defaultDevice(input: true)
        if dOut != defaultOutput { defaultOutput = dOut }
        if dIn != defaultInput { defaultInput = dIn }
        let vol = Devices.volume(dOut)
        // Don't fight the user: skip syncing the system volume for a moment after they move the slider.
        if Date().timeIntervalSince(lastMasterSet) > 1.5, vol.map({ v in masterVolume.map { abs($0 - v) > 0.005 } ?? true }) ?? (masterVolume != nil) { masterVolume = vol }
        let groups = Processes.groups()
        if groups != apps { apps = groups }
        reconcile()
    }

    func settings(for key: String) -> AppSettings { settings[key] ?? AppSettings() }

    var visibleApps: [AppGroup] {
        // Default: every user-facing app that uses audio (playing or not) + anything you changed.
        // "Show system processes" adds background services, Siri, the iOS Simulator, etc.
        showAllApps ? apps : apps.filter { $0.isApp || settings(for: $0.id).isModified }
    }

    func update(_ key: String, _ change: (inout AppSettings) -> Void) {
        var s = settings(for: key)
        change(&s)
        if s == AppSettings() { settings[key] = nil } else { settings[key] = s }
        failedSignatures[key] = nil
        save()
        applyDSP(key)
        reconcile()
    }

    func reset(_ key: String) { update(key) { $0 = AppSettings() } }

    // MARK: Devices

    func setDefaultOutput(_ id: AudioObjectID) { Devices.setDefault(id, input: false); refresh() }
    func setDefaultInput(_ id: AudioObjectID) { Devices.setDefault(id, input: true); refresh() }
    private var lastMasterSet = Date.distantPast
    func setMasterVolume(_ v: Float) { lastMasterSet = Date(); Devices.setVolume(defaultOutput, v); masterVolume = v }

    func outputName(for key: String) -> String {
        guard let uid = settings(for: key).outputUID else { return "跟随系统默认" }
        return outputDevices.first { $0.uid == uid }?.name ?? "跟随系统默认（设备已断开）"
    }

    // MARK: Taps

    private func resolvedOutputUID(_ s: AppSettings) -> String? {
        if let uid = s.outputUID, outputDevices.contains(where: { $0.uid == uid }) { return uid }
        return outputDevices.first { $0.id == defaultOutput }?.uid
    }

    private func applyDSP(_ key: String) {
        guard let dsp = dsps[key] else { return }
        let s = settings(for: key)
        dsp.targetGain = s.muted ? 0 : s.volume
        dsp.setEQ(gains: s.eqGains, enabled: s.eqEnabled, sampleRate: taps[key]?.sampleRate ?? 48000)
    }

    private func reconcile() {
        var wanted: [String: (app: AppGroup, uid: String)] = [:]
        for app in apps {
            let s = settings(for: app.id)
            guard s.isModified, !app.processIDs.isEmpty, let uid = resolvedOutputUID(s) else { continue }
            wanted[app.id] = (app, uid)
        }
        for (key, tap) in taps {
            let w = wanted[key]
            if w == nil || AppTap.signature(processIDs: w!.app.processIDs, outputUID: w!.uid) != tap.signature {
                tap.stop()
                taps[key] = nil
            }
        }
        for (key, w) in wanted where taps[key] == nil {
            let sig = AppTap.signature(processIDs: w.app.processIDs, outputUID: w.uid)
            if failedSignatures[key] == sig { continue } // don't retry a failing setup every 2 s
            let dsp = dsps[key] ?? DSPState()
            dsps[key] = dsp
            do {
                taps[key] = try AppTap(name: w.app.name, processIDs: w.app.processIDs, outputUID: w.uid, dsp: dsp)
                errors[key] = nil
                applyDSP(key)
            } catch {
                failedSignatures[key] = sig
                errors[key] = "\(error). Check System Settings → Privacy & Security → Screen & System Audio Recording."
            }
        }
        for key in errors.keys where wanted[key] == nil { errors[key] = nil }
    }

    func stopAll() {
        taps.values.forEach { $0.stop() }
        taps.removeAll()
    }

    // MARK: Persistence

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: AppSettings].self, from: data) else { return }
        settings = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            if newValue { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        }
    }
}

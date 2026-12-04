import AudioToolbox
import CoreAudio
import Darwin
import Foundation

let systemObject = AudioObjectID(kAudioObjectSystemObject)

struct CAError: Error, CustomStringConvertible {
    let what: String
    let status: OSStatus
    var description: String { "\(what) failed (\(fourCC(status)))" }
}

func fourCC(_ s: OSStatus) -> String {
    let n = UInt32(bitPattern: s)
    let bytes = [24, 16, 8, 0].map { UInt8((n >> UInt32($0)) & 0xFF) }
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
    return "\(s)"
}

func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw CAError(what: what, status: status) }
}

/// Small helpers around AudioObjectGetPropertyData.
enum CA {
    static func addr(_ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) -> T? {
        var a = addr(sel, scope)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    @discardableResult
    static func set<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: T) -> OSStatus {
        var a = addr(sel, scope)
        var v = value
        return AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }

    static func ids(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = addr(sel, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var out = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &out) == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var a = addr(sel, scope)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var ref: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ref) == noErr, let r = ref else { return nil }
        return r.takeRetainedValue() as String
    }

    static func channelCount(_ dev: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// MARK: - Devices

struct AudioDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let outputChannels: Int
    let inputChannels: Int
    let transport: UInt32

    /// SF Symbol for the device, Control Center style.
    var symbol: String {
        let n = name.lowercased()
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return n.contains("airpods") ? "airpods" : "headphones"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeUSB: return n.contains("mic") ? "mic" : "hifispeaker"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "waveform"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return "iphone"
        default:
            if n.contains("iphone") { return "iphone" }
            if n.contains("microphone") { return "mic" }
            if n.contains("headphone") { return "headphones" }
            return "laptopcomputer"
        }
    }
}

enum Devices {
    static let ownUIDPrefix = "local.soundmixer."

    static func all() -> [AudioDevice] {
        CA.ids(systemObject, kAudioHardwarePropertyDevices).compactMap { id in
            guard let uid = CA.string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(ownUIDPrefix) else { return nil }
            let name = CA.string(id, kAudioObjectPropertyName) ?? uid
            return AudioDevice(id: id, uid: uid, name: name,
                               outputChannels: CA.channelCount(id, kAudioObjectPropertyScopeOutput),
                               inputChannels: CA.channelCount(id, kAudioObjectPropertyScopeInput),
                               transport: CA.get(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) ?? 0)
        }
    }

    static func defaultDevice(input: Bool) -> AudioObjectID {
        let sel = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        return CA.get(systemObject, sel, initial: AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
    }

    static func setDefault(_ id: AudioObjectID, input: Bool) {
        if input {
            CA.set(systemObject, kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, id)
        } else {
            CA.set(systemObject, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, id)
            CA.set(systemObject, kAudioHardwarePropertyDefaultSystemOutputDevice, kAudioObjectPropertyScopeGlobal, id)
        }
    }

    /// The same "main volume" the menu-bar volume control uses.
    static func volume(_ dev: AudioObjectID) -> Float? {
        CA.get(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput, initial: Float32(0))
    }

    static func setVolume(_ dev: AudioObjectID, _ value: Float) {
        CA.set(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput,
               Float32(min(max(value, 0), 1)))
    }
}

// MARK: - Processes and apps

struct AudioProcess {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let path: String
    let isRunningOutput: Bool
}

struct AppGroup: Identifiable, Equatable {
    let id: String            // stable key (bundle id or path); settings are saved under it
    let name: String
    let iconPath: String?
    var processIDs: [AudioObjectID]
    var isPlaying: Bool
    var isApp: Bool
}

enum Processes {
    static func list() -> [AudioProcess] {
        let me = getpid()
        return CA.ids(systemObject, kAudioHardwarePropertyProcessObjectList).compactMap { oid in
            guard let pid = CA.get(oid, kAudioProcessPropertyPID, initial: pid_t(-1)), pid > 0, pid != me else { return nil }
            let running = (CA.get(oid, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) ?? 0) != 0
            return AudioProcess(objectID: oid, pid: pid,
                                bundleID: CA.string(oid, kAudioProcessPropertyBundleID) ?? "",
                                path: executablePath(pid), isRunningOutput: running)
        }
    }

    static func executablePath(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    /// Path of the outermost .app bundle (so "Chrome Helper.app" inside Chrome maps to Chrome).
    static func outermostApp(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let i = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return parts[...i].joined(separator: "/")
    }

    private static var identityCache: [String: (String, String, String?, Bool)] = [:]

    static func identity(_ p: AudioProcess) -> (key: String, name: String, icon: String?, isApp: Bool) {
        let cacheKey = p.bundleID + "|" + p.path
        if let c = identityCache[cacheKey] { return c }
        let result: (String, String, String?, Bool)
        // Background services, iOS Simulator processes and audio helpers are not shown by default.
        let background = p.path.hasPrefix("/System/") || p.path.hasPrefix("/usr/") || p.path.hasPrefix("/Library/Apple/")
            || p.path.contains("SimulatorRuntime") || p.path.contains("CoreSimulator")
            || p.bundleID == "local.soundmixer" || p.bundleID.hasPrefix("com.rogueamoeba.ark")
        if p.bundleID.hasPrefix("com.apple.WebKit") || p.path.contains("/WebKit.framework/") {
            // Safari and other WebKit views play audio from a shared WebKit GPU process.
            result = ("com.apple.Safari", "Safari & Web Views", "/Applications/Safari.app", true)
        } else if let app = outermostApp(p.path) {
            let b = Bundle(path: app)
            let name = (b?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (b?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? URL(fileURLWithPath: app).deletingPathExtension().lastPathComponent
            // Apps inside /System (Control Center, Siri…) count as background services, not user apps.
            result = (b?.bundleIdentifier ?? app, name, app, !background)
        } else {
            let exe = URL(fileURLWithPath: p.path).lastPathComponent
            let key = p.bundleID.isEmpty ? (exe.isEmpty ? "pid.\(p.pid)" : exe) : p.bundleID
            // A command-line player (afplay, mpv…) outside the system folders still counts as user-facing.
            result = (key, exe.isEmpty ? key : exe, nil, !background && !p.path.isEmpty)
        }
        // Fold "Foo Helper" (com.x.foo.helper) into "Foo" (com.x.foo).
        var (key, name, icon, isApp) = result
        if key.lowercased().hasSuffix(".helper") { key = String(key.dropLast(".helper".count)) }
        if name.hasSuffix(" Helper") { name = String(name.dropLast(" Helper".count)) }
        if name == "steam_osx" { name = "Steam" }
        let final = (key, name, icon, isApp)
        identityCache[cacheKey] = final
        return final
    }

    static func groups() -> [AppGroup] {
        var byKey: [String: AppGroup] = [:]
        var order: [String] = []
        for p in list() {
            let ident = identity(p)
            if byKey[ident.key] == nil {
                byKey[ident.key] = AppGroup(id: ident.key, name: ident.name, iconPath: ident.icon,
                                            processIDs: [], isPlaying: false, isApp: ident.isApp)
                order.append(ident.key)
            }
            byKey[ident.key]!.processIDs.append(p.objectID)
            if p.isRunningOutput { byKey[ident.key]!.isPlaying = true }
        }
        return order.compactMap { byKey[$0] }.map { g in
            var g = g
            g.processIDs.sort()
            return g
        }.sorted {
            if $0.isPlaying != $1.isPlaying { return $0.isPlaying }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

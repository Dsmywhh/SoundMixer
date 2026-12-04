import CoreAudio
import Foundation

enum EQ {
    static let frequencies: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let labels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let bandCount = 10
    static let q = 1.41
    static let range: ClosedRange<Float> = -12...12
    static let flat = [Float](repeating: 0, count: bandCount)
    static let presets: [(name: String, gains: [Float])] = [
        ("平直", flat),
        ("低音增强", [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        ("人声 / 播客", [-4, -3, -1, 0, 2, 4, 4, 3, 1, 0]),
        ("高音增强", [0, 0, 0, 0, 0, 0, 2, 4, 5, 6]),
        ("响度", [5, 4, 2, 0, -1, 0, 1, 3, 4, 4]),
    ]
}

/// Parameters shared between the UI (writer) and the real-time audio thread (reader).
/// Plain Float/Int stores are atomic on arm64; EQ coefficients are double-buffered.
final class DSPState: @unchecked Sendable {
    var targetGain: Float = 1
    private var currentGain: Float = 1
    // Diagnostics, read by the self-test.
    private(set) var callbackCount = 0
    private(set) var inputPeak: Float = 0
    private(set) var outputPeak: Float = 0
    private var eqOn = false
    private var active = 0
    private let stride = 6 // b0 b1 b2 a1 a2 enabled
    private let coeffs: UnsafeMutablePointer<Float>
    private let state: UnsafeMutablePointer<Float>

    init() {
        coeffs = .allocate(capacity: 2 * EQ.bandCount * 6)
        coeffs.initialize(repeating: 0, count: 2 * EQ.bandCount * 6)
        state = .allocate(capacity: EQ.bandCount * 2 * 2)
        state.initialize(repeating: 0, count: EQ.bandCount * 2 * 2)
    }

    deinit {
        coeffs.deallocate()
        state.deallocate()
    }

    func setEQ(gains: [Float], enabled: Bool, sampleRate: Double) {
        let next = 1 - active
        let base = coeffs + next * EQ.bandCount * stride
        var any = false
        for (i, f) in EQ.frequencies.enumerated() {
            let g = Double(i < gains.count ? gains[i] : 0)
            let c = base + i * stride
            guard enabled, abs(g) >= 0.05, f < sampleRate * 0.45 else { c[5] = 0; continue }
            // RBJ peaking filter
            let A = pow(10, g / 40)
            let w0 = 2 * Double.pi * f / sampleRate
            let alpha = sin(w0) / (2 * EQ.q)
            let cosw = cos(w0)
            let a0 = 1 + alpha / A
            c[0] = Float((1 + alpha * A) / a0)
            c[1] = Float(-2 * cosw / a0)
            c[2] = Float((1 - alpha * A) / a0)
            c[3] = Float(-2 * cosw / a0)
            c[4] = Float((1 - alpha / A) / a0)
            c[5] = 1
            any = true
        }
        active = next
        eqOn = any
    }

    @inline(__always)
    private func biquad(_ x: Float, _ c: UnsafeMutablePointer<Float>, _ z: UnsafeMutablePointer<Float>) -> Float {
        let y = c[0] * x + z[0]
        z[0] = c[1] * x - c[3] * y + z[1]
        z[1] = c[2] * x - c[4] * y
        return y
    }

    @inline(__always)
    private func softClip(_ x: Float) -> Float {
        let t: Float = 0.8
        let a = abs(x)
        if a <= t { return x }
        let y = t + (1 - t) * tanhf((a - t) / (1 - t))
        return x < 0 ? -y : y
    }

    /// Called on the real-time IO thread. The app's tap is the last input buffer (stereo, Float32 interleaved);
    /// the output is the real device's buffers (Float32, interleaved or not).
    func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let outs = UnsafeMutableAudioBufferListPointer(output)
        var outChannels = 0
        for b in outs {
            if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
            outChannels += Int(b.mNumberChannels)
        }
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard ins.count > 0, outs.count > 0, outChannels > 0 else { return }
        let src = ins[ins.count - 1]
        guard let sd = src.mData else { return }
        let sch = max(Int(src.mNumberChannels), 1)
        let firstOut = outs[0]
        let fch = max(Int(firstOut.mNumberChannels), 1)
        let frames = min(Int(src.mDataByteSize) / (4 * sch), Int(firstOut.mDataByteSize) / (4 * fch))
        guard frames > 0 else { return }

        let s = sd.assumingMemoryBound(to: Float.self)
        let target = targetGain
        var g = currentGain
        let step = (target - g) / Float(frames)
        let eq = eqOn
        let c = coeffs + active * EQ.bandCount * stride
        let clip = target > 1 || eq

        callbackCount &+= 1
        for f in 0..<frames {
            var l = s[f * sch]
            var r = sch > 1 ? s[f * sch + 1] : l
            inputPeak = max(inputPeak, abs(l), abs(r))
            if eq {
                for band in 0..<EQ.bandCount {
                    let bc = c + band * stride
                    if bc[5] == 0 { continue }
                    l = biquad(l, bc, state + band * 4)
                    r = biquad(r, bc, state + band * 4 + 2)
                }
            }
            g += step
            l *= g
            r *= g
            if clip { l = softClip(l); r = softClip(r) }
            outputPeak = max(outputPeak, abs(l), abs(r))

            var ch = 0
            for b in outs {
                let n = Int(b.mNumberChannels)
                if let d = b.mData?.assumingMemoryBound(to: Float.self) {
                    for k in 0..<n {
                        let gc = ch + k
                        if outChannels == 1 { d[f * n + k] = (l + r) * 0.5 }
                        else if gc == 0 { d[f * n + k] = l }
                        else if gc == 1 { d[f * n + k] = r }
                    }
                }
                ch += n
            }
        }
        currentGain = target
    }
}

/// One process tap + private aggregate device for one app: the app's original output is muted
/// and its audio is played again through `render`, on the chosen output device.
final class AppTap {
    let signature: String
    let dsp: DSPState
    private(set) var sampleRate: Double = 48000
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "local.soundmixer.io", qos: .userInteractive)

    static func signature(processIDs: [AudioObjectID], outputUID: String) -> String {
        processIDs.map(String.init).joined(separator: ",") + "->" + outputUID
    }

    init(name: String, processIDs: [AudioObjectID], outputUID: String, dsp: DSPState) throws {
        self.signature = AppTap.signature(processIDs: processIDs, outputUID: outputUID)
        self.dsp = dsp
        do {
            try start(name: name, processIDs: processIDs, outputUID: outputUID)
        } catch {
            stop()
            throw error
        }
    }

    private func start(name: String, processIDs: [AudioObjectID], outputUID: String) throws {
        let desc = CATapDescription(stereoMixdownOfProcesses: processIDs)
        desc.uuid = UUID()
        desc.name = "SoundMixer: \(name)"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(desc, &tapID), "Creating audio tap")

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SoundMixer \(name)",
            kAudioAggregateDeviceUIDKey: Devices.ownUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID), "Creating aggregate device")
        sampleRate = CA.get(aggID, kAudioDevicePropertyNominalSampleRate, initial: Float64(0)).flatMap { $0 > 0 ? $0 : nil } ?? 48000

        let dsp = self.dsp
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, queue) { _, inInput, _, outOutput, _ in
            dsp.render(input: inInput, output: outOutput)
        }, "Creating IO callback")
        try check(AudioDeviceStart(aggID, procID), "Starting audio")
    }

    func stop() {
        if aggID != kAudioObjectUnknown, let p = procID {
            AudioDeviceStop(aggID, p)
            AudioDeviceDestroyIOProcID(aggID, p)
        }
        procID = nil
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID) }
        aggID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}

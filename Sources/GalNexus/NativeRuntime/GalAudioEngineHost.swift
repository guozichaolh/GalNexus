import AVFoundation
import Foundation
import GalCoreABI

/*
 * Pull-based AVAudioEngine host backed by gal_core_audio_callback(...) / gal_sdl_host_pull_audio(...).
 * Supports master volume/mute, latency tuning, background audio mixing, and automatic recovery
 * from AVAudioSession interruptions (calls/Siri) and route changes (AirPods/headphones).
 */
@MainActor
public final class GalAudioEngineHost {
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var isRunning: Bool = false
    private var isPaused: Bool = false
    private var currentCoreHandle: OpaquePointer?
    private var currentConfig: EmulatorAudioConfig = EmulatorAudioConfig()
    private var observers: [NSObjectProtocol] = []

    private final class PullBox: @unchecked Sendable {
        let coreHandle: OpaquePointer?
        var interleavedScratch = [Float](repeating: 0, count: 4096 * 2)

        init(coreHandle: OpaquePointer?) {
            self.coreHandle = coreHandle
        }
    }

    public init() {}

    deinit {
        let center = NotificationCenter.default
        for obs in observers {
            center.removeObserver(obs)
        }
    }

    public func start(coreHandle: OpaquePointer?, config: EmulatorAudioConfig = EmulatorAudioConfig()) {
        stop()

        self.currentCoreHandle = coreHandle
        self.currentConfig = config
        self.isPaused = false
        registerSessionObservers()
        configureAndStartEngine()
    }

    public func applyConfig(_ config: EmulatorAudioConfig) {
        let needsSessionRestart = (
            config.latencyPreset != currentConfig.latencyPreset ||
            config.mixWithOthers != currentConfig.mixWithOthers
        )
        currentConfig = config

        if let engine {
            engine.mainMixerNode.outputVolume = config.effectiveGain
        }

        if needsSessionRestart && isRunning {
            teardownEngineOnly()
            configureAndStartEngine()
        }
    }

    public func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        guard let engine else { return }
        if paused {
            engine.pause()
        } else {
            try? AVAudioSession.sharedInstance().setActive(true)
            if !engine.isRunning {
                try? engine.start()
            }
        }
    }

    public func stop() {
        unregisterSessionObservers()
        teardownEngineOnly()
        currentCoreHandle = nil
        isPaused = false
    }

    private func teardownEngineOnly() {
        if let engine, let sourceNode {
            engine.stop()
            engine.detach(sourceNode)
        }
        sourceNode = nil
        engine = nil
        isRunning = false
    }

    private func configureAndStartEngine() {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = currentConfig.mixWithOthers ? [.mixWithOthers] : []
        try? session.setCategory(.playback, mode: .default, options: options)
        try? session.setPreferredSampleRate(44100)
        try? session.setPreferredIOBufferDuration(currentConfig.latencyPreset.ioBufferDurationSec)
        try? session.setActive(true)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else {
            return
        }

        let box = PullBox(coreHandle: currentCoreHandle)
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let frames = Int(frameCount)
            if frames <= 0 { return noErr }
            let needed = frames * 2
            if box.interleavedScratch.count < needed {
                box.interleavedScratch = [Float](repeating: 0, count: needed)
            }

            let pulled: UInt32 = box.interleavedScratch.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return 0 }
                if let handle = box.coreHandle {
                    return gal_core_audio_callback(handle, base, frameCount, 44100, 2)
                } else {
                    return gal_sdl_host_pull_audio(base, frameCount, 44100, 2)
                }
            }

            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            if abl.count >= 2,
               let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
               let right = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                let valid = Int(min(pulled, frameCount))
                for i in 0..<valid {
                    left[i] = box.interleavedScratch[i * 2]
                    right[i] = box.interleavedScratch[i * 2 + 1]
                }
                if valid < frames {
                    for i in valid..<frames {
                        left[i] = 0
                        right[i] = 0
                    }
                }
            } else if let first = abl.first,
                      let interleavedOut = first.mData?.assumingMemoryBound(to: Float.self) {
                let channels = max(1, Int(first.mNumberChannels))
                let totalSamples = frames * channels
                let validSamples = min(Int(min(pulled, frameCount)) * channels, totalSamples)
                let copyCount = min(validSamples, box.interleavedScratch.count)
                for i in 0..<copyCount {
                    interleavedOut[i] = box.interleavedScratch[i]
                }
                if copyCount < totalSamples {
                    for i in copyCount..<totalSamples {
                        interleavedOut[i] = 0
                    }
                }
            }
            return noErr
        }

        let avEngine = AVAudioEngine()
        avEngine.attach(node)
        avEngine.connect(node, to: avEngine.mainMixerNode, format: format)
        avEngine.mainMixerNode.outputVolume = currentConfig.effectiveGain

        do {
            if !isPaused {
                try avEngine.start()
            }
            self.engine = avEngine
            self.sourceNode = node
            self.isRunning = true
        } catch {
            avEngine.stop()
            self.engine = nil
            self.sourceNode = nil
            self.isRunning = false
        }
    }

    private func registerSessionObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default

        let interObs = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
                return
            }
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                switch type {
                case .began:
                    self.engine?.pause()
                case .ended:
                    if !self.isPaused {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        if self.engine?.isRunning == false {
                            try? self.engine?.start()
                        }
                    }
                @unknown default:
                    break
                }
            }
        }

        let routeObs = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else {
                return
            }
            Task { @MainActor in
                guard let self, self.isRunning, !self.isPaused else { return }
                if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable || reason == .categoryChange {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    if let eng = self.engine {
                        if !eng.isRunning {
                            try? eng.start()
                        }
                    } else {
                        self.configureAndStartEngine()
                    }
                }
            }
        }

        observers = [interObs, routeObs]
    }

    private func unregisterSessionObservers() {
        let center = NotificationCenter.default
        for obs in observers {
            center.removeObserver(obs)
        }
        observers.removeAll()
    }
}

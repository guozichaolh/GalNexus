import AVFoundation
import Foundation
import GalCoreABI

/*
 * Pull-based AVAudioEngine host backed by gal_core_audio_callback(...) / gal_sdl_host_pull_audio(...).
 * Eliminates audio buffer crackles and supports immediate deterministic teardown.
 */
@MainActor
public final class GalAudioEngineHost {
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var isRunning: Bool = false

    private final class PullBox: @unchecked Sendable {
        let coreHandle: OpaquePointer?
        var interleavedScratch = [Float](repeating: 0, count: 4096 * 2)

        init(coreHandle: OpaquePointer?) {
            self.coreHandle = coreHandle
        }
    }

    public init() {}

    public func start(coreHandle: OpaquePointer?) {
        stop()

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setPreferredSampleRate(44100)
        try? session.setActive(true)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) else {
            return
        }

        let box = PullBox(coreHandle: coreHandle)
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
                let validSamples = Int(min(pulled, frameCount)) * Int(first.mNumberChannels)
                for i in 0..<min(validSamples, box.interleavedScratch.count) {
                    interleavedOut[i] = box.interleavedScratch[i]
                }
            }
            return noErr
        }

        let avEngine = AVAudioEngine()
        avEngine.attach(node)
        avEngine.connect(node, to: avEngine.mainMixerNode, format: format)

        do {
            try avEngine.start()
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

    public func stop() {
        guard isRunning || engine != nil else { return }
        if let engine, let sourceNode {
            engine.stop()
            engine.detach(sourceNode)
        }
        sourceNode = nil
        engine = nil
        isRunning = false
    }
}

import AVFoundation
import Foundation

/// Keeps the app running after you leave it, by playing silence. iOS allows this for audio apps only, so it suits a build you install
/// yourself; App Review rejects it (Guideline 2.5.4). Compiled only in DEBUG builds; Release builds are a no-op.
@MainActor
final class KeepAlive {
    #if DEBUG
    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?
    #endif
    private(set) var isOn = false

    func set(_ on: Bool) {
        #if DEBUG
        guard on != isOn else { return }
        isOn = on
        if on {
            observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in try? await Task.sleep(for: .seconds(1)); self?.resume() }
            }
            resume()
        } else {
            player?.stop()
            player = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #else
        isOn = false
        #endif
    }

    /// Also called after the microphone or the speaking voice gives the audio session back.
    func resume() {
        #if DEBUG
        guard isOn else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: .mixWithOthers)
        try? session.setActive(true)
        if player == nil { player = try? AVAudioPlayer(data: Self.silence) }
        player?.numberOfLoops = -1
        player?.play()
        #endif
    }

    #if DEBUG
    /// Two seconds of 8 kHz mono 16-bit silence as a WAV file.
    private static let silence: Data = {
        let samples = 32_000
        func le(_ v: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
        var wav = Data("RIFF".utf8)
        wav += le(36 + samples, 4)
        wav += Data("WAVEfmt ".utf8)
        for (value, bytes) in [(16, 4), (1, 2), (1, 2), (8000, 4), (16000, 4), (2, 2), (16, 2)] { wav += le(value, bytes) }
        wav += Data("data".utf8)
        wav += le(samples, 4)
        wav += Data(count: samples)
        return wav
    }()
    #endif
}

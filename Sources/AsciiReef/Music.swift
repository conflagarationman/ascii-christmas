import AVFoundation
import Foundation

/// The ambient loop. One player for the whole process, however many screens
/// are showing the saver.
final class Music {
    static let shared = Music()

    private var player: AVAudioPlayer?
    private var users = 0
    private var stopWork: DispatchWorkItem?

    private func load() -> AVAudioPlayer? {
        if let p = player { return p }
        let bundle = Bundle(for: Music.self)
        guard let url = bundle.url(forResource: "ambient", withExtension: "m4a") else {
            NSLog("AsciiChristmas: ambient.m4a is missing from the bundle")
            return nil
        }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = -1
            p.prepareToPlay()
            player = p
            return p
        } catch {
            NSLog("AsciiChristmas: cannot open the music: \(error)")
            return nil
        }
    }

    /// A screen started showing the saver.
    func acquire(volume: Float) {
        users += 1
        stopWork?.cancel()
        stopWork = nil
        guard let p = load() else { return }
        if !p.isPlaying {
            // do not open on the same bar every time
            if p.duration > 30 { p.currentTime = Double.random(in: 0..<(p.duration - 10)) }
            p.volume = 0
            p.play()
        }
        p.setVolume(volume, fadeDuration: 4)
    }

    /// A screen stopped showing it.
    func release() {
        users = max(users - 1, 0)
        if users == 0 { fadeOut(0.6) }
    }

    func setVolume(_ v: Float) {
        guard users > 0, let p = player, p.isPlaying else { return }
        p.setVolume(v, fadeDuration: 0.2)
    }

    /// Stop no matter who is still counted as a user.
    func stopAll(fade: TimeInterval) {
        users = 0
        fadeOut(fade)
    }

    private func fadeOut(_ t: TimeInterval) {
        guard let p = player, p.isPlaying else { return }
        p.setVolume(0, fadeDuration: t)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.users == 0 else { return }
            self.player?.stop()
        }
        stopWork?.cancel()
        stopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.05, execute: work)
    }
}

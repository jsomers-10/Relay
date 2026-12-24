import AppKit
import AVKit

// A direct, silent player. Keep the guide artwork visible until a frame is ready.
final class ChannelPreview: NSView {
    private var player: Handle?
    private var native: AVPlayerLayer?
    private var timer: Timer?
    private var started = Date()
    override func hitTest(_ point:NSPoint) -> NSView? { nil }

    func start(_ item:MediaItem, url:URL, in host:NSView) {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        alphaValue = 0
        host.addSubview(self)
        if let vlc = VLC.shared, let handle = vlc.makePlayer(url,item.metadata,preview:true) {
            player = handle
            vlc.attach(handle,Unmanaged.passUnretained(self).toOpaque())
            vlc.muteAudio(handle,1)
            guard vlc.play(handle) == 0 else { stop(); return }
        } else {
            let av = AVPlayer(url:url)
            av.isMuted = true
            av.volume = 0
            let surface = AVPlayerLayer(player:av)
            surface.frame = bounds
            layer?.addSublayer(surface)
            native = surface
            av.play()
        }
        timer = Timer.scheduledTimer(withTimeInterval:0.15,repeats:true) { [weak self] _ in self?.check() }
    }

    private func check() {
        guard window?.isVisible == true else {stop();return}
        if let player, let vlc = VLC.shared {
            if vlc.state(player) >= 5 {stop();return}
            if alphaValue == 0, let stats = vlc.counters(player), stats.displayed > 0 {
                alphaValue = 1
            }
        } else if native?.isReadyForDisplay == true {
            alphaValue = 1
        }
        if alphaValue == 0 && Date().timeIntervalSince(started) > 12 {stop()}
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        native?.player?.pause()
        native?.player = nil
        native = nil
        removeFromSuperview()
        guard let player, let vlc = VLC.shared else { return }
        self.player = nil
        let address = UInt(bitPattern:player)
        DispatchQueue.global().async { [self] in
            let handle = Handle(bitPattern:address)!
            vlc.stop(handle)
            vlc.release(handle)
            DispatchQueue.main.async { _ = self }
        }
    }
}

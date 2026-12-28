import AppKit
import AVKit
import AVFoundation

// Load the user's installed VLC 3 at runtime so a Mac without VLC can use AVKit.
typealias Handle = OpaquePointer
struct VLC {
    private(set) static var shared = VLC()
    private let releaseEngine: @convention(c) (Handle) -> Void
    static func refreshCaptionStyle() {
        // VLC reads font options at engine creation. Existing players retain
        // their own instance until they finish, without retuning the stream.
        guard let previous=shared,let replacement=VLC() else{return}
        shared=replacement
        previous.releaseEngine(previous.instance)
    }
    let audioCallbacks: SpatialAudio.SetCallbacks?
    let audioFormat: SpatialAudio.SetFormat?
    let clock: SpatialAudio.Clock?
    let instance: Handle
    let location: @convention(c) (Handle, UnsafePointer<CChar>) -> Handle?
    let option: @convention(c) (Handle, UnsafePointer<CChar>) -> Void
    let getTracks: (@convention(c) (Handle,UnsafeMutablePointer<UnsafeMutablePointer<UnsafeRawPointer?>?>) -> UInt32)?
    let freeTracks: (@convention(c) (UnsafeMutablePointer<UnsafeRawPointer?>,UInt32) -> Void)?
    private let describeSubtitles: @convention(c) (Handle) -> UnsafeRawPointer?
    private let releaseDescriptions: @convention(c) (UnsafeRawPointer) -> Void
    let subtitle: @convention(c) (Handle) -> Int32
    let selectSubtitle: @convention(c) (Handle, Int32) -> Int32

    func subtitles(_ player:Handle) -> [StreamSubtitle] {
        guard let head=describeSubtitles(player) else{return []}
        defer {releaseDescriptions(head)}
        // VLC 3 libvlc_track_description_t: ID, C string, next node.
        var next:UnsafeRawPointer?=head
        var tracks=[StreamSubtitle]()
        while let node=next {
            let id=node.load(as:Int32.self)
            let name=node.load(fromByteOffset:8,as:UnsafePointer<CChar>?.self)
            if id != -1 {
                tracks.append(StreamSubtitle(id:id,label:name.flatMap{String(validatingUTF8:$0)} ?? "Track \(tracks.count+1)"))
            }
            next=node.load(fromByteOffset:16,as:UnsafeRawPointer?.self)
        }
        return tracks
    }

    let audioTrack, videoTrack: (@convention(c) (Handle) -> Int32)?
    let currentMedia: @convention(c) (Handle) -> Handle?
    let readStats: @convention(c) (Handle, UnsafeMutableRawPointer) -> Int32

    func counters(_ player: Handle) -> (video: Int32, audio: Int32, displayed: Int32)? {
        guard let media = currentMedia(player) else { return nil }
        defer { releaseMedia(media) }
        // libvlc_media_stats_t in VLC 3 consists of 15 four-byte fields.
        // Use decoded pictures, not display refreshes of the last picture.
        var fields = [Int32](repeating: 0, count: 15)
        guard fields.withUnsafeMutableBytes({ readStats(media, $0.baseAddress!) }) != 0 else { return nil }
        return (fields[6], fields[7], fields[8])
    }

    func spatialOutput(_ player: Handle, volume: Float) -> SpatialAudio? {
        guard let audioCallbacks, let audioFormat, let clock else { return nil }
        let output = SpatialAudio(clock:clock)
        output.renderer.volume = volume
        output.attach(player,callbacks:audioCallbacks,setup:audioFormat)
        return output
    }

    func makePlayer(_ url:URL,_ metadata:[String:String],preview:Bool=false,selectableSubtitles:Bool=false) -> Handle? {
        guard let media = location(instance,url.absoluteString) else { return nil }
        defer { releaseMedia(media) }
        for (key, value) in metadata where !value.contains("\n") && !value.contains("\r") {
            switch key.lowercased() {
            case "http-user-agent","user-agent","user_agent": option(media,":http-user-agent="+value)
            case "http-referrer","http-referer","referer": option(media,":http-referrer="+value)
            case "network-caching","live-caching":
                if let ms=Int(value),(0...60000).contains(ms){option(media,":"+key.lowercased()+"="+String(ms))}
            default: break
            }
        }
        // VLC's raw PCM decoder can pass Matroska speakers in file order.
        // Prefer libavcodec to normalize them to VLC's channel order.
        if url.pathExtension.lowercased() == "mkv" {
            option(media,":codec=avcodec,all")
        }
        if preview {option(media,":no-audio")}
        if selectableSubtitles {
            // Leave the subtitle decoder enabled without automatically choosing a track.
            option(media,":sub-track=2147483647")
        } else {
            option(media,":no-spu")
        }
        guard let p = create(media) else { return nil }
        return p
    }

    let create: @convention(c) (Handle) -> Handle?
    let releaseMedia, release, stop, pause: @convention(c) (Handle) -> Void
    let attach: @convention(c) (Handle, UnsafeMutableRawPointer) -> Void
    let play, state, seekable: @convention(c) (Handle) -> Int32
    let length, time: @convention(c) (Handle) -> Int64
    let setRate: @convention(c) (Handle,Float) -> Int32
    let seek: @convention(c) (Handle, Int64) -> Void
    let muteAudio: @convention(c) (Handle, Int32) -> Void
    let volume: @convention(c) (Handle, Int32) -> Int32
    init?() {
        let root = "/Applications/VLC.app/Contents/MacOS"
        guard dlopen(root+"/lib/libvlccore.9.dylib", RTLD_GLOBAL | RTLD_NOW) != nil,
              let lib = dlopen(root+"/lib/libvlc.dylib", RTLD_GLOBAL | RTLD_NOW) else { return nil }
        setenv("VLC_PLUGIN_PATH", root+"/plugins", 1)
        enum Fault: Error { case missing }
        func load<T>(_ name: String) throws -> T {
            guard let address = dlsym(lib,"libvlc_"+name) else { throw Fault.missing }
            return unsafeBitCast(address, to: T.self)
        }
        do {
            audioCallbacks = try? load("audio_set_callbacks")
            audioFormat = try? load("audio_set_format_callbacks")
            clock = try? load("clock")
            location = try load("media_new_location")
            option = try load("media_add_option")
            currentMedia = try load("media_player_get_media")
            getTracks = try? load("media_tracks_get")
            freeTracks = try? load("media_tracks_release")
            describeSubtitles = try load("video_get_spu_description")
            releaseDescriptions = try load("track_description_list_release")
            subtitle = try load("video_get_spu")
            selectSubtitle = try load("video_set_spu")
            audioTrack = try? load("audio_get_track")
            videoTrack = try? load("video_get_track")
            readStats = try load("media_get_stats")
            create = try load("media_player_new_from_media")
            releaseMedia = try load("media_release")
            release = try load("media_player_release")
            stop = try load("media_player_stop")
            pause = try load("media_player_pause")
            attach = try load("media_player_set_nsobject")
            play = try load("media_player_play")
            state = try load("media_player_get_state")
            seekable = try load("media_player_is_seekable")
            length = try load("media_player_get_length")
            time = try load("media_player_get_time")
            setRate = try load("media_player_set_rate")
            seek = try load("media_player_set_time")
            volume = try load("audio_set_volume")
            muteAudio = try load("audio_set_mute")
            let start: @convention(c) (Int32, UnsafePointer<UnsafePointer<CChar>?>) -> Handle? = try load("new")
            releaseEngine = try load("release")
            let args = (["--intf=dummy", "--no-video-title-show", "--vout=macosx", "--quiet", "--no-lua", "--no-sub-autodetect-file"] + CaptionStyle.read().vlcOptions).map { (s: String) in strdup(s) }
            defer { args.forEach { free($0) } }
            guard let engine = start(Int32(args.count),args.map { UnsafePointer<CChar>($0) }) else { return nil }
            instance = engine
        } catch { return nil }
    }
}

private var activeTV: TVWindow?
private var growingPlayer:TVWindow?

// Opening a recording must not close the live window that owns its capture.
func focusGrowingRecording(){growingPlayer?.window?.makeKeyAndOrderFront(nil)}
func watchActiveRecording(_ url:URL,title:String,done:@escaping()->Void){
    growingPlayer?.window?.close()
    Multiview.current?.close()
    if activeTV?.record.recording == nil {activeTV?.window?.close()}
    let liveWindow=activeTV
    let wasAudible=(liveWindow?.volume.doubleValue ?? 0)>0
    if wasAudible {liveWindow?.mute()}
    let tv=TVWindow(url,title,[:],false)
    growingPlayer=tv
    tv.finishGrowing={ [weak liveWindow] in
        if wasAudible, let liveWindow, liveWindow.volume.doubleValue==0 {liveWindow.mute()}
        done()
    }
    tv.showWindow(nil)
    tv.window?.makeKeyAndOrderFront(nil)
    tv.useNative()
}

var showUpNext:Bool {
    get { UserDefaults.standard.object(forKey:"showUpNext") as? Bool ?? true }
    set {
        UserDefaults.standard.set(newValue,forKey:"showUpNext")
        activeTV?.refreshPreview()
    }
}
func startMultiview(_ channels:[MediaItem],source:String) -> Bool {
    guard activeTV?.record.recording == nil else{return false}
    growingPlayer?.window?.close()
    activeTV?.window?.close()
    Multiview.present(channels,source:source)
    return true
}

func saveCurrentPlayback(){growingPlayer?.window?.close();Multiview.current?.close();activeTV?.checkpoint(closing:true);activeTV?.timeShift?.stop()}
func canSurf(_ source:String,_ id:String)->Bool {
    guard let player=activeTV,player.ticket?.source==source,player.ticket?.item.id==id else{return false}
    return player.record.recording==nil
}
func playMedia(_ url: URL, title: String, metadata: [String:String], live:Bool = false, ticket:WatchTicket?=nil, upcoming:ArraySlice<MediaItem> = [], programAt: ((Date)->Programme?)? = nil, surf:((String)->Void)?=nil) {
    let switching=live && activeTV?.live==true
    let priorVolume=switching ? activeTV?.volume.doubleValue:nil
    let fullScreen=switching && activeTV?.window?.styleMask.contains(.fullScreen)==true
    let floatingFrame=switching && activeTV?.window?.level == .floating ? activeTV?.window?.frame:nil
    let priorFrame=switching && activeTV?.window?.styleMask.contains(.fullScreen)==false && activeTV?.window?.level == .normal ? activeTV?.window?.frame:nil
    growingPlayer?.window?.close()
    activeTV?.window?.close()
    Multiview.current?.close()
    let tv = TVWindow(url, title, metadata,live)
    tv.surf=surf
    if let priorFrame {tv.window?.setFrame(priorFrame,display:false)}
    tv.startVolume=priorVolume ?? 80
    tv.ticket=ticket
    tv.upcoming=upcoming
    tv.programAt=programAt
    activeTV = tv
    tv.showWindow(nil)
    tv.window?.makeKeyAndOrderFront(nil)
    tv.start()
    if let floatingFrame {
        tv.togglePiP()
        tv.window?.setFrame(floatingFrame,display:true)
    }else if fullScreen {tv.expand()}
}

private final class PlaybackSlider: NSSlider {
    private(set) var dragging = false
    var commit: (() -> Void)?

    // Live values are milliseconds from the program start. VOD fills to the playhead.
    var live = false
    var available: ClosedRange<Double>? {
        didSet { if oldValue != available { needsDisplay = true } }
    }
    var preview: ((Double?) -> Void)?
    private var hoverArea:NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea {removeTrackingArea(hoverArea)}
        guard live else{return}
        let area=NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInKeyWindow,.mouseEnteredAndExited,.mouseMoved],owner:self)
        addTrackingArea(area)
        hoverArea=area
    }
    override func mouseMoved(with event:NSEvent) {
        guard live,!dragging,track.width>0 else{return}
        let fraction=(convert(event.locationInWindow,from:nil).x-track.minX)/track.width
        preview?(clamped(min(1,max(0,fraction))*maxValue))
    }
    override func mouseExited(with event:NSEvent) {
        if !dragging {preview?(nil)}
    }
    private var track: NSRect {
        NSRect(x:6, y:bounds.midY-2, width:max(0,bounds.width-12), height:4)
    }
    private func x(_ value:Double) -> CGFloat {
        track.minX + track.width * min(1,max(0,value / max(1,maxValue)))
    }
    private var thumb:NSRect {
        NSRect(x:x(doubleValue)-6,y:bounds.midY-6,width:12,height:12)
    }
    override func draw(_ dirtyRect:NSRect) {
        let rail=NSBezierPath(roundedRect:track,xRadius:2,yRadius:2)
        NSColor.white.withAlphaComponent(0.31).setFill()
        rail.fill()
        let fill=live ? available : 0...max(0,doubleValue)
        if let fill {
            let left=x(fill.lowerBound), width=x(fill.upperBound)-left
            let rect=NSRect(x:left,y:track.minY,width:width,height:track.height)
            (live ? NSColor(srgbRed:0.47,green:0.73,blue:1,alpha:1) : trackFillColor ?? .controlAccentColor).setFill()
            NSBezierPath(roundedRect:rect,xRadius:min(width/2,2),yRadius:2).fill()
        }
        if maxValue>1 {
            NSColor.white.setFill()
            if live {
                let marker=NSRect(x:thumb.midX-1.5,y:bounds.midY-7,width:3,height:14)
                NSBezierPath(roundedRect:marker,xRadius:1.5,yRadius:1.5).fill()
            } else {
                NSBezierPath(ovalIn:thumb).fill()
            }
        }
    }
    func clamped(_ value:Double)->Double {
        guard let limits=available else{return value}
        return min(limits.upperBound,max(limits.lowerBound,value))
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let knob=thumb
        let width=track.width
        guard width > 0 else { return }
        let down = convert(event.locationInWindow, from: nil)
        let offset = knob.contains(down) ? down.x - knob.midX : 0
        let initialX = event.locationInWindow.x
        dragging = true
        var current = event
        while true {
            let x = down.x + (current.locationInWindow.x - initialX) - offset
            let fraction = min(1, max(0, (x - track.minX) / width))
            doubleValue = clamped(minValue + fraction * (maxValue - minValue))
            if let action { sendAction(action, to: target) }
            guard current.type != .leftMouseUp,
                  let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            current = next
        }
        dragging = false
        preview?(nil)
        commit?()
    }
}

// Inspect the source independently of the player's volume and mute settings.
// Only trust a complete decode of every audio track through EOF.
private final class EpisodeSilenceCheck {
    private let process = Process()
    private(set) var silent = false

    init(url: URL, metadata: [String:String], position: Int64, duration: Int64) {
        let tool = MovieDownload(MediaItem(title:"Episode", metadata:metadata), url, FileManager.default.temporaryDirectory)
        guard let ffmpeg = tool.ffmpeg else { return }
        var args = ["-nostdin", "-nostats", "-hide_banner", "-xerror"]
        if !url.isFileURL {
            guard ["http","https"].contains(url.scheme?.lowercased() ?? "") else { return }
            args += ["-protocol_whitelist","http,https,tcp,tls,crypto,httpproxy",
                     "-rw_timeout","6000000","-user_agent",tool.agent]
            if let ref = tool.referrer { args += ["-referer",ref] }
        }
        // VLC's last timestamp can lag the last frame slightly. This half
        // second has already played before we start checking.
        let start = position + 500
        let expected = (duration - start) * 48
        args += ["-ss",String(Double(start)/1000),"-i",url.isFileURL ? url.path : url.absoluteString,
                 "-map","0:a","-af","aresample=48000,astats=measure_perchannel=none:measure_overall=Peak_level+Number_of_samples",
                 "-f","null","-"]
        let pipe = Pipe()
        process.executableURL = ffmpeg
        process.arguments = args
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch { return }
        DispatchQueue.main.asyncAfter(deadline:.now()+20) { [weak self] in self?.cancel() }
        DispatchQueue.global(qos:.utility).async { [weak self, process] in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return }
            let lines = String(decoding:data, as:UTF8.self).split(separator:"\n").filter { $0.hasPrefix("[Parsed_astats_") }
            let peaks = lines.filter { $0.contains("Peak level dB:") }
            let samples = lines.filter { $0.contains("Number of samples:") }
            guard !peaks.isEmpty, peaks.count == samples.count,
                  peaks.allSatisfy({ $0.hasSuffix("Peak level dB: -inf") }),
                  samples.allSatisfy({ line in
                      guard let value = line.split(separator:" ").last, let count = Int64(value) else { return false }
                      return count >= expected - 4800 && count <= expected + 4800
                  }) else { return }
            DispatchQueue.main.async { [weak self] in self?.silent = true }
        }
    }

    func cancel() {
        if process.isRunning { process.terminate() }
    }
}

private final class FloatingSurface:NSView {
    var activity:(()->Void)?
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseDown(with event:NSEvent) { window?.performDrag(with:event) }
    override func mouseMoved(with event:NSEvent) { activity?() }
    override func mouseEntered(with event:NSEvent) { activity?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeAlways,.mouseMoved,.mouseEnteredAndExited,.inVisibleRect],owner:self,userInfo:nil))
    }
}

// Owned by a player window, never by background recordings or channel previews.
final class PlaybackIdle {
    private var activity: NSObjectProtocol?
    private var cursorHidden = false
    private var timer: Timer?

    func playing(_ active: Bool) {
        if active, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Relay video playback")
        } else if !active, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    func restoreCursor() {
        guard cursorHidden else { return }
        NSCursor.setHiddenUntilMouseMoves(false)
        cursorHidden = false
    }

    func schedule(in window: NSWindow?, onIdle: @escaping () -> Bool) {
        restoreCursor()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self, weak window] _ in
            guard let self, let window, onIdle(), window.isKeyWindow, window.isVisible,
                  NSEvent.pressedMouseButtons == 0,
                  NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
            else { return }
            NSCursor.setHiddenUntilMouseMoves(true)
            self.cursorHidden = true
        }
    }

    func stop() {
        timer?.invalidate()
        restoreCursor()
        playing(false)
    }

    deinit { stop() }
}

private final class TVWindow: NSWindowController, NSWindowDelegate {
    var url: URL, metadata: [String:String]
    var upcoming: ArraySlice<MediaItem> = []
    private var switchingEpisode = false
    let live:Bool
    var startVolume=80.0
    var surf:((String)->Void)?
    var ticket:WatchTicket?
    let screenView = NSView()
    let status = NSTextField(labelWithString: "Connecting…")
    let toggle = NSButton()
    let seek = PlaybackSlider()
    private var pendingSeek: (seconds: Double, deadline: Double)?
    private var lastUpdate = 0.0
    private var lastSample: (milliseconds: Int64, time: Double)?
    let volume = NSSlider()
    var timer: Timer?
    var monitor: Any?
    let controls = NSStackView()
    var motion:Any?
    private let idle = PlaybackIdle()
    let record=LiveRecordButton()
    var timeShift:LiveTimeShift?
    private let liveButton=NSButton()
    private let timePreview=NSTextField(labelWithString:"")
    private var timelineStart:Date?
    private var hasProgram=false
    private lazy var guideClock:DateFormatter = {
        let formatter=DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    private func showTimePreview(_ value:Double?) {
        guard let value,seek.isEnabled,let start=timelineStart else {
            timePreview.isHidden=true
            return
        }
        let end=start.addingTimeInterval(seek.maxValue/1000)
        let target=start.addingTimeInterval(value/1000)
        let edge=liveRange?.end.seconds ?? native?.currentItem?.duration.seconds
        let seconds=edge.map{$0-sliderStart-value/1000} ?? Date().timeIntervalSince(target)
        let delay=seconds.isFinite ? max(0,seconds):0
        let offset=delay<=1 ? "Live":"−"+clock(Int64(delay*1000))
        let span=guideClock.string(from:start)+" – "+guideClock.string(from:end)
        let short=DateFormatter.localizedString(from:target,dateStyle:.none,timeStyle:.medium)+"  "+offset
        timePreview.stringValue=hasProgram ? "  "+span+"   ·   "+short+"  ":"  "+short+"  "
        if hasProgram && timePreview.intrinsicContentSize.width > seek.bounds.width {
            timePreview.stringValue=span+"\n"+short
        }
        timePreview.isHidden=false
    }
    private let rewindButton=NSButton()
    private let forwardButton=NSButton()
    private var liveRange:CMTimeRange?
    private let spacer = NSView()
    private var sliderStart = 0.0
    private var bufferFailed=false
    private var closed=false
    let captions=RelayCaptions()
    private var sleepTimer: Timer?
    var programAt: ((Date)->Programme?)?
    private var liveSleepEnd: Date?
    private var endLabel:String {
        live ? "End of program" : ticket?.item.kind == "series" ? "End of episode" : ticket == nil ? "End of recording" : "End of movie"
    }
    // Map the buffered playhead back to the guide clock. Keep the same
    // anchor through a pause or seek, even as the seekable range slides.
    private var guideOrigin: Date?
    private func guideDate() -> Date {
        if let item=native?.currentItem, let date=item.currentDate(){return date}
        if let native, let guideOrigin, native.currentTime().seconds.isFinite {
            return guideOrigin.addingTimeInterval(native.currentTime().seconds)
        }
        return Date()
    }
    private func currentProgramEnd() -> Date? {
        let date = guideDate()
        guard let end = programAt?(date)?.end, end > date else{return nil}
        return end
    }
    private func stats() async -> PlaybackStats {
        if let player,let vlc=VLC.shared {return vlc.statistics(player)}
        if let item=native?.currentItem {return await PlaybackStats.native(item)}
        return PlaybackStats()
    }
    private var speed: Float { captions.playbackRate ?? 1 }
    private func changeSpeed(_ rate:Float) {
        guard !live, (0.5...2).contains(rate) else { return }
        if let player, let vlc = VLC.shared, vlc.setRate(player,rate) != 0 {
            captions.display("Speed unavailable",temporary:true)
            return
        }
        captions.playbackRate = rate
        lastSample = nil
        native?.defaultRate = rate
        if let native,native.rate != 0 {native.rate = rate}
    }
    private func setSleepTimer(_ minutes:Int) {
        if minutes == -1, live {
            guard let end=currentProgramEnd() else {
                captions.display("No current program in the guide.",temporary:true)
                return
            }
            liveSleepEnd=end
        } else {liveSleepEnd=nil}
        captions.sleepAtEnd = minutes == -1
        if captions.sleepAtEnd {nextPanel.isHidden=true}
        sleepTimer?.invalidate()
        sleepTimer = nil
        if minutes > 0 {
            sleepTimer = Timer.scheduledTimer(withTimeInterval:Double(minutes)*60,repeats:false) { [weak self] _ in
                self?.window?.close()
            }
        }
        captions.sleepUntil = sleepTimer?.fireDate
        captions.icon()
    }
    var nativeView:AVPlayerView?
    private var fadeLink:CADisplayLink?
    private var fadeStart=0.0,fadeDuration=0.0
    private var fadeFrom:CGFloat=0,fadeTo:CGFloat=0
    private func applyOpacity(_ alpha:CGFloat){
        // One clock drives the overlay and the AppKit titlebar buttons. The
        // video view and caption text are siblings, never part of this fade.
        func apply(_ view:NSView){
            view.alphaValue=alpha
            view.isHidden=alpha==0 && fadeTo==0
        }
        apply(controls)
        apply(seek)
        if alpha==0 {timePreview.isHidden=true}
        for type in [NSWindow.ButtonType.closeButton,.miniaturizeButton,.zoomButton]{
            guard let light=window?.standardWindowButton(type) else {continue}
            if normalWindow != nil && type != .closeButton {
                light.isHidden = true
                light.alphaValue = 0
            } else { apply(light) }
        }
    }
    private func showControls(_ visible:Bool){
        let target:CGFloat=visible ? 1:0
        guard target != fadeTo else{return}
        fadeFrom=controls.alphaValue
        fadeTo=target
        fadeStart=CACurrentMediaTime()
        fadeDuration=(visible ? 0.18:0.24)*Double(abs(fadeTo-fadeFrom))
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || fadeDuration<0.01{
            fadeLink?.invalidate();fadeLink=nil
            applyOpacity(target);return
        }
        applyOpacity(fadeFrom)
        if fadeLink==nil{
            let link=screenView.displayLink(target:self,selector:#selector(stepFade))
            fadeLink=link
            link.add(to:.main,forMode:.common)
        }
    }
    @objc private func stepFade(){
        let t=max(0,min(1,(CACurrentMediaTime()-fadeStart)/fadeDuration))
        if t>=1{
            fadeLink?.invalidate();fadeLink=nil
            applyOpacity(fadeTo)
        }else{
            let ease=CGFloat(t*t*(3-2*t))
            applyOpacity(fadeFrom+(fadeTo-fadeFrom)*ease)
        }
    }
    // Keep the same VLC drawable or AVPlayer, including the live buffer,
    // while the player moves between its normal and floating frames.
    let pip = NSButton()
    private let floatingSurface = FloatingSurface()
    private var normalWindow:NSWindow?
    private var compactHidden:[NSView] = []
    private var pipAfterExit = false
    private var restoreFullScreen = false

    private func movePlayback(from old:NSWindow,to new:NSWindow) {
        let content = old.contentView
        old.delegate = nil
        old.contentView = nil
        old.orderOut(nil)
        window = new
        new.title = old.title
        new.contentView = content
        new.delegate = self
        new.acceptsMouseMovedEvents = true
        new.makeKeyAndOrderFront(nil)
    }

    @objc func togglePiP() {
        guard let w = window, !pipAfterExit else{return}
        if w.styleMask.contains(.fullScreen) {
            pipAfterExit = true
            restoreFullScreen = true
            w.toggleFullScreen(nil)
            return
        }
        if let original = normalWindow {
            normalWindow = nil
            floatingSurface.removeFromSuperview()
            movePlayback(from:w,to:original)
            compactHidden.forEach { $0.isHidden = false }
            compactHidden.removeAll()
            controls.spacing = 12
            if restoreFullScreen {
                restoreFullScreen = false
                original.toggleFullScreen(nil)
            }
        } else {
            normalWindow = w
            let visible = w.screen?.visibleFrame ?? w.frame
            compactHidden = controls.arrangedSubviews.filter {
                ![toggle,nextEpisode,spacer,pip,captions.button,record].contains($0) && !$0.isHidden
            }
            compactHidden.forEach { $0.isHidden = true }
            controls.spacing = 8
            // macOS allows nonactivating panels to accompany another app
            // in its own full-screen Space. Set this style at creation time.
            let panel = NSPanel(contentRect:NSRect(x:visible.maxX-448,y:visible.minY+16,width:432,height:243),
                                styleMask:[.titled,.closable,.resizable,.fullSizeContentView,.nonactivatingPanel],
                                backing:.buffered,defer:false)
            panel.isReleasedWhenClosed = false
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.titlebarSeparatorStyle = .none
            panel.appearance = w.appearance
            panel.backgroundColor = .black
            panel.contentMinSize = NSSize(width:336,height:189)
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces,.canJoinAllApplications,.fullScreenAuxiliary,.stationary,.ignoresCycle]
            panel.contentAspectRatio = NSSize(width:16,height:9)
            movePlayback(from:w,to:panel)
            if let host = panel.contentView {
                floatingSurface.frame = host.bounds
                floatingSurface.autoresizingMask = [.width,.height]
                floatingSurface.activity = { [weak self] in self?.mouseActivity() }
                host.addSubview(floatingSurface,positioned:.above,relativeTo:screenView)
            }
        }
        let label = normalWindow == nil ? "Picture in Picture" : "Return to player"
        pip.toolTip = label
        pip.image = NSImage(systemSymbolName:normalWindow == nil ? "pip.enter":"pip.exit",accessibilityDescription:label)
        pip.setAccessibilityLabel(label)
        applyOpacity(controls.alphaValue)
        mouseActivity()
    }

    let nextEpisode = NSButton()
    let nextPanel = NSView()
    let nextTime = NSTextField(labelWithString:"")
    let nextTitle = NSTextField(labelWithString:"")
    let nextArt = NSImageView()
    let playNext = NSButton()
    let cancelNext = NSButton()
    private var artwork:URLSessionDataTask?
    private var dismissed = false
    private var silentDeadline:Double?
    private var promptBottom:NSLayoutConstraint?

    private func installPrompts(_ host:NSView) {
        func action(_ button:NSButton,_ symbol:String,_ selector:Selector) {
            button.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.target = self
            button.action = selector
            button.contentTintColor = .white
        }
        action(playNext,"play.fill",#selector(advanceNow))
        action(cancelNext,"xmark",#selector(cancelAutoplay))
        for (button,label) in [(playNext,"Play next episode"),(cancelNext,"Cancel autoplay")] {
            button.toolTip = label
            button.setAccessibilityLabel(label)
        }
        nextPanel.translatesAutoresizingMaskIntoConstraints = false
        nextPanel.wantsLayer = true
        nextPanel.layer?.backgroundColor = NSColor(calibratedRed:0.065,green:0.075,blue:0.09,alpha:0.96).cgColor
        nextPanel.layer?.cornerRadius = 10
        nextPanel.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        nextPanel.layer?.borderWidth = 1
        host.addSubview(nextPanel)
        nextPanel.isHidden = true
        let bottom = nextPanel.bottomAnchor.constraint(equalTo:controls.topAnchor,constant:-16)
        promptBottom = bottom
        NSLayoutConstraint.activate([bottom,nextPanel.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-16)])
        nextTime.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        nextTime.textColor = .lightGray
        nextTitle.font = .systemFont(ofSize:13,weight:.semibold)
        nextTitle.textColor = .white
        nextTitle.lineBreakMode = .byTruncatingTail
        nextTitle.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        nextArt.imageScaling = .scaleProportionallyUpOrDown
        nextArt.contentTintColor = playerAccent
        for view in [nextArt,nextTime,nextTitle,playNext,cancelNext] {
            view.translatesAutoresizingMaskIntoConstraints = false
            nextPanel.addSubview(view)
        }
        NSLayoutConstraint.activate([
            nextPanel.widthAnchor.constraint(equalToConstant:304),nextPanel.heightAnchor.constraint(equalToConstant:76),
            nextArt.leadingAnchor.constraint(equalTo:nextPanel.leadingAnchor,constant:12),
            nextArt.centerYAnchor.constraint(equalTo:nextPanel.centerYAnchor),
            nextArt.widthAnchor.constraint(equalToConstant:56),nextArt.heightAnchor.constraint(equalToConstant:56),
            nextTime.leadingAnchor.constraint(equalTo:nextArt.trailingAnchor,constant:8),
            nextTime.topAnchor.constraint(equalTo:nextPanel.topAnchor,constant:16),
            nextTitle.leadingAnchor.constraint(equalTo:nextTime.leadingAnchor),
            nextTitle.topAnchor.constraint(equalTo:nextTime.bottomAnchor,constant:4),
            nextTitle.trailingAnchor.constraint(equalTo:playNext.leadingAnchor,constant:-4),
            playNext.centerYAnchor.constraint(equalTo:nextPanel.centerYAnchor),
            playNext.widthAnchor.constraint(equalToConstant:36),playNext.heightAnchor.constraint(equalToConstant:40),
            playNext.trailingAnchor.constraint(equalTo:cancelNext.leadingAnchor),
            cancelNext.centerYAnchor.constraint(equalTo:playNext.centerYAnchor),
            cancelNext.trailingAnchor.constraint(equalTo:nextPanel.trailingAnchor,constant:-8),
            cancelNext.widthAnchor.constraint(equalToConstant:32),cancelNext.heightAnchor.constraint(equalToConstant:40)
        ])
    }

    private func prepareEpisode() {
        guard ticket?.item.kind == "series" else{return}
        silentDeadline = nil
        dismissed = false
        nextEpisode.isHidden = upcoming.isEmpty
        nextEpisode.isEnabled = !upcoming.isEmpty
        refreshPreview()
    }

    func refreshPreview() {
        artwork?.cancel()
        artwork = nil
        nextPanel.isHidden = true
        silentDeadline = nil
        guard showUpNext, let item = ticket?.item, item.kind == "series" else {return}
        if let next = upcoming.first {
            nextTitle.stringValue = next.title.isEmpty ? "S\(next.season) E\(next.episode)" : next.title
            nextTitle.toolTip = nextTitle.stringValue
            nextArt.image = NSImage(systemSymbolName:"tv",accessibilityDescription:nil)
            if let link = [next.seriesPoster,item.seriesPoster,next.cover,next.logo].compactMap({$0}).compactMap({URL(string:$0)}).first(where:{["https","http"].contains($0.scheme)}) {
                artwork = URLSession.shared.dataTask(with:link) { [weak self] data,_,_ in
                    guard let data, data.count < 12000000 else{return}
                    DispatchQueue.main.async {
                        guard let self, self.upcoming.first?.id == next.id, let image = NSImage(data:data) else{return}
                        self.nextArt.image = image
                    }
                }
                artwork?.resume()
            }
        }
    }

    private func prompts(_ position:Int64,_ total:Int64,_ state:Int32) {
        guard ticket?.item.kind == "series", !switchingEpisode, showUpNext else{return}
        let active = (state == 3 || state == 4) && !captions.menuVisible && !captions.sleepAtEnd
        let lift = captions.panel.isHidden ? 16 : max(16,captions.panel.frame.maxY - 36)
        promptBottom?.constant = -min(lift,max(16,screenView.bounds.height-136))
        guard active, !dismissed, !upcoming.isEmpty, total > 0 else {nextPanel.isHidden = true;return}
        let left = silentDeadline.map { max(0,$0-CACurrentMediaTime()) } ?? Double(total-position)/1000/Double(speed)
        nextPanel.isHidden = left > 15 || total < 30000
        if !nextPanel.isHidden {
            nextTime.stringValue = "Up Next  ·  \(max(1,Int(ceil(left))))s"
        }
    }

    @objc func advanceNow() {
        guard !switchingEpisode, !upcoming.isEmpty else{return}
        dismissed = false
        if captions.sleepAtEnd {setSleepTimer(0)}
        playbackEnded()
    }
    @objc func cancelAutoplay() {
        dismissed = true
        silentDeadline = nil
        nextPanel.isHidden = true
    }

    func windowDidEnterFullScreen(_ notification:Notification){applyOpacity(controls.alphaValue)}
    func windowDidExitFullScreen(_ notification:Notification){
        applyOpacity(controls.alphaValue)
        if pipAfterExit {
            pipAfterExit = false
            DispatchQueue.main.async { [weak self] in self?.togglePiP() }
        }
    }
    func windowDidFailToExitFullScreen(_ window:NSWindow) { pipAfterExit = false; restoreFullScreen = false }
    func showOnMovement(){
        applyOpacity(0)
        window?.acceptsMouseMovedEvents=true
        motion=NSEvent.addLocalMonitorForEvents(matching:[.mouseMoved,.leftMouseDown,.rightMouseDown,.leftMouseDragged,.rightMouseDragged,.leftMouseUp,.rightMouseUp]){[weak self] event in
            if let self, event.window === self.window {self.mouseActivity()}
            return event
        }
        scheduleHide()
    }
    func windowDidResignKey(_ notification:Notification){idle.restoreCursor()}
    func windowDidBecomeKey(_ notification:Notification){scheduleHide()}
    func mouseActivity(){
        showControls(true)
        scheduleHide()
    }
    private func scheduleHide(){
        idle.schedule(in:window){[weak self] in
            guard let self else{return false}
            if self.captions.menuVisible || self.seek.dragging {self.scheduleHide();return false}
            self.showControls(false)
            return true
        }
    }
    var player: Handle?
    var spatialAudio: SpatialAudio?
    var native: AVPlayer?
    var observation: NSKeyValueObservation?
    var started = Date()
    var playing = false

    init(_ url: URL, _ title: String, _ metadata: [String:String], _ live:Bool) {
        self.live=live
        self.url = url
        self.metadata = metadata
        let w = NSWindow(contentRect: NSMakeRect(0,0,960,588), styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView], backing:.buffered, defer:false)
        super.init(window:w)
        if live{record.configure(url,title,metadata)}
        w.title = title
        w.titlebarAppearsTransparent=true
        w.titleVisibility = .hidden
        w.titlebarSeparatorStyle = .none
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.backgroundColor = .black
        w.appearance = NSAppearance(named:.darkAqua)
        w.contentMinSize = NSSize(width:live ? 740:560,height:320)
        w.collectionBehavior = [.fullScreenPrimary]
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }
    func start() {
        prepareEpisode()
        let minutes = live ? LiveTimeShift.minutes : 0
        if minutes > 0 {
            let buffer=LiveTimeShift()
            timeShift=buffer
            if buffer.start(url,metadata:metadata,minutes:minutes,completion:{[weak self] local in
                guard let self,!self.closed else{return}
                if let local {
                    self.useNative(local)
                    self.record.capture = { [weak self] in
                        guard let player = self?.native, player.currentItem?.status == .readyToPlay else {
                            throw Failure("Live TV is still loading.")
                        }
                        return try buffer.clip(at:player.currentTime().seconds)
                    }
                }
                else{self.timeShift=nil;self.bufferFailed=true;self.startDirect()}
            }){
                installControls()
                record.isEnabled = false
                status.stringValue="Buffering live TV…"
                mouseActivity()
                return
            }
            timeShift=nil
            bufferFailed=true
        }
        startDirect()
    }
    private func startDirect() {
        if bufferFailed {
            record.isEnabled = true
            for button in [rewindButton, forwardButton, liveButton] { button.removeFromSuperview() }
        }
        guard let v = VLC.shared, let p = v.makePlayer(url,metadata,selectableSubtitles:true) else { useNative(); return }
        player = p
        if controls.superview==nil{installControls()}
        spatialAudio = v.spatialOutput(p,volume:volume.floatValue / 100)
        v.attach(p,Unmanaged.passUnretained(screenView).toOpaque())
        if speed != 1 {changeSpeed(speed)}
        if v.play(p) != 0 { status.stringValue = "Unable to open stream" }
    }
    private var nativeSubtitles:AVMediaSelectionGroup?
    private var nativeSubtitleOutput:AVPlayerItemLegibleOutput?
    private var subtitleDiscovery:Task<Void,Never>?
    private var chosenVLCSubtitle:Int32?

    private func discoverNativeSubtitles() {
        guard nativeSubtitles == nil, subtitleDiscovery == nil, let item=native?.currentItem else{return}
        subtitleDiscovery=Task { @MainActor [weak self] in
            let group=try? await item.asset.loadMediaSelectionGroup(for:.legible)
            guard !Task.isCancelled,let self,self.native?.currentItem === item else{return}
            self.subtitleDiscovery=nil
            self.nativeSubtitles=group
            if let group, group.allowsEmptySelection {item.select(nil,in:group)}
            self.refreshSubtitleMenu()
        }
    }

    private func refreshSubtitleMenu() {
        if let player,let vlc=VLC.shared {
            if chosenVLCSubtitle == nil && vlc.subtitle(player) != -1 {
                _=vlc.selectSubtitle(player,-1)
            }
            if captions.streamMenuVisible {
                captions.updateStreamTracks(StreamSubtitle.menu(vlc.subtitles(player),live:live))
            }
        } else if captions.streamMenuVisible,let group=nativeSubtitles {
            let tracks:[StreamSubtitle]=group.options.enumerated().compactMap { index,track in
                guard track.isPlayable else{return nil}
                // AVFoundation can advertise a forced-only projection alongside
                // the full track. Keep the original option index when filtering.
                if track.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
                   group.options.contains(where:{$0.isPlayable && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) &&
                        $0.extendedLanguageTag==track.extendedLanguageTag && track.extendedLanguageTag != nil}) {return nil}
                let name=track.displayName.isEmpty ? "Track \(index+1)" : track.displayName
                let language=track.extendedLanguageTag.flatMap{Locale(identifier:"en").localizedString(forIdentifier:$0)}
                return StreamSubtitle(id:Int32(index),label:live ? name : (language ?? name))
            }
            captions.updateStreamTracks(StreamSubtitle.menu(tracks,live:live))
        }
    }

    private func leaveSubtitleBuffer() {
        guard let buffer=timeShift else{return}
        guard record.recording == nil else {
            captions.display("Stop recording before clearing the live buffer.",temporary:true)
            return
        }
        captions.stop()
        timeShift=nil
        record.capture=nil
        guideOrigin=nil
        liveRange=nil
        seek.available=nil
        pendingSeek=nil
        lastSample=nil
        playing=false
        started=Date()
        seek.isEnabled=false
        seek.doubleValue=0
        [rewindButton,forwardButton,liveButton].forEach{$0.removeFromSuperview()}
        status.stringValue="Connecting to live…"
        releasePlayer { [weak self] in
            buffer.stop()
            guard let self,!self.closed else{return}
            self.record.isEnabled=true
            self.startDirect()
            self.mouseActivity()
        }
    }

    private func selectStreamSubtitle(_ id:Int32?) -> Bool {
        if let player,let vlc=VLC.shared {
            chosenVLCSubtitle=nil
            let result=vlc.selectSubtitle(player,id ?? -1)
            if result == 0 {chosenVLCSubtitle=id}
            return result == 0 || id == nil
        }
        if let item=native?.currentItem,let group=nativeSubtitles {
            if let id,group.options.indices.contains(Int(id)) {
                item.select(group.options[Int(id)],in:group)
                nativeSubtitleOutput?.suppressesPlayerRendering=true
                return true
            }
            nativeSubtitleOutput?.suppressesPlayerRendering=true
            if group.allowsEmptySelection {item.select(nil,in:group)}
            return id == nil
        }
        return id == nil
    }

    private func installControls(){
        let content = window!.contentView!
        controls.wantsLayer=true
        controls.layer?.backgroundColor=NSColor.black.withAlphaComponent(0.86).cgColor
        controls.edgeInsets=NSEdgeInsets(top:20,left:16,bottom:0,right:16)
        controls.spacing = 12
        controls.orientation = .horizontal
        for view in [screenView,controls] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        func button(_ b:NSButton, _ icon:String, _ title:String, _ action:Selector) {
            b.image = NSImage(systemSymbolName:icon,accessibilityDescription:title)
            b.isBordered = false
            b.toolTip = title
            b.target = self
            b.action = action
            b.widthAnchor.constraint(equalToConstant:24).isActive = true
            controls.addArrangedSubview(b)
        }
        button(toggle,"pause.fill","Play or pause",#selector(togglePlay))
        if ticket?.item.kind == "series" {
            button(nextEpisode,"forward.end.fill","Next episode",#selector(advanceNow))
            nextEpisode.setAccessibilityLabel("Next episode")
        }
        if timeShift != nil {
            button(rewindButton,"gobackward.15","Rewind 15 seconds",#selector(rewindLive))
            button(forwardButton,"goforward.15","Fast-forward 15 seconds",#selector(forwardLive))
            rewindButton.isEnabled=false
            forwardButton.isEnabled=false
        }
        status.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        status.lineBreakMode = .byTruncatingTail
        if timeShift != nil {
            // Keep the track stationary as the delay label changes to “Live”.
            status.widthAnchor.constraint(equalToConstant: 112).isActive = true
        }
        controls.addArrangedSubview(status)
        seek.trackFillColor=playerAccent;volume.trackFillColor=playerAccent
        seek.target = self
        seek.action = #selector(scrub)
        seek.isContinuous = true
        seek.commit = { [weak self] in self?.scrub() }
        seek.isEnabled = false
        seek.setAccessibilityLabel("Playback position")
        controls.addArrangedSubview(spacer)
        seek.live=live
        seek.maxValue=1
        seek.translatesAutoresizingMaskIntoConstraints=false
        content.addSubview(seek)
        if live {
            timePreview.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
            timePreview.textColor = .white
            timePreview.drawsBackground=true
            timePreview.backgroundColor=NSColor.black.withAlphaComponent(0.9)
            timePreview.alignment = .center
            timePreview.maximumNumberOfLines=2
            timePreview.isHidden=true
            timePreview.translatesAutoresizingMaskIntoConstraints=false
            content.addSubview(timePreview)
            NSLayoutConstraint.activate([
                timePreview.centerXAnchor.constraint(equalTo:seek.centerXAnchor),
                timePreview.bottomAnchor.constraint(equalTo:controls.topAnchor,constant:-4),
                timePreview.widthAnchor.constraint(lessThanOrEqualTo:seek.widthAnchor),
                timePreview.heightAnchor.constraint(greaterThanOrEqualToConstant:24)
            ])
            seek.preview={ [weak self] value in self?.showTimePreview(value) }
        }
        button(NSButton(),"speaker.wave.2.fill","Mute or unmute",#selector(mute))
        volume.maxValue = 100
        volume.doubleValue = startVolume
        volume.target = self
        volume.action = #selector(adjust)
        volume.setAccessibilityLabel("Volume")
        controls.addArrangedSubview(volume)
        if timeShift != nil {
            liveButton.title="Live"
            liveButton.widthAnchor.constraint(equalToConstant:52).isActive=true
            liveButton.isBordered=false
            liveButton.font = .systemFont(ofSize:12,weight:.semibold)
            liveButton.target=self
            liveButton.action = #selector(jumpLive)
            liveButton.toolTip="Jump to live broadcast"
            liveButton.setAccessibilityLabel("Jump to live broadcast")
            liveButton.isEnabled=false
            controls.addArrangedSubview(liveButton)
        }
        if live {
            controls.addArrangedSubview(record)
            record.widthAnchor.constraint(equalToConstant:28).isActive=true
        }
        controls.addArrangedSubview(captions.button)
        captions.button.widthAnchor.constraint(equalToConstant:28).isActive=true
        captions.playbackRate = live ? nil : 1
        captions.changeRate = { [weak self] in self?.changeSpeed($0) }
        captions.setSleep = { [weak self] in self?.setSleepTimer($0) }
        captions.endLabel=endLabel
        captions.endAvailable={ [weak self] in
            guard let self else{return false}
            return !self.live || self.currentProgramEnd() != nil
        }
        captions.statistics={ [weak self] in await self?.stats() ?? PlaybackStats() }
        captions.canLeaveSubtitleBuffer = { [weak self] in self?.timeShift != nil && self?.native != nil }
        captions.leaveSubtitleBuffer = { [weak self] in self?.leaveSubtitleBuffer() }
        captions.selectStreamTrack = { [weak self] id in self?.selectStreamSubtitle(id) ?? false }
        captions.refreshStreamTracks = { [weak self] in
            self?.refreshSubtitleMenu()
            self?.discoverNativeSubtitles()
        }
        captions.install(in:content)
        captions.position={ [weak self] in
            if let p=self?.player,let v=VLC.shared{return Double(v.time(p))/1000}
            return self?.native?.currentTime().seconds ?? 0
        }
        button(pip,"pip.enter","Picture in Picture",#selector(togglePiP))
        button(NSButton(),"arrow.up.left.and.arrow.down.right","Full screen",#selector(expand))
        NSLayoutConstraint.activate([
            screenView.topAnchor.constraint(equalTo:content.topAnchor),
            screenView.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            screenView.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            screenView.bottomAnchor.constraint(equalTo:content.bottomAnchor),
            controls.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            controls.bottomAnchor.constraint(equalTo:content.bottomAnchor),
            controls.heightAnchor.constraint(equalToConstant:64),
            // The thumb extends six points past each end of the 16-point inset rail.
            seek.leadingAnchor.constraint(equalTo:controls.leadingAnchor,constant:10),
            seek.trailingAnchor.constraint(equalTo:controls.trailingAnchor,constant:-10),
            seek.topAnchor.constraint(equalTo:controls.topAnchor),
            seek.heightAnchor.constraint(equalToConstant:24),
            volume.widthAnchor.constraint(equalToConstant:88)
        ])
        installPrompts(content)
        showOnMovement()
        content.layoutSubtreeIfNeeded()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, !self.seek.dragging else { return }
            let now = CACurrentMediaTime()
            if now - self.lastUpdate >= 0.4 {
                self.lastUpdate = now
                self.checkpoint()
                if !self.closed {
                    self.refreshSubtitleMenu()
                    self.update()
                }
            } else if !self.controls.isHidden {
                self.update()
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else {return event}
            guard self.window?.attachedSheet == nil, let action=RelayShortcuts.match(event) else{return event}
            switch action {
            case "channelNext","channelPrevious","channelLast":
                guard self.live,let surf=self.surf else{return event}
                if self.record.recording != nil {NSSound.beep();return nil}
                if !event.isARepeat {surf(action)}
            case "playPause": if !event.isARepeat {self.togglePlay()}
            case "back","forward":
                let direction: Double = action == "back" ? -1 : 1
                if self.liveRange != nil {self.skipLive(direction * 15)}
                else if !self.live {self.skipVideo(direction * 10)}
                else {return event}
            case "record":
                guard self.live,self.record.isEnabled else{return event}
                if !event.isARepeat {self.record.toggleRecording();self.mouseActivity()}
            case "fullscreen": if !event.isARepeat {self.expand()}
            case "pip": if !event.isARepeat {self.togglePiP()}
            default:return event
            }
            return nil
        }
    }
    var finishGrowing:(()->Void)?
    func useNative(_ local:URL?=nil) {
        let view = AVPlayerView()
        native = AVPlayer(url:local ?? url)
        native?.defaultRate = speed
        native?.currentItem?.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        view.player = native
        view.controlsStyle = .none
        view.autoresizingMask=[.width,.height]
        view.frame=screenView.bounds
        screenView.addSubview(view)
        nativeView=view
        native?.appliesMediaSelectionCriteriaAutomatically=false
        if let item=native?.currentItem {
            NotificationCenter.default.addObserver(self,selector:#selector(nativeJump),name:AVPlayerItem.timeJumpedNotification,object:item)
            let output=AVPlayerItemLegibleOutput()
            output.suppressesPlayerRendering=true
            captions.nativeOutput=output
            output.setDelegate(captions,queue:.main)
            item.add(output)
            nativeSubtitleOutput=output
            discoverNativeSubtitles()
        }
        if controls.superview==nil{installControls()}
        adjust()
        observation = native?.currentItem?.observe(\.status,options:[.initial,.new]) { [weak self] item,_ in
            guard item.status == .failed else {return}
            DispatchQueue.main.async {
                guard let w = self?.window, w.isVisible else {return}
                let alert = NSAlert()
                alert.messageText = "This stream could not be played"
                alert.informativeText = "Check the stream address or install VLC 3 in Applications for additional formats."
                alert.beginSheetModal(for:w)
            }
        }
        if let item=native?.currentItem {
            NotificationCenter.default.addObserver(self,selector:#selector(nativeEnded(_:)),name:AVPlayerItem.didPlayToEndTimeNotification,object:item)
        }
        native?.play()
    }
    @objc private func nativeEnded(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem, item === native?.currentItem else { return }
        playbackEnded()
    }

    private func playbackEnded() {
        guard !closed, !switchingEpisode else {return}
        if captions.sleepAtEnd {
            if let ticket {
                if let next=upcoming.first {WatchHistory.shared.recommend(next,after:ticket)}
                else {ticket.finish()}
                self.ticket=nil
            }
            window?.close()
            return
        }
        guard let completed = ticket else {return}
        if let next = upcoming.first {WatchHistory.shared.recommend(next,after:completed)}
        else {completed.finish()}
        guard !dismissed, var next = upcoming.popFirst(), let link = URL(string:next.url) else { return }
        if next.seriesPoster == nil { next.seriesPoster = completed.item.seriesPoster }
        lastPicture = nil
        switchingEpisode = true
        nextEpisode.isEnabled = false
        nextPanel.isHidden = true
        status.stringValue = "Loading next episode…"
        seek.isEnabled = false
        pendingSeek = nil
        lastSample = nil
        if captions.language.isEmpty { captions.stop() } else { captions.didSeek() }
        releasePlayer { [weak self] in
            guard let self, !self.closed else { return }
            self.url = link
            self.metadata = next.metadata
            self.window?.title = next.title
            self.ticket = WatchTicket(completed.source, next, restart:true)
            self.started = Date()
            self.playing = false
            self.switchingEpisode = false
            self.seek.doubleValue = 0
            self.prepareEpisode()
            self.startDirect()
        }
    }

    private func skipVideo(_ delta: Double) {
        guard !switchingEpisode, !seek.dragging else { return }
        let position: Double
        let duration: Double
        if let player, let vlc = VLC.shared, vlc.seekable(player) != 0 {
            position = Double(vlc.time(player)) / 1000
            duration = Double(vlc.length(player)) / 1000
        } else if let native, let item = native.currentItem, !item.seekableTimeRanges.isEmpty {
            position = native.currentTime().seconds
            duration = item.duration.seconds
        } else { return }
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        let target = min(duration, max(0, displayedPosition(position) + delta))
        seek.maxValue = duration * 1000
        seek.doubleValue = target * 1000
        scrub()
    }
    private var lastPicture: (video: Int32, audio: Int32, position: Int64, since: Double)? {
        didSet {
            if lastPicture?.position != oldValue?.position || lastPicture?.video != oldValue?.video {
                silenceCheck?.cancel()
                silenceCheck = nil
            }
        }
    }
    private var silenceCheck: EpisodeSilenceCheck?

    // Some episode containers keep audio packets going well after the last
    // video frame. VLC's video clock freezes there. Only advance if audio
    // continues decoding while both the clock and picture count stay fixed.
    private func reachedVideoEnd(_ vlc: VLC, _ player: Handle) -> Bool {
        let duration = vlc.length(player)
        let position = vlc.time(player)
        let remaining = duration - position
        guard duration > 0, remaining > 0, remaining <= min(120_000, duration / 10),
              let counts = vlc.counters(player), counts.video > 0 else {
            lastPicture = nil
            return false
        }
        guard let last = lastPicture, counts.video == last.video, position == last.position,
              counts.audio > last.audio else {
            lastPicture = (counts.video, counts.audio, position, CACurrentMediaTime())
            return false
        }
        lastPicture?.audio = counts.audio
        let elapsed = CACurrentMediaTime() - last.since
        if elapsed >= 1, remaining > 3000, silenceCheck == nil {
            silenceCheck = EpisodeSilenceCheck(url:url, metadata:metadata, position:position, duration:duration)
        }
        return elapsed >= 3 && silenceCheck?.silent == true
    }

    func checkpoint(closing:Bool=false) {
        if !closing, !closed, let liveSleepEnd, guideDate() >= liveSleepEnd {
            window?.close()
            return
        }
        if !closing, ticket == nil, captions.sleepAtEnd, playing, let player, VLC.shared?.state(player)==6 {
            playbackEnded()
            return
        }
        guard let ticket else{return}
        if closing, !switchingEpisode, ticket.item.kind == "series", let next = upcoming.first,
           !nextPanel.isHidden || silentDeadline != nil ||
           (seek.maxValue >= 30000 && seek.doubleValue > 0 && seek.maxValue-seek.doubleValue <= 15000*Double(speed)) {
            WatchHistory.shared.recommend(next,after:ticket)
            return
        }
        if let p=player,let v=VLC.shared {
            let state=v.state(p)
            if state != 3 { lastPicture = nil; silentDeadline = nil }
            if !closing, state == 3, (captions.sleepAtEnd || (!dismissed && !upcoming.isEmpty)), reachedVideoEnd(v,p) {
                if !showUpNext { playbackEnded(); return }
                let now = CACurrentMediaTime()
                if let deadline = silentDeadline {
                    if now >= deadline { playbackEnded(); return }
                } else { silentDeadline = now + 5 }
            } else { silentDeadline = nil }
            if state == 6 && playing {
                if !closing { playbackEnded() }
                else { ticket.finish() }
                return
            }
            guard state==3 || state==4 || (closing && playing) else{return}
            ticket.observe(Double(v.time(p))/1000,duration:Double(v.length(p))/1000,seekable:v.seekable(p) != 0,closing:closing){
                v.seek(p,Int64($0*1000))
            }
        }else if let native,let item=native.currentItem,item.status == .readyToPlay {
            if live && native.timeControlStatus != .playing{return}
            ticket.observe(native.currentTime().seconds,duration:item.duration.seconds,seekable:!item.seekableTimeRanges.isEmpty,closing:closing){
                native.seek(to:CMTime(seconds:$0,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
            }
        }
    }
    private func clock(_ ms: Int64) -> String {
        let s = max(0, ms) / 1000
        return String(format:"%lld:%02lld:%02lld",s/3600,s/60%60,s%60)
    }

    // VLC reports time in batches. Advance only briefly between samples
    // and stop extrapolating when playback stalls or pauses.
    private func vlcPosition(_ milliseconds: Int64, playing: Bool) -> Int64 {
        let now = CACurrentMediaTime()
        guard playing, let sample = lastSample, sample.milliseconds == milliseconds else {
            lastSample = playing ? (milliseconds, now) : nil
            return milliseconds
        }
        return milliseconds + Int64(min(0.3, now - sample.time) * 1000 * Double(speed))
    }

    private func displayedPosition(_ actual: Double) -> Double {
        guard let target = pendingSeek else { return actual }
        if abs(target.seconds - actual) < 0.15 || CACurrentMediaTime() >= target.deadline {
            pendingSeek = nil
            return actual
        }
        return target.seconds
    }

    func update() {
        guard !seek.dragging else { return }
        idle.playing(native?.timeControlStatus == .playing || player.map { VLC.shared?.state($0) == 3 } == true)
        if let native, let item = native.currentItem, timeShift != nil {
            updateLive(native, item)
            return
        }
        let state:Int32,total:Int64,actual:Int64,canSeek:Bool
        if let p=player,let v=VLC.shared{
            state=v.state(p);total=v.length(p);actual=vlcPosition(max(v.time(p),0),playing:state == 3);canSeek=v.seekable(p) != 0
        }else if let native,let item=native.currentItem{
            let available=item.seekableTimeRanges.last?.timeRangeValue.end.seconds
            let duration=finishGrowing != nil && !item.duration.seconds.isFinite ? available ?? 0:item.duration.seconds
            let position=native.currentTime().seconds
            total=duration.isFinite ? Int64(duration*1000):0
            actual=position.isFinite ? Int64(max(0,position)*1000):0
            state=item.status == .failed ? 7:item.status != .readyToPlay ? 1:native.rate==0 ? 4:3
            canSeek = !item.seekableTimeRanges.isEmpty
        }else{return}
        let position = Int64(displayedPosition(Double(actual)/1000) * 1000)
        let t = total > 0 ? min(total, position) : position
        prompts(t,total,state)
        seek.isEnabled = total > 0 && canSeek
        if live {
            let seconds=Double(t)/1000
            let bounds=seek.isEnabled ? 0...Double(total)/1000 : nil
            updateTimeline(buffer:bounds,position:seconds,date:guideDate())
        } else {
            seek.maxValue = Double(max(1,total))
            seek.doubleValue = Double(t)
        }
        switch state {
        case 3,4:
            if !playing { adjust(); playing = true }
            if live {
                let behind = total > t ? total-t : 0
                status.stringValue = (seek.isEnabled && t>0 && behind>30000) ? "Live  −"+clock(behind) : bufferFailed ? "Live · no buffer" : "Live"
            } else { status.stringValue = total > 0 ? clock(t)+" / "+clock(total) : clock(t) }
        case 5,6: status.stringValue = playing ? "Ended" : "Stream unavailable"
        case 7: status.stringValue = "Stream unavailable"
        default: status.stringValue = Date().timeIntervalSince(started) > 20 ? "Still connecting…" : "Connecting…"
        }
        if live && record.recording != nil{status.stringValue="Recording"}
        let icon = state >= 4 ? "play.fill" : "pause.fill"
        toggle.image = NSImage(systemSymbolName:icon,accessibilityDescription:state >= 4 ? "Play" : "Pause")
    }
    // Translate media seconds to guide time once, then use the same origin for
    // drawing, drag previews and the committed seek, even across a guide rollover.
    private func updateTimeline(buffer:ClosedRange<Double>?,position:Double,date:Date) {
        let bounds:ClosedRange<Double>
        if let show=programAt?(date),show.start<=date,date<show.end {
            timelineStart=show.start
            hasProgram=true
            let start=position-show.start.distance(to:date)
            bounds=start...(start+show.start.distance(to:show.end))
        } else if let buffer {
            timelineStart=date.addingTimeInterval(buffer.lowerBound-position)
            hasProgram=false
            bounds=buffer
        } else {
            timelineStart=nil
            timePreview.isHidden=true
            seek.available=nil
            seek.isEnabled=false
            seek.maxValue=1
            seek.doubleValue=0
            return
        }
        sliderStart=bounds.lowerBound
        seek.maxValue=max(1,(bounds.upperBound-sliderStart)*1000)
        seek.doubleValue=(position-sliderStart)*1000
        seek.available=buffer.flatMap { range -> ClosedRange<Double>? in
            let lower=max(sliderStart,range.lowerBound)
            let upper=min(bounds.upperBound,range.upperBound)
            guard upper>lower else{return nil}
            return ((lower-sliderStart)*1000)...((upper-sliderStart)*1000)
        }
        seek.isEnabled=seek.available != nil
    }

    private func updateLive(_ player:AVPlayer,_ item:AVPlayerItem){
        let range=item.seekableTimeRanges.last?.timeRangeValue
        liveRange=rangeFlat(range)
        let current=player.currentTime().seconds
        let paused=player.timeControlStatus == .paused
        toggle.image=NSImage(systemSymbolName:paused ? "play.fill":"pause.fill",accessibilityDescription:paused ? "Play":"Pause")
        guard let range=liveRange else{
            updateTimeline(buffer:nil,position:0,date:guideDate())
            liveButton.isEnabled=false
            rewindButton.isEnabled=false;forwardButton.isEnabled=false
            status.stringValue=item.status == .failed ? "Buffer unavailable":"Buffering live TV…"
            return
        }
        let end=range.end.seconds,start=range.start.seconds
        if guideOrigin == nil {guideOrigin=Date().addingTimeInterval(-end)}
        // Decoded frames can lead AVPlayer’s last published seekable range.
        let position = max(start, displayedPosition(current.isFinite ? current : start))
        let offset=max(0,end-position)
        if record.recording == nil { record.isEnabled = true }
        seek.toolTip="Rewind or fast-forward within the live TV buffer"
        let date:Date
        if let timestamp=item.currentDate(),current.isFinite {
            date=timestamp.addingTimeInterval(position-current)
        } else {
            date=guideOrigin?.addingTimeInterval(position) ?? Date()
        }
        updateTimeline(buffer:start...max(start,end-1),position:position,date:date)
        let atEdge=offset<=7 && !paused
        liveButton.title=atEdge ? "Live":"Go live"
        liveButton.isEnabled = !atEdge
        liveButton.toolTip=atEdge ? "Watching live":"Jump to live broadcast"
        liveButton.setAccessibilityLabel(liveButton.title)
        rewindButton.isEnabled=true;forwardButton.isEnabled=true
        liveButton.contentTintColor=offset<=7 && !paused ? playerAccent : .secondaryLabelColor
        let seconds=Int(offset)
        let delay=seconds>=3600 ? String(format:"%d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60) : String(format:"%d:%02d",seconds/60,seconds%60)
        status.stringValue = timeShift?.isRunning == false ? "Broadcast ended":atEdge ? "":"−"+delay
        if record.recording != nil{status.stringValue += status.stringValue.isEmpty ? "REC":" · REC"}
    }
    private func rangeFlat(_ range:CMTimeRange?)->CMTimeRange?{
        guard let range,range.start.seconds.isFinite,range.duration.seconds.isFinite,range.duration.seconds>=1 else{return nil}
        return range
    }
    private func seekLive(to seconds:Double){
        guard let native, seconds.isFinite,
              let range = rangeFlat(native.currentItem?.seekableTimeRanges.last?.timeRangeValue) else { return }
        let target=max(range.start.seconds,min(seconds,max(range.start.seconds,range.end.seconds-1)))
        pendingSeek = (target, CACurrentMediaTime() + 2)
        let requested = CMTime(seconds: target, preferredTimescale: 600)
        native.seek(to: requested, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak native] finished in
            DispatchQueue.main.async {
                // A playlist refresh can resolve a paused seek to the preceding
                // segment. Retry once only while this is still the requested time.
                guard finished, let self, let native, !self.closed,
                      self.pendingSeek?.seconds == target, native.timeControlStatus == .paused,
                      abs(native.currentTime().seconds - target) > 0.2,
                      native.currentItem?.seekableTimeRanges.contains(where: {
                          $0.timeRangeValue.containsTime(requested)
                      }) == true else { return }
                native.seek(to: requested, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        captions.didSeek()
        mouseActivity()
    }
    private func skipLive(_ seconds:Double){
        guard let native else{return}
        seekLive(to:displayedPosition(native.currentTime().seconds)+seconds)
    }
    @objc private func rewindLive(){skipLive(-15)}
    @objc private func forwardLive(){skipLive(15)}
    @objc private func jumpLive(){
        guard let range=liveRange else{return}
        seekLive(to:range.end.seconds-3)
        native?.play()
    }
    @objc func togglePlay() {
        if let native{
            if timeShift != nil {
                if native.timeControlStatus == .paused{native.play()}else{native.pause()}
                mouseActivity()
                return
            }
            if native.rate==0{
                if let duration=native.currentItem?.duration.seconds,duration.isFinite,native.currentTime().seconds>=duration-0.1{
                    dismissed = false
                    ticket?.manualSeek();native.seek(to:.zero)
                }
                native.play()
            }else{native.pause()}
            return
        }
        guard let p = player, let v = VLC.shared else {return}
        if v.state(p) >= 5 { playMedia(url,title:window?.title ?? "",metadata:metadata,live:live,ticket:ticket.map{WatchTicket($0.source,$0.item)},upcoming:upcoming,programAt:programAt,surf:surf) }
        else { v.pause(p) }
    }
    @objc func expand() { window?.toggleFullScreen(nil) }
    @objc func adjust() {
        native?.volume = volume.floatValue / 100
        if let spatialAudio { spatialAudio.renderer.volume = volume.floatValue / 100 }
        else if let player { _ = VLC.shared?.volume(player,volume.intValue) }
    }
    var previous = 80.0
    @objc func mute() {
        if volume.doubleValue > 0 { previous = volume.doubleValue; volume.doubleValue = 0 }
        else { volume.doubleValue = previous }
        adjust()
    }
    @objc func nativeJump(){captions.didSeek()}
    @objc func scrub() {
        guard !closed else { return }
        if live {
            guard seek.isEnabled,seek.available != nil else{return}
            seek.doubleValue=seek.clamped(seek.doubleValue)
            if seek.dragging {showTimePreview(seek.doubleValue)}
            let target=sliderStart+seek.doubleValue/1000
            if let range=liveRange {
                if seek.dragging {
                    let delay=max(0,range.end.seconds-target)
                    status.stringValue=delay<=1 ? "Live":"−"+clock(Int64(delay*1000))
                } else {
                    seekLive(to:target)
                }
                return
            }
            if timeShift != nil {return}
        }
        if seek.dragging {
            let time = Int64(seek.doubleValue)
            let duration = Int64(seek.maxValue)
            status.stringValue = clock(time)+" / "+clock(duration)
            return
        }
        mouseActivity()
        lastPicture = nil
        silentDeadline = nil
        ticket?.manualSeek()
        let seconds = (live ? sliderStart : 0) + seek.doubleValue / 1000
        pendingSeek = (seconds, CACurrentMediaTime() + 2)
        lastSample = nil
        native?.seek(to:CMTime(seconds:seconds,preferredTimescale:600), toleranceBefore:.zero, toleranceAfter:.zero)
        if let p=player {
            VLC.shared?.seek(p,Int64(seconds * 1000))
            captions.didSeek()
        }
    }
    func windowWillClose(_ notification: Notification) {
        closed=true
        normalWindow = nil
        artwork?.cancel()
        record.finish()
        timeShift?.stop();timeShift=nil
        sleepTimer?.invalidate()
        checkpoint(closing:true)
        captions.stop()
        timer?.invalidate()
        fadeLink?.invalidate();fadeLink=nil
        idle.stop()
        if let motion{NSEvent.removeMonitor(motion)}
        if let monitor { NSEvent.removeMonitor(monitor) }
        releasePlayer {}
        if activeTV === self { activeTV = nil }
        if growingPlayer === self { growingPlayer=nil; finishGrowing?(); finishGrowing=nil }
    }

    private func releasePlayer(_ completion: @escaping () -> Void) {
        subtitleDiscovery?.cancel()
        subtitleDiscovery=nil
        nativeSubtitles=nil
        captions.nativeOutput=nil
        nativeSubtitleOutput=nil
        chosenVLCSubtitle=nil
        captions.resetStreamTracks()
        idle.playing(false)
        lastPicture = nil
        NotificationCenter.default.removeObserver(self,name:AVPlayerItem.didPlayToEndTimeNotification,object:nil)
        NotificationCenter.default.removeObserver(self,name:AVPlayerItem.timeJumpedNotification,object:nil)
        observation = nil
        native?.pause()
        nativeView?.player = nil
        nativeView?.removeFromSuperview()
        nativeView = nil
        native = nil
        if let p = player, let v = VLC.shared {
            player = nil
            // VLC may wait for AppKit to remove its OpenGL view during stop.
            let address = UInt(bitPattern:p)
            // VLC retains the unowned callback pointer until release completes.
            let output = spatialAudio
            spatialAudio = nil
            output?.flush(stop:true)
            DispatchQueue.global().async { [screenView,output] in
                let h = Handle(bitPattern:address)!
                v.stop(h)
                v.release(h)
                withExtendedLifetime(output) {}
                DispatchQueue.main.async { _ = screenView; completion() }
            }
        } else {
            completion()
        }
    }
}

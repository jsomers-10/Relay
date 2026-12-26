import AppKit
import AVKit

// Each pane owns its decoder. Switching audio or resizing never retunes a stream.
final class ChannelPane:NSView {
    let item:MediaItem
    private let ticket:WatchTicket
    private let video = NSView()
    private let status = NSTextField(labelWithString:"Connecting…")
    private let retry = NSButton(title:"Retry",target:nil,action:nil)
    weak var owner:Multiview?
    private var spatialAudio: SpatialAudio?
    private(set) var player:Handle?
    private(set) var native:AVPlayer?
    private var started = Date()
    private var connected = false
    private(set) var audible = false

    init(_ item:MediaItem,source:String) {
        self.item = StationPreferences(.standard).display(item,source)
        ticket = WatchTicket(source,item)
        super.init(frame:.zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite:0.09,alpha:1).cgColor
        video.wantsLayer = true
        video.layer?.backgroundColor = NSColor.black.cgColor
        setAccessibilityLabel(self.item.title)
        status.alignment = .center
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize:13)
        for view in [video,status,retry] { addSubview(view) }
        retry.target = self
        retry.action = #selector(reconnect)
        retry.isHidden = true
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        let width=bounds.width
        video.frame = bounds
        status.frame = NSRect(x:8,y:video.frame.midY,width:width-16,height:20)
        retry.frame = NSRect(x:width/2-44,y:video.frame.midY-36,width:88,height:32)
    }
    override func hitTest(_ point:NSPoint)->NSView? {
        guard let hit=super.hitTest(point) else{return nil}
        return hit === retry ? hit:self
    }
    override func mouseDown(with event:NSEvent){owner?.listen(to:self)}
    override func menu(for event:NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle:item.title,action:nil,keyEquivalent:"")
        menu.addItem(.separator())
        menu.addItem(withTitle:audible ? "Mute":"Listen",action:#selector(toggleAudio),keyEquivalent:"").target = self
        menu.addItem(withTitle:"Remove channel",action:#selector(removeChannel),keyEquivalent:"").target = self
        return menu
    }
    @objc private func removeChannel(){owner?.remove(self)}
    @objc private func toggleAudio(){owner?.listen(to:audible ? nil:self)}
    @objc private func reconnect(){
        retry.isHidden=true
        status.stringValue="Reconnecting…"
        stop { [weak self] in
            if let self,self.owner != nil {self.start()}
        }
    }
    func start(){
        guard let url=URL(string:item.url) else{return}
        started=Date()
        connected=false
        status.isHidden=false
        status.stringValue="Connecting…"
        if let vlc=VLC.shared,let p=vlc.makePlayer(url,item.metadata){
            player=p
            spatialAudio = vlc.spatialOutput(p,volume:0)
            vlc.attach(p,Unmanaged.passUnretained(video).toOpaque())
            applyAudio()
            if vlc.play(p) != 0 {failed()}
            applyAudio()
        }else{
            let av=AVPlayer(url:url)
            av.currentItem?.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
            native=av
            let surface=AVPlayerView(frame:video.bounds)
            surface.autoresizingMask=[.width,.height]
            surface.controlsStyle = .none
            surface.player=av
            video.addSubview(surface)
            applyAudio()
            av.play()
        }
    }
    func select(_ on:Bool){
        audible=on
        applyAudio()
        layer?.borderWidth=on ? 2:0
        layer?.borderColor=playerAccent.cgColor
    }
    private func applyAudio(){
        let level=owner?.volume.floatValue ?? 0
        if let spatialAudio {
            spatialAudio.renderer.isMuted = !audible
            spatialAudio.renderer.volume = level / 100
        } else if let p=player,let vlc=VLC.shared {
            vlc.muteAudio(p,audible ? 0:1)
            _=vlc.volume(p,audible ? Int32(level):0)
        }
        native?.isMuted = !audible
        native?.volume = level/100
    }
    private func failed(){
        status.isHidden=false
        status.stringValue="Channel unavailable"
        retry.isHidden=false
    }
    private(set) var isPlaying = false
    func check(){
        isPlaying = false
        let ready:Bool
        if let p=player,let vlc=VLC.shared {
            let state=vlc.state(p)
            if state>=5 {failed();return}
            ready=state==3 && (vlc.counters(p)?.video ?? 1)>0
        }else if let av=native {
            if av.currentItem?.status == .failed {failed();return}
            ready=av.timeControlStatus == .playing
        }else{return}
        isPlaying = ready
        if ready {
            status.isHidden=true
            retry.isHidden=true
            if !connected {
                connected=true
                applyAudio()
                ticket.observe(0,duration:0,seekable:false){_ in}
            }
        }else if !connected && Date().timeIntervalSince(started)>18 {failed()}
    }
    func stop(_ done:(()->Void)?=nil){
        native?.pause()
        native?.replaceCurrentItem(with:nil)
        native=nil
        video.subviews.compactMap{$0 as? AVPlayerView}.forEach{$0.player=nil;$0.removeFromSuperview()}
        guard let p=player,let vlc=VLC.shared else{done?();return}
        player=nil
        let output = spatialAudio
        spatialAudio = nil
        output?.flush(stop:true)
        if output == nil { vlc.muteAudio(p,1) }
        let address=UInt(bitPattern:p)
        // VLC synchronously detaches its drawable on the main thread.
        DispatchQueue.global().async { [video,output] in
            let handle=Handle(bitPattern:address)!
            vlc.stop(handle)
            vlc.release(handle)
            withExtendedLifetime(output) {}
            DispatchQueue.main.async { _=video;done?() }
        }
    }
}

final class Multiview:NSWindowController, NSWindowDelegate {
    private let idle = PlaybackIdle()
    private var motion: Any?
    private func scheduleHide(){
        idle.schedule(in:window){[weak self] in
            guard let self, let point = self.window?.mouseLocationOutsideOfEventStream else{return false}
            return self.panes.contains { $0.isPlaying && $0.frame.contains(point) }
        }
    }
    func windowDidResignKey(_ notification:Notification){idle.restoreCursor()}
    func windowDidBecomeKey(_ notification:Notification){scheduleHide()}
    static private(set) var current:Multiview?
    private(set) var panes=[ChannelPane]()
    private var timer:Timer?
    let volume=NSSlider(value:80,minValue:0,maxValue:100,target:nil,action:nil)
    private let hint=NSTextField(labelWithString:"Click to listen · Right-click for options")
    private let full=NSButton()
    private let mute=NSButton()
    private weak var lastAudio:ChannelPane?

    static func present(_ items:[MediaItem],source:String){
        current?.close()
        let controller=Multiview(items,source:source)
        current=controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.arrange()
        controller.listen(to:controller.panes.first)
        controller.panes.forEach{$0.start()}
        controller.timer=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true){ [weak controller] _ in
            guard let controller else{return}
            controller.panes.forEach{$0.check()}
            controller.idle.playing(controller.panes.contains{$0.isPlaying})
        }
    }
    init(_ items:[MediaItem],source:String){
        let w=NSWindow(contentRect:NSMakeRect(0,0,1080,items.count==2 ? 392:720),styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        super.init(window:w)
        w.isReleasedWhenClosed=false
        w.delegate=self
        w.acceptsMouseMovedEvents=true
        motion=NSEvent.addLocalMonitorForEvents(matching:[.mouseMoved,.leftMouseUp,.rightMouseUp]){[weak self] event in
            if let self, event.window === self.window {self.scheduleHide()}
            return event
        }
        w.title="Multiview"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent=true
        w.titlebarSeparatorStyle = .none
        w.appearance=NSAppearance(named:.darkAqua)
        w.backgroundColor=NSColor(calibratedWhite:0.055,alpha:1)
        w.contentMinSize=NSSize(width:640,height:340)
        w.collectionBehavior = .fullScreenPrimary
        w.center()
        volume.target=self
        volume.action=#selector(adjust)
        volume.trackFillColor=playerAccent
        volume.setAccessibilityLabel("Multiview volume")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize:13)
        for b in [mute,full]{b.target=self;b.isBordered=false}
        full.image=NSImage(systemSymbolName:"arrow.up.left.and.arrow.down.right",accessibilityDescription:"Full screen")
        full.toolTip="Full screen"
        full.action=#selector(expand)
        mute.action=#selector(toggleMute)
        for control in [hint,volume,mute,full] {w.contentView?.addSubview(control)}
        for item in items {
            let pane=ChannelPane(item,source:source)
            pane.owner=self
            panes.append(pane)
            w.contentView?.addSubview(pane)
        }
    }
    required init?(coder:NSCoder){fatalError()}
    func windowDidResize(_ notification:Notification){arrange()}
    func arrange(){
        guard let bounds=window?.contentView?.bounds else{return}
        let width=bounds.width
        hint.frame=NSRect(x:16,y:14,width:width-244,height:18)
        mute.frame=NSRect(x:width-212,y:6,width:32,height:32)
        volume.frame=NSRect(x:width-172,y:12,width:112,height:20)
        full.frame=NSRect(x:width-48,y:6,width:32,height:32)
        let area=NSRect(x:4,y:44,width:width-8,height:bounds.height-44)
        let rows=panes.count>2 ? 2:1
        let cellWidth=floor(area.width/(panes.count>1 ? 2:1))
        let cellHeight=floor(area.height/CGFloat(rows))
        for (i,pane) in panes.enumerated(){
            let x=panes.count==3 && i==2 ? cellWidth/2 : CGFloat(i%2)*cellWidth
            let y=CGFloat(rows-1-i/2)*cellHeight
            pane.frame=NSRect(x:area.minX+x+2,y:area.minY+y+2,width:cellWidth-4,height:cellHeight-4)
            pane.layoutSubtreeIfNeeded()
        }
    }
    func listen(to pane:ChannelPane?){
        for other in panes where other !== pane {other.select(false)}
        pane?.select(true)
        if let pane {lastAudio=pane}
        let tip=pane == nil ? "Unmute":"Mute"
        mute.image=NSImage(systemSymbolName:pane == nil ? "speaker.slash.fill":"speaker.wave.2.fill",accessibilityDescription:tip)
        mute.toolTip=tip
    }
    @objc func toggleMute(){listen(to:panes.contains(where:{$0.audible}) ? nil : lastAudio ?? panes.first)}
    @objc func adjust(){panes.first(where:{$0.audible})?.select(true)}
    @objc func expand(){window?.toggleFullScreen(nil)}
    func remove(_ pane:ChannelPane){
        let active=pane.audible
        if lastAudio===pane {lastAudio=nil}
        pane.owner=nil
        pane.stop()
        pane.removeFromSuperview()
        panes.removeAll{$0===pane}
        if panes.isEmpty {close();return}
        if active {listen(to:panes.first)}
        arrange()
    }
    func windowWillClose(_ notification:Notification){
        idle.stop()
        if let motion {NSEvent.removeMonitor(motion)}
        timer?.invalidate()
        timer=nil
        for pane in panes {pane.owner=nil;pane.stop()}
        panes.removeAll()
        if Self.current===self {Self.current=nil}
    }
}

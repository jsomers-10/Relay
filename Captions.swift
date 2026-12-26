import AppKit
import AVFoundation
import CoreAudio
import Speech
import UniformTypeIdentifiers

struct CaptionCue {
    let start:Double,end:Double,text:String
    static func parse(_ input:String)->[CaptionCue]{
        func seconds(_ s:Substring)->Double?{
            let fields=s.replacingOccurrences(of:",",with:".").split(separator:":")
            guard (2...3).contains(fields.count) else{return nil}
            var t=0.0
            for field in fields {
                guard let n=Double(field),n.isFinite,n>=0 else{return nil}
                t=t*60+n
            }
            return t
        }
        var result=[CaptionCue]()
        let lines=input.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").components(separatedBy:"\n")
        var i=0
        while i<lines.count {
            let line=lines[i].split(whereSeparator:{$0.isWhitespace});i+=1
            guard line.count>=3,line[1]=="-->",let a=seconds(line[0]),let b=seconds(line[2]),b>a else{continue}
            var rows=[String]()
            while i<lines.count,!lines[i].trimmingCharacters(in:.whitespaces).isEmpty {rows.append(lines[i]);i+=1}
            let text=rows.joined(separator:"\n").replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
                .replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">").replacingOccurrences(of:"&amp;",with:"&")
            if !text.isEmpty {result.append(CaptionCue(start:a,end:b,text:text))}
        }
        return result.sorted{$0.start<$1.start}
    }
}

// Capture only audio produced by this process. No microphone or global mix.
@available(macOS 26.0,*)
final class RelayAudio {
    var tap=AudioObjectID(0),device=AudioObjectID(0)
    var io:AudioDeviceIOProcID?
    enum Problem:Error{case audio}
    func check(_ value:OSStatus)throws{if value != noErr{throw Problem.audio}}
    func start(_ receive:@escaping (AVAudioPCMBuffer)->Void)throws{
        var pid=getpid(),id=AudioObjectID(0),size=UInt32(MemoryLayout<AudioObjectID>.size)
        var address=AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyTranslatePIDToProcessObject,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,UInt32(MemoryLayout<pid_t>.size),&pid,&size,&id))
        guard id != 0 else{throw Problem.audio}
        let desc=CATapDescription(stereoMixdownOfProcesses:[id])
        desc.isPrivate=true;desc.name="Player settings";desc.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(desc,&tap))
        address.mSelector=kAudioTapPropertyFormat
        var stream=AudioStreamBasicDescription()
        size=UInt32(MemoryLayout.size(ofValue:stream))
        try check(AudioObjectGetPropertyData(tap,&address,0,nil,&size,&stream))
        guard let format=AVAudioFormat(streamDescription:&stream),stream.mBytesPerFrame>0 else{throw Problem.audio}
        let settings:[String:Any]=[
            kAudioAggregateDeviceNameKey:"Player settings",
            kAudioAggregateDeviceUIDKey:UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey:true,
            kAudioAggregateDeviceTapAutoStartKey:true,
            kAudioAggregateDeviceTapListKey:[[kAudioSubTapUIDKey:desc.uuid.uuidString,kAudioSubTapDriftCompensationKey:true]]
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary,&device))
        let stride=stream.mBytesPerFrame
        try check(AudioDeviceCreateIOProcIDWithBlock(&io,device,DispatchQueue(label:"relay.captions")){_,input,_,_,_ in
            let frames=input.pointee.mBuffers.mDataByteSize/stride
            guard frames>0,let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames) else{return}
            buffer.frameLength=frames
            let out=UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let src=UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating:input))
            guard out.count==src.count else{return}
            for n in out.indices{
                guard let dst=out[n].mData,let data=src[n].mData,out[n].mDataByteSize==src[n].mDataByteSize else{return}
                memcpy(dst,data,Int(src[n].mDataByteSize))
            }
            receive(buffer)
        })
        try check(AudioDeviceStart(device,io))
    }
    deinit{
        if let io{AudioDeviceStop(device,io);AudioDeviceDestroyIOProcID(device,io)}
        if device != 0{AudioHardwareDestroyAggregateDevice(device)}
        if tap != 0{AudioHardwareDestroyProcessTap(tap)}
    }
}

@available(macOS 26.0,*)
enum AutoCaption {
    static func run(locale:Locale,show:@escaping @MainActor (String)->Void) async throws{
        guard let language=await SpeechTranscriber.supportedLocale(equivalentTo:locale) else{throw RelayAudio.Problem.audio}
        let transcriber=SpeechTranscriber(locale:language,transcriptionOptions:[],reportingOptions:[.volatileResults,.fastResults],attributeOptions:[])
        if let request=try await AssetInventory.assetInstallationRequest(supporting:[transcriber]){
            await show("Downloading the on-device speech model…")
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard let format=await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[transcriber]) else{throw RelayAudio.Problem.audio}
        try Task.checkCancellation()
        let analyzer=SpeechAnalyzer(modules:[transcriber])
        let (audio,feed)=AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy:.bufferingNewest(160))
        let tap=RelayAudio()
        try tap.start{feed.yield($0)}
        defer{withExtendedLifetime(tap){};feed.finish()}
        let (inputs,send)=AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy:.bufferingNewest(160))
        try await analyzer.start(inputSequence:inputs)
        await show("Listening for speech…")
        let reader=Task {
            var converter:AVAudioConverter?
            for await sample in audio{
                if converter==nil{converter=AVAudioConverter(from:sample.format,to:format)}
                let count=Double(sample.frameLength)*format.sampleRate/sample.format.sampleRate
                guard let converter,let converted=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32(count)+64) else{continue}
                var used=false
                let status=converter.convert(to:converted,error:nil){_,flag in
                    if used{flag.pointee = .noDataNow;return nil}
                    flag.pointee = .haveData;used=true;return sample
                }
                if status != .error,converted.frameLength>0{send.yield(AnalyzerInput(buffer:converted))}
            }
            send.finish()
        }
        defer{reader.cancel();Task{await analyzer.cancelAndFinishNow()}}
        // The recognizer can finalize one phrase and begin the next in the same
        // update. Retain the recent ending alongside the next partial phrase.
        var recent=[(end:Double,words:[String])]()
        for try await result in transcriber.results {
            try Task.checkCancellation()
            let start=result.range.start.seconds,end=result.range.end.seconds
            let words=String(result.text.characters).split(whereSeparator:{$0.isWhitespace}).map(String.init)
            guard !words.isEmpty else{continue}
            recent.removeAll{$0.end>start+0.05 || end-$0.end>1.8}
            let previous=recent.flatMap{$0.words}.suffix(max(0,16-words.count))
            let line=words.suffix(16).joined(separator:" ")
            await show(previous.isEmpty ? line:previous.joined(separator:" ")+"\n"+line)
            if result.isFinal{recent.append((end,Array(words.suffix(16))))}
        }
    }
}

var playerAccent:NSColor{
    let raw=UserDefaults.standard.string(forKey:"relayAccent") ?? "#79baff"
    let rgb=Int(raw.dropFirst(),radix:16) ?? 0x79baff
    let c=NSColor(srgbRed:CGFloat((rgb>>16)&255)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
    return c.brightnessComponent<0.55 ? c.blended(withFraction:0.5,of:.white) ?? c:c
}

final class RelayCaptions:NSObject {
    let button=NSButton()
    let label=NSTextField(wrappingLabelWithString:"")
    let panel=NSView()
    var timer:Timer?,clear:Timer?
    var speech:Task<Void,Never>?
    var generation=0
    var subtitleTask:Task<Void,Never>?
    var online:([CaptionCue],String)?
    var cues=[CaptionCue]()
    var language=""
    var languages=["en-US"]
    var position:(()->Double)?
    var fileName=""
    var playbackRate: Float?
    var sleepUntil: Date?
    var sleepAtEnd=false
    var endLabel="End of video"
    var endAvailable:(()->Bool)?
    var statistics:(() async -> PlaybackStats)?
    private var statsTask:Task<Void,Never>?
    var changeRate: ((Float)->Void)?
    var setSleep: ((Int)->Void)?
    func install(in view:NSView,native:Bool=false){
        if #available(macOS 26,*) {
            Task { @MainActor [weak self] in
                let locales=await SpeechTranscriber.supportedLocales
                let ids=Set(locales.map{$0.identifier.replacingOccurrences(of:"_",with:"-")})
                if !ids.isEmpty{
                    self?.languages=ids.sorted{a,b in
                        if a=="en-US" || b=="en-US"{return a=="en-US" && b != a}
                        return (Locale.current.localizedString(forIdentifier:a) ?? a)<(Locale.current.localizedString(forIdentifier:b) ?? b)
                    }
                }
            }
        }
        button.target=self;button.action=#selector(menu)
        button.isBordered=false;button.toolTip="Player settings"
        button.setAccessibilityLabel("Player settings")
        if native {
            view.addSubview(button);button.translatesAutoresizingMaskIntoConstraints=false
            button.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-20).isActive=true
            button.topAnchor.constraint(equalTo:view.topAnchor,constant:18).isActive=true
        }
        view.addSubview(panel)
        panel.wantsLayer=true
        panel.layer?.cornerRadius=7
        panel.layer?.backgroundColor=NSColor.black.withAlphaComponent(0.8).cgColor
        panel.addSubview(label)
        panel.translatesAutoresizingMaskIntoConstraints=false
        label.translatesAutoresizingMaskIntoConstraints=false
        label.alignment = .center;label.textColor = .white
        label.font = .systemFont(ofSize:24,weight:.medium)
        label.maximumNumberOfLines=4
        label.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo:view.centerXAnchor),
            panel.bottomAnchor.constraint(equalTo:view.bottomAnchor,constant:-70),
            panel.widthAnchor.constraint(lessThanOrEqualTo:view.widthAnchor,multiplier:0.87),
            label.leadingAnchor.constraint(equalTo:panel.leadingAnchor,constant:14),
            label.trailingAnchor.constraint(equalTo:panel.trailingAnchor,constant:-14),
            label.topAnchor.constraint(equalTo:panel.topAnchor,constant:6),
            label.bottomAnchor.constraint(equalTo:panel.bottomAnchor,constant:-6)
        ])
        stop()
    }
    func display(_ text:String,temporary:Bool=false){
        clear?.invalidate()
        label.stringValue=text;panel.isHidden=text.isEmpty
        if temporary{clear=Timer.scheduledTimer(withTimeInterval:5,repeats:false){[weak self] _ in self?.display("")}}
    }
    func icon(){
        let on = !cues.isEmpty || speech != nil || sleepUntil != nil || sleepAtEnd
        button.image=NSImage(systemSymbolName:"gearshape",accessibilityDescription:"Player settings")
        button.contentTintColor=on ? playerAccent:.white
    }
    func stop(){
        dismiss()
        subtitleTask?.cancel();subtitleTask=nil
        generation+=1;speech?.cancel();speech=nil;timer?.invalidate();timer=nil
        cues=[];language="";fileName="";display("");icon()
    }
    private var sheet:NSScrollView?
    private var dismissMonitor:Any?
    var menuVisible:Bool{sheet != nil}
    func dismiss(){
        if let monitor=dismissMonitor{NSEvent.removeMonitor(monitor);dismissMonitor=nil}
        statsTask?.cancel();statsTask=nil
        sheet?.removeFromSuperview();sheet=nil
    }
    @objc func menu(){
        if menuVisible{dismiss();return}
        showMenu("main")
    }
    private func showMenu(_ page:String){
        guard let host=panel.superview else{return}
        let scroll=NSScrollView()
        let backing=NSColor(calibratedRed:0.085,green:0.105,blue:0.14,alpha:1)
        scroll.drawsBackground=true;scroll.backgroundColor=backing
        scroll.contentView.drawsBackground=true;scroll.contentView.backgroundColor=backing
        scroll.hasVerticalScroller=true
        scroll.scrollerStyle = .overlay;scroll.wantsLayer=true
        scroll.layer?.backgroundColor=backing.cgColor
        scroll.layer?.cornerRadius=11;scroll.layer?.masksToBounds=true
        scroll.layer?.borderWidth=1;scroll.layer?.borderColor=NSColor.white.withAlphaComponent(0.17).cgColor
        let stack=NSStackView()
        stack.wantsLayer=true;stack.layer?.backgroundColor=backing.cgColor
        stack.orientation = .vertical;stack.spacing=2;stack.alignment = .leading
        stack.edgeInsets=NSEdgeInsets(top:8,left:8,bottom:8,right:8)
        func option(_ name:String,_ key:String,_ selected:Bool){
            let row=NSButton(title:name,target:self,action:#selector(chooseCaption(_:)))
            row.identifier=NSUserInterfaceItemIdentifier(key)
            row.isBordered=false;row.alignment = .left;row.font = .systemFont(ofSize:14,weight:.medium)
            row.title="   "+(selected ? "✓  ":"    ")+name
            row.contentTintColor=selected ? playerAccent:.white
            row.wantsLayer=true;row.layer?.cornerRadius=6
            if selected{row.layer?.backgroundColor=playerAccent.withAlphaComponent(0.22).cgColor}
            row.widthAnchor.constraint(equalToConstant:288).isActive=true
            row.heightAnchor.constraint(equalToConstant:34).isActive=true
            row.lineBreakMode = .byTruncatingTail
            stack.addArrangedSubview(row)
        }
        func rateLabel(_ rate:Float)->String { rate == 1 ? "Normal" : "\(rate)×" }
        if page == "main" {
            let subtitle = !fileName.isEmpty ? fileName : (language.isEmpty ? "Off" : Locale.current.localizedString(forIdentifier:language) ?? language)
            option("Subtitles   ·   "+subtitle,"subtitles",false)
            if let playbackRate { option("Playback speed   ·   "+rateLabel(playbackRate),"speed",false) }
            let remaining = sleepUntil.map { "\(max(1,Int(ceil($0.timeIntervalSinceNow/60)))) min left" } ?? "Off"
            option("Sleep timer   ·   "+(sleepAtEnd ? endLabel:remaining),"timer",false)
            option("Playback statistics","statistics",false)
        } else {
            option("‹   Player settings","main",false)
            switch page {
            case "statistics":
                var values=[NSTextField]()
                for name in ["Resolution","Bitrate","Video codec","Audio codec","Frame rate","Dropped frames"] {
                    let label=NSTextField(labelWithString:name), value=NSTextField(labelWithString:"—")
                    label.font = .systemFont(ofSize:13)
                    label.textColor = NSColor.white.withAlphaComponent(0.72)
                    value.font = .monospacedDigitSystemFont(ofSize:13,weight:.medium)
                    value.textColor = .white
                    value.alignment = .right
                    let row=NSStackView(views:[label,NSView(),value])
                    row.orientation = .horizontal
                    row.edgeInsets=NSEdgeInsets(top:0,left:12,bottom:0,right:12)
                    row.widthAnchor.constraint(equalToConstant:288).isActive=true
                    row.heightAnchor.constraint(equalToConstant:32).isActive=true
                    stack.addArrangedSubview(row)
                    values.append(value)
                }
                statsTask=Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        guard let sample=await self?.statistics?(), !Task.isCancelled else{return}
                        for (field,value) in zip(values,sample.values){field.stringValue=value}
                        try? await Task.sleep(nanoseconds:1_000_000_000)
                    }
                }
            case "speed":
                for step in 2...8 {
                    let rate = Float(step)/4
                    option(rateLabel(rate),"rate-\(step)",rate == playbackRate)
                }
            case "timer":
                option("Off","sleep-0",sleepUntil == nil && !sleepAtEnd)
                if endAvailable?() == true || sleepAtEnd {
                    option(endLabel,"sleep--1",sleepAtEnd)
                } else {
                    option(endLabel+"   ·   No guide","unavailable",false)
                    (stack.arrangedSubviews.last as? NSButton)?.isEnabled=false
                }
                for minutes in [5,10,15,30,45,60,90,120] {
                    option("\(minutes) minutes","sleep-\(minutes)",false)
                }
            default:
                option("Captions off","off",speech==nil && cues.isEmpty)
                if let online {option(online.1,"online",fileName==online.1)}
                let local = !fileName.isEmpty && fileName != online?.1
                option(local ? fileName:"Open SRT or WebVTT…","file",local)
                if #available(macOS 26,*) {
                    let heading=NSTextField(labelWithString:"   Auto captions")
                    heading.textColor = .secondaryLabelColor;heading.font = .systemFont(ofSize:12,weight:.semibold)
                    heading.heightAnchor.constraint(equalToConstant:24).isActive=true
                    stack.addArrangedSubview(heading)
                    for id in languages{option(Locale.current.localizedString(forIdentifier:id) ?? id,id,language==id)}
                }
            }
        }
        stack.frame=NSRect(origin:.zero,size:stack.fittingSize)
        scroll.documentView=stack
        scroll.translatesAutoresizingMaskIntoConstraints=false
        host.addSubview(scroll)
        let height=scroll.heightAnchor.constraint(equalToConstant:min(320,stack.frame.height))
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalToConstant:304),height,
            scroll.heightAnchor.constraint(lessThanOrEqualTo:host.heightAnchor,constant:-84),
            scroll.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-14),
            button.superview===host ? scroll.topAnchor.constraint(equalTo:host.topAnchor,constant:58):scroll.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-58)])
        host.layoutSubtreeIfNeeded()
        stack.scrollToVisible(stack.arrangedSubviews.first!.frame)
        sheet=scroll
        dismissMonitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.keyDown]){[weak self,weak scroll] e in
            guard let self,let scroll else{return e}
            if e.type == .keyDown{
                if e.keyCode==53{self.dismiss();return nil}
            }else if e.window !== scroll.window || (!scroll.bounds.contains(scroll.convert(e.locationInWindow,from:nil)) && !self.button.bounds.contains(self.button.convert(e.locationInWindow,from:nil))){self.dismiss()}
            return e
        }
    }
    @objc private func chooseCaption(_ sender:NSButton){
        guard let key=sender.identifier?.rawValue else{return}
        dismiss()
        if ["main","subtitles","speed","timer","statistics"].contains(key) {showMenu(key);return}
        if key.hasPrefix("rate-"),let step=Float(key.dropFirst(5)) {changeRate?(step/4);return}
        if key.hasPrefix("sleep-"),let minutes=Int(key.dropFirst(6)) {setSleep?(minutes);return}
        if key=="off"{stop()}
        else if key=="online"{selectOnline()}
        else if key=="file"{openFile()}
        else{beginSpeech(key,afterSeek:false)}
    }
    func didSeek(){
        if !language.isEmpty{beginSpeech(language,afterSeek:true)}
        else if !cues.isEmpty{display("")}
    }
    private func beginSpeech(_ id:String,afterSeek:Bool){
        guard #available(macOS 26,*) else{return}
        stop();language=id;let token=generation
        if !afterSeek{display("Preparing captions…")}
        speech=Task { @MainActor [weak self] in
            do{
                // Coalesce rapid scrubs and let the player discard buffered audio.
                if afterSeek{try await Task.sleep(nanoseconds:180_000_000)}
                try Task.checkCancellation()
                try await AutoCaption.run(locale:Locale(identifier:id)){[weak self] text in
                    guard self?.generation==token else{return}
                    if afterSeek && text=="Listening for speech…"{return}
                    self?.display(text,temporary:!text.hasPrefix("Downloading"))
                }
            }catch{}
            if self?.generation==token {
                self?.stop()
                self?.display("Auto captions unavailable. Check the speech model and audio recording permission, or open an SRT file.",temporary:true)
            }
        }
        icon()
    }
    @objc func openFile(){
        guard let window=button.window else{return}
        let dialog=NSOpenPanel()
        dialog.allowedContentTypes=["srt","vtt"].compactMap{UTType(filenameExtension:$0)}
        dialog.beginSheetModal(for:window){[weak self] response in
            if response == .OK,let url=dialog.url{self?.load(url)}
        }
    }
    func load(_ url:URL){
        guard let data=try? Data(contentsOf:url),data.count<10_000_000,
              let string=String(data:data,encoding:.utf8) ?? String(data:data,encoding:.windowsCP1252) else{
            display("Could not read this caption file.",temporary:true);return
        }
        let parsed=CaptionCue.parse(string)
        guard !parsed.isEmpty else{display("No timed captions found.",temporary:true);return}
        applyCues(parsed,name:url.lastPathComponent)
    }
    func selectOnline(){
        if let online {applyCues(online.0,name:online.1)}
    }
    private func applyCues(_ parsed:[CaptionCue],name:String){
        stop();cues=parsed;fileName=name;icon()
        tick()
        timer=Timer.scheduledTimer(withTimeInterval:0.1,repeats:true){[weak self] _ in self?.tick()}
    }
    func tick(){
        guard let t=position?(),t.isFinite else{return}
        var lo=0,hi=cues.count
        while lo<hi{let mid=(lo+hi)/2;if cues[mid].start<=t{lo=mid+1}else{hi=mid}}
        let text=cues[max(0,lo-6)..<lo].filter{$0.end>t}.map{$0.text}.joined(separator:"\n")
        if text != label.stringValue{display(text)}
    }
}

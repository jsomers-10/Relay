import AVFoundation

// VLC 3 supplies signed 16-bit interleaved PCM in WG4 speaker order.
// Keep VLC's video clock and let AVFoundation render the original sound field.
final class SpatialAudio {
    typealias Context = UnsafeMutableRawPointer?
    typealias Play = @convention(c) (Context, UnsafeRawPointer?, UInt32, Int64) -> Void
    typealias State = @convention(c) (Context, Int64) -> Void
    typealias Flush = @convention(c) (Context) -> Void
    typealias Setup = @convention(c) (UnsafeMutablePointer<Context>?, UnsafeMutablePointer<CChar>?,
                                     UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> Int32
    typealias SetCallbacks = @convention(c) (Handle, Play, State, State, Flush, Flush?, Context) -> Void
    typealias SetFormat = @convention(c) (Handle, Setup, Flush?) -> Void
    typealias Clock = @convention(c) () -> Int64

    let renderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let clock: Clock
    private var format: CMAudioFormatDescription?
    private var channels = 0
    private var origin: Int64 = 0
    private var pausedAt: Int64?
    private let lock = NSLock()
    private var stopped = false

    init(clock: @escaping Clock) {
        self.clock = clock
        renderer.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.addRenderer(renderer)
    }

    private static func output(_ context: Context) -> SpatialAudio {
        Unmanaged<SpatialAudio>.fromOpaque(context!).takeUnretainedValue()
    }

    func attach(_ player: Handle, callbacks: SetCallbacks, setup: SetFormat) {
        callbacks(player, { context, data, count, pts in
            if let data { SpatialAudio.output(context).play(data, frames:Int(count), pts:pts) }
        }, { context, date in SpatialAudio.output(context).pause(date) },
           { context, date in SpatialAudio.output(context).resume(date) },
           { context in SpatialAudio.output(context).flush() }, nil, Unmanaged.passUnretained(self).toOpaque())
        setup(player, { context, _, rate, channels in
            guard let context, let rate, let channels else { return -1 }
            if channels.pointee > 8 { channels.pointee = 8 }
            return SpatialAudio.output(context.pointee).configure(rate.pointee, channels.pointee) ? 0 : -1
        }, nil)
    }

    private func configure(_ rate: UInt32, _ count: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, rate > 0 else { return false }
        let tag: AudioChannelLayoutTag
        switch count {
        case 1: tag = kAudioChannelLayoutTag_Mono
        case 2: tag = kAudioChannelLayoutTag_Stereo
        case 3: tag = kAudioChannelLayoutTag_DVD_4
        case 4: tag = kAudioChannelLayoutTag_Quadraphonic
        case 5: tag = kAudioChannelLayoutTag_MPEG_5_0_B
        case 6: tag = kAudioChannelLayoutTag_MPEG_5_1_A
        case 7: tag = kAudioChannelLayoutTag_MPEG_6_1_A
        case 8: tag = kAudioChannelLayoutTag_MPEG_7_1_C
        default: return false
        }
        guard let layout = AVAudioChannelLayout(layoutTag:tag) else { return false }
        let pcm = AVAudioFormat(commonFormat:.pcmFormatInt16, sampleRate:Double(rate),
                                interleaved:true, channelLayout:layout)
        renderer.flush()
        format = pcm.formatDescription
        channels = Int(count)
        origin = 0
        return true
    }

    static func reorder(_ samples: UnsafeMutablePointer<Int16>, frames: Int, channels: Int) {
        guard channels >= 6 else { return }
        // Move center and LFE ahead of the side and rear pairs.
        for frame in 0..<frames {
            let row = samples.advanced(by:frame * channels)
            let center = row[channels-2], bass = row[channels-1]
            for i in stride(from:channels-1,through:4,by:-1) { row[i] = row[i-2] }
            row[2] = center
            row[3] = bass
        }
    }

    private func play(_ data: UnsafeRawPointer, frames: Int, pts: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, let format, frames > 0 else { return }
        let length = frames * channels * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator:nil,memoryBlock:nil,blockLength:length,
            blockAllocator:nil,customBlockSource:nil,offsetToData:0,dataLength:length,flags:0,
            blockBufferOut:&block) == noErr, let block else { return }
        var destination: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferAssureBlockMemory(block) == noErr,
              CMBlockBufferGetDataPointer(block,atOffset:0,lengthAtOffsetOut:nil,totalLengthOut:nil,
                                          dataPointerOut:&destination) == noErr, let destination else { return }
        let bytes = UnsafeMutableRawPointer(destination)
        bytes.copyMemory(from:data,byteCount:length)
        Self.reorder(bytes.assumingMemoryBound(to:Int16.self),frames:frames,channels:channels)
        if renderer.status == .failed { renderer.flush(); origin = 0 }
        // Callback PTS values are absolute microseconds on libvlc_clock().
        // Re-anchor after a flush, retaining VLC's intended audio lead.
        if origin == 0 {
            origin = clock()
            synchronizer.setRate(1,time:.zero)
        }
        var sample: CMSampleBuffer?
        let time = CMTime(value:pts-origin,timescale:1_000_000)
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator:nil,dataBuffer:block,
            formatDescription:format,sampleCount:frames,presentationTimeStamp:time,
            packetDescriptions:nil,sampleBufferOut:&sample) == noErr, let sample else { return }
        renderer.enqueue(sample)
    }

    private func pause(_ date: Int64) {
        lock.lock()
        defer { lock.unlock() }
        pausedAt = date
        synchronizer.rate = 0
    }

    private func resume(_ date: Int64) {
        lock.lock()
        defer { lock.unlock() }
        if let pausedAt, origin != 0 { origin += date - pausedAt }
        pausedAt = nil
        if !stopped { synchronizer.rate = 1 }
    }

    func flush(stop: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        if stop { stopped = true }
        renderer.flush()
        origin = 0
        pausedAt = nil
    }
}

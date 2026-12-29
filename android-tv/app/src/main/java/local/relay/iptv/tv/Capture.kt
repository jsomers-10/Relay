package local.relay.iptv.tv

import android.net.Uri
import androidx.media3.exoplayer.hls.playlist.HlsMediaPlaylist
import androidx.media3.exoplayer.hls.playlist.HlsMultivariantPlaylist
import androidx.media3.exoplayer.hls.playlist.HlsPlaylistParser
import kotlinx.coroutines.*
import okhttp3.HttpUrl
import okhttp3.Request
import java.io.File
import java.io.IOException

data class Piece(val sequence: Long, val duration: Long, val file: File, val discontinuity: Boolean)

fun manifest(parts: List<Piece>, targetSeconds: Long, ended: Boolean) = buildString {
    appendLine("#EXTM3U")
    appendLine("#EXT-X-VERSION:3")
    appendLine("#EXT-X-TARGETDURATION:$targetSeconds")
    appendLine("#EXT-X-MEDIA-SEQUENCE:${parts.first().sequence}")
    for (part in parts) {
        if (part.discontinuity) appendLine("#EXT-X-DISCONTINUITY")
        appendLine("#EXTINF:${part.duration / 1000000.0},")
        appendLine(part.file.name)
    }
    if (ended) appendLine("#EXT-X-ENDLIST")
}

private const val reserve = 192L * 1024 * 1024
private fun requireSpace(file: File) {
    if (file.usableSpace < reserve) throw ImportError("Insufficient TV storage.")
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
suspend fun captureHls(channel: Channel, folder: File, minutes: Int, until: Long, requireVod: Boolean = false, ready: (File) -> Unit) {
    val client = streamClient(channel)
    val index = folder.resolve("live.m3u8")
    val parts = ArrayDeque<Piece>()
    var duration = 0L
    var link = channel.url
    var last = -1L
    var announced = false
    var target = 1L
    fun publish(ended: Boolean) {
        val tmp = folder.resolve("index.tmp")
        tmp.writeText(manifest(parts,target,ended))
        if (!tmp.renameTo(index)) throw IOException()
    }
    fun request(url: HttpUrl) = client.newCall(Request.Builder().url(url).build()).execute().also {
        if (!it.isSuccessful) { it.close(); throw IOException() }
    }
    var redirects = 0
    try {
        while (System.currentTimeMillis()<until) {
            currentCoroutineContext().ensureActive()
            val playlist = request(link).use { response ->
                val source = response.body!!.source()
                if (source.request(4L*1024*1024)) throw ImportError("Unsupported live playlist.")
                HlsPlaylistParser().parse(Uri.parse(response.request.url.toString()),source.inputStream())
            }
            if (playlist is HlsMultivariantPlaylist) {
                if (++redirects > 3) throw ImportError("Nested playlist limit reached.")
                val variant = playlist.variants.firstOrNull { it.audioGroupId == null }
                    ?: throw ImportError("Recording requires combined audio and video.")
                link = address(variant.url.toString())
                continue
            }
            val list = playlist as HlsMediaPlaylist
            if (requireVod && !list.hasEndTag) throw ImportError("Only completed HLS titles can be downloaded.")
            target = maxOf(1L,(list.targetDurationUs + 999999)/1000000)
            val base = address(list.baseUri)
            for ((i,segment) in list.segments.withIndex()) {
                val seq = list.mediaSequence+i
                if (requireVod && segment.hasGapTag) throw ImportError("Incomplete HLS title.")
                if (seq<=last || segment.hasGapTag) continue
                if (segment.fullSegmentEncryptionKeyUri!=null || segment.drmInitData!=null ||
                    segment.initializationSegment!=null || segment.byteRangeLength>=0)
                    throw ImportError("Only clear, complete MPEG-TS segments are supported.")
                currentCoroutineContext().ensureActive()
                requireSpace(folder)
                val file = folder.resolve("$seq.ts")
                val url = base.resolve(segment.url) ?: throw IOException()
                request(url).use { response ->
                    val source = response.body!!.source()
                    if (!source.request(189) || source.buffer[0]!=0x47.toByte() || source.buffer[188]!=0x47.toByte())
                        throw ImportError("Expected MPEG-TS video.")
                    file.outputStream().use { output ->
                        val bytes = ByteArray(65536)
                        var size = 0L
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val n = source.read(bytes)
                            if (n<0) break
                            size+=n
                            if (size>96L*1024*1024) throw ImportError("Segment too large.")
                            output.write(bytes,0,n)
                        }
                    }
                }
                val discontinuity = last>=0 && (seq!=last+1 ||
                    (i>0 && segment.relativeDiscontinuitySequence!=list.segments[i-1].relativeDiscontinuitySequence))
                parts.add(Piece(seq,segment.durationUs,file,discontinuity))
                last=seq
                duration+=segment.durationUs
                if (minutes>0) {
                    val retired = mutableListOf<File>()
                    while(parts.size>3 && duration>minutes*60000000L) {
                        val old = parts.removeFirst()
                        duration-=old.duration
                        retired.add(old.file)
                    }
                    publish(false)
                    retired.forEach { it.delete() }
                    if(!announced && parts.size>=2) { announced=true; ready(index) }
                }
                if (System.currentTimeMillis()>=until) {
                    if (requireVod) throw ImportError("Download timed out.")
                    break
                }
            }
            if (list.hasEndTag) break
            delay((target*500).coerceIn(500,4000))
        }
    } finally {
        if (parts.isNotEmpty()) {
            publish(true)
            if(!announced) ready(index)
        }
    }
    if (parts.isEmpty()) throw ImportError("No playable segments.")
}

suspend fun recordTransport(channel: Channel, file: File, until: Long) {
    streamClient(channel).newCall(Request.Builder().url(channel.url).build()).execute().use { response ->
        if(!response.isSuccessful) throw IOException()
        val source = response.body!!.source()
        if(!source.request(189) || source.buffer[0]!=0x47.toByte() || source.buffer[188]!=0x47.toByte())
            throw ImportError("Expected a direct MPEG-TS channel.")
        file.outputStream().use { out ->
            val buffer=ByteArray(65536)
            while(System.currentTimeMillis()<until) {
                currentCoroutineContext().ensureActive()
                requireSpace(file.parentFile!!)
                val n = source.read(buffer)
                if(n<0) break
                out.write(buffer,0,n)
            }
        }
    }
}

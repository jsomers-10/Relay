package local.relay.iptv.tv

import androidx.compose.runtime.*
import androidx.tv.material3.Text
import androidx.work.*
import kotlinx.coroutines.*
import okhttp3.Request
import java.io.File
import java.io.IOException

fun Catalog.download(id: Long) = context.noBackupFilesDir.resolve("video-$id.mp4")

fun rangeMatches(contentRange: String?, start: Long, length: Long): Boolean {
    val match = Regex("bytes ([0-9]+)-([0-9]+)/([0-9]+)").matchEntire(contentRange.orEmpty()) ?: return false
    val (first,last,total) = match.destructured
    return length>0 && first.toLongOrNull()==start && last.toLongOrNull()==start+length-1 &&
        total.toLongOrNull()==start+length
}

suspend fun Catalog.saveMovie(channel: Channel) = withContext(Dispatchers.IO) {
    val file = download(channel.id)
    if(channel.url.encodedPath.endsWith(".m3u8",true) || channel.hls) {
        val dir = context.cacheDir.resolve("movie-${channel.id}")
        dir.mkdirs()
        val output = File(file.path+".mux")
        try {
            captureHls(channel,dir,0,System.currentTimeMillis()+7200000,requireVod=true) {}
            remux(dir.resolve("live.m3u8"),output)
            ensureActive()
            if(!output.renameTo(file)) throw IOException()
        } finally { dir.deleteRecursively(); output.delete() }
        return@withContext
    }
    val partial = File(file.path+".part")
    val validator = File(file.path+".etag")
    val old = if(validator.isFile) validator.readText() else ""
    val offset = if(old.isNotEmpty()) partial.length() else 0L
    val request = Request.Builder().url(channel.url)
    if(offset>0) request.header("Range","bytes=$offset-").header("If-Range",old)
    streamClient(channel).newCall(request.build()).execute().use { response ->
        val body = response.body!!
        val length = body.contentLength()
        val append = offset>0 && response.code==206 && rangeMatches(response.header("Content-Range"),offset,length)
            && response.header("ETag",old)==old
        if(!append && response.code!=200) {
            if(response.code==416 || response.code==206) validator.delete()
            throw IOException()
        }
        if(length<=0 || length>file.parentFile!!.usableSpace-192L*1024*1024)
            throw ImportError("Unknown size or insufficient storage.")
        val source = body.source()
        if(!append) {
            if(!source.request(12) || source.buffer.snapshot(12).substring(4,8).utf8()!="ftyp")
                throw ImportError("Expected MP4 video.")
            validator.delete()
            partial.outputStream().close()
            response.header("ETag")?.takeUnless { it.startsWith("W/") }?.let { validator.writeText(it) }
        }
        java.io.FileOutputStream(partial,append).use { output ->
            val bytes=ByteArray(65536)
            while(true) {
                ensureActive()
                val size = source.read(bytes)
                if(size<0) break
                output.write(bytes,0,size)
            }
        }
        ensureActive()
        if(partial.length()!=length+(if(append) offset else 0L) || !partial.renameTo(file)) throw IOException()
        validator.delete()
    }
    Unit
}

@Composable
fun Download(catalog: Catalog, item: Item, channel: Channel) {
    if(item.kind=="live" || channel.transport.isNotEmpty() ||
        channel.url.encodedPath.substringAfterLast('.').lowercase() !in setOf("mp4","m3u8")) return
    val work = remember { WorkManager.getInstance(catalog.context) }
    val name = "download-${item.id}"
    val jobs by remember(name) { work.getWorkInfosForUniqueWorkFlow(name) }.collectAsState(initial=emptyList())
    val active = jobs.any { !it.state.isFinished }
    val file = catalog.download(item.id)
    val partial = File(file.path+".part")
    var removed by remember(jobs) { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val saved = !removed && file.exists()
    Action(when {
        active -> if(channel.url.encodedPath.endsWith(".mp4",true)) "Pause download" else "Cancel download"
        confirm -> "Confirm removal"
        saved -> "Remove offline copy"
        partial.exists() -> "Resume download"
        else -> "Download MP4"
    }) {
        if (active) work.cancelUniqueWork(name)
        else if (saved && !confirm) confirm=true
        else if(saved) {
            removed=file.delete()
            confirm=false
        } else {
            val request=OneTimeWorkRequestBuilder<Transfer>().setInputData(workDataOf("movie" to item.id))
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
            work.enqueueUniqueWork(name,ExistingWorkPolicy.KEEP,request)
        }
    }
    if(active) Text("Queued or downloading in background",color=accent)
    if(!active && !removed && partial.exists()) Action("Discard partial download") {
        partial.delete()
        File(file.path+".etag").delete()
        removed=true
    }
    jobs.firstOrNull { it.state==WorkInfo.State.FAILED }?.let {
        Text(it.outputData.getString("message") ?: "Download interrupted. Retry when connected.",color=accent)
    }
}

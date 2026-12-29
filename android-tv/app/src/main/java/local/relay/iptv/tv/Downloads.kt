package local.relay.iptv.tv

import androidx.compose.runtime.*
import androidx.tv.material3.Text
import kotlinx.coroutines.*
import okhttp3.Request
import java.io.File
import java.io.IOException

fun Catalog.download(id: Long) = context.noBackupFilesDir.resolve("video-$id.mp4")

private suspend fun Catalog.saveMovie(channel: Channel) = withContext(Dispatchers.IO) {
    val client = streamClient(channel)
    val file = download(channel.id)
    val partial = File(file.path+".part")
    try {
        client.newCall(Request.Builder().url(channel.url).build()).execute().use { response ->
            if (response.code!=200) throw IOException()
            val body = response.body!!
            val length = body.contentLength()
            if(length<=0 || length > file.parentFile!!.usableSpace-128L*1024*1024)
                throw ImportError("Unknown size or insufficient storage.")
            val source=body.source()
            if(!source.request(12) || source.buffer.snapshot(12).substring(4,8).utf8()!="ftyp")
                throw ImportError("This provider did not return an MP4 file.")
            partial.outputStream().use { output ->
                val buffer = ByteArray(65536)
                while (true) {
                    ensureActive()
                    val n = source.read(buffer)
                    if(n<0) break
                    output.write(buffer,0,n)
                }
            }
            ensureActive()
            if(partial.length()!=length || !partial.renameTo(file)) throw IOException()
        }
    } finally {
        if (partial.exists()) partial.delete()
    }
}

@Composable
fun Download(catalog: Catalog, item: Item, channel: Channel) {
    if (item.kind=="live" || !channel.url.encodedPath.endsWith(".mp4",true)) return
    val scope = rememberCoroutineScope()
    var saved by remember { mutableStateOf(catalog.download(item.id).exists()) }
    var task by remember { mutableStateOf<Job?>(null) }
    var message by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf(false) }
    Action(when {
        task!=null -> "Cancel download"
        confirm -> "Confirm removal"
        saved -> "Remove offline copy"
        else -> "Download MP4"
    }) {
        if (task!=null) task?.cancel()
        else if (saved && !confirm) confirm=true
        else task=scope.launch {
            try {
                if (saved) {
                    if(!withContext(Dispatchers.IO) { catalog.download(item.id).delete() }) throw IOException()
                } else catalog.saveMovie(channel)
                saved = !saved
                message = if (saved) "Available offline" else "Copy removed"
                confirm=false
            } catch (e: CancellationException) { throw e }
            catch (e: ImportError) { message=e.reason }
            catch (_: Exception) { message="Could not update offline copy." }
            finally { task=null }
        }
    }
    Text(if (task!=null) "Keep this screen open while downloading." else message,color=accent)
}

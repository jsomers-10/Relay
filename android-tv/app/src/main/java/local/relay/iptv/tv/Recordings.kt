package local.relay.iptv.tv

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.tv.material3.Text
import androidx.work.WorkManager
import kotlinx.coroutines.*
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.text.DateFormat
import java.util.Date

private data class Recording(val id: Long,val title: String,val start: Long,val state: String,val rule: Boolean=false)

private suspend fun Catalog.recordings() = read { db ->
    db.rawQuery("""SELECT id,title,start,state,0 FROM jobs
        UNION ALL SELECT id,title,0,'Series',1 FROM rules ORDER BY 5 DESC,3 DESC""",null).use {
        buildList { while(it.moveToNext()) add(Recording(it.getLong(0),it.getString(1),it.getLong(2),it.getString(3),it.getInt(4)==1)) }
    }
}

private suspend fun Catalog.cancel(row: Recording) {
    val manager = WorkManager.getInstance(context)
    read { db ->
        if (row.rule) {
            db.rawQuery("SELECT id FROM jobs WHERE rule=? AND state='Scheduled'",arrayOf(row.id.toString())).use {
                while(it.moveToNext()) manager.cancelUniqueWork("record-"+it.getLong(0)).result.get()
            }
            db.delete("jobs","rule=? AND state='Scheduled'",arrayOf(row.id.toString()))
            db.delete("rules","id=?",arrayOf(row.id.toString()))
        } else {
            manager.cancelUniqueWork("record-"+row.id).result.get()
            db.execSQL("UPDATE jobs SET state='Stopped' WHERE id=?",arrayOf(row.id))
        }
    }
}

@Composable
fun RecordActions(catalog: Catalog,item: Item,programme: Programme? = null) {
    var message by remember { mutableStateOf("") }
    val scope=rememberCoroutineScope()
    fun request(series: Boolean) {
        scope.launch {
            message=try {
                catalog.record(item,programme,series)
                "See Recordings for status"
            } catch(e: ImportError) { e.reason }
            catch(e: CancellationException) { throw e }
            catch(_: Exception) { "Unable to schedule recording" }
        }
    }
    Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
        Action(if(programme==null) "Record now" else "Record programme") { request(false) }
        if(programme!=null) Action("Record series") { request(true) }
    }
    if(message.isNotBlank()) Text(message,color=accent)
}

@Composable
fun Recordings(catalog: Catalog,back: () -> Unit) {
    var rows by remember { mutableStateOf(emptyList<Recording>()) }
    var selection by remember { mutableStateOf<Recording?>(null) }
    var playing by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(playing) {
        while(!playing) {
            rows=catalog.recordings()
            delay(1200)
        }
    }
    val row=rows.find { it.id==selection?.id && it.rule==selection?.rule }
    if(row==null) {
        val time=DateFormat.getDateTimeInstance(DateFormat.SHORT,DateFormat.SHORT)
        Choices("Recordings",listOf("Back")+rows.map {
            it.state+"   ·   "+it.title+if(it.rule) "" else "   ·   "+time.format(Date(it.start))
        },back) {
            if(it==0) back() else { selection=rows[it-1]; message=""; confirm=false }
        }
    } else if(playing) {
        Playback(catalog,Shelf(),0,1,{}, { playing=false },row.id)
    } else {
        val picker=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("video/mp4")) { uri ->
            if(uri!=null) scope.launch {
                message="Exporting…"
                try { catalog.export(row.id,uri); message="MP4 exported" }
                catch(e: CancellationException) { throw e }
                catch(_: Exception) { message="Export failed. Check storage and MP4 codec support." }
            }
        }
        Panel(row.title,{ selection=null }) { first ->
            Action("Back",first) { selection=null }
            Text(row.state,color=accent)
            if(row.rule || row.state in listOf("Recording","Scheduled")) {
                Action(if(row.rule) "Cancel series" else "Stop or cancel") {
                    scope.launch { catalog.cancel(row); selection=null }
                }
            } else {
                if(catalog.recorded(row.id).isFile) {
                    Action("Play") { playing=true }
                    Action("Export MP4") {
                        try { picker.launch("Relay-${row.id}.mp4") }
                        catch(_: android.content.ActivityNotFoundException) { message="No document picker installed." }
                    }
                }
                Action(if(confirm) "Confirm deletion" else "Delete") {
                    if(!confirm) confirm=true else scope.launch {
                        catalog.read { db ->
                            if(catalog.folder(row.id).deleteRecursively()) db.delete("jobs","id=?",arrayOf(row.id.toString()))
                        }
                        selection=null
                    }
                }
            }
            if(message.isNotBlank()) Text(message,color=ink)
        }
    }
}

// Remux compatible tracks without decoding video or loading the recording into memory.
private suspend fun Catalog.export(id: Long, output: Uri) = withContext(Dispatchers.IO) {
    val file = recorded(id)
    val temporary = File.createTempFile("export",".mp4",context.cacheDir)
    try {
        remux(file,temporary)
        val stream=context.contentResolver.openOutputStream(output) ?: throw IOException()
        stream.use { dest -> temporary.inputStream().use { it.copyTo(dest) } }
    } finally { temporary.delete() }
}

suspend fun remux(file: File, temporary: File) {
    val lines=if(file.extension=="ts") emptyList() else file.readLines()
    val durations=lines.filter { it.startsWith("#EXTINF:") }.map { (it.substringAfter(':').substringBefore(',').toDouble()*1000000).toLong() }
    val pieces = if(file.extension=="ts") listOf(file) else lines
        .filter { it.matches(Regex("[0-9]+[.]ts")) }.map { file.parentFile!!.resolve(it) }
    val mux=MediaMuxer(temporary.path,MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    val targets=mutableMapOf<Int,Int>()
    val buffer=ByteBuffer.allocateDirect(4*1024*1024)
    val info=MediaCodec.BufferInfo()
    var base=0L
    try {
        for ((index,piece) in pieces.withIndex()) {
            val input=MediaExtractor()
            try {
                input.setDataSource(piece.path)
                for (i in 0 until input.trackCount) {
                    val format=input.getTrackFormat(i)
                    val mime=format.getString(MediaFormat.KEY_MIME).orEmpty()
                    if(!mime.startsWith("audio/") && !mime.startsWith("video/")) continue
                    input.selectTrack(i)
                    if(base==0L) targets[i]=mux.addTrack(format)
                }
                if(base==0L) mux.start()
                val first=input.sampleTime
                var last=base
                while(input.sampleTrackIndex>=0) {
                    currentCoroutineContext().ensureActive()
                    val size=input.readSampleData(buffer,0)
                    if(size<0) break
                    val time=base+(input.sampleTime-first).coerceAtLeast(0)
                    info.set(0,size,time,if (input.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                    mux.writeSampleData(targets.getValue(input.sampleTrackIndex),buffer,info)
                    last=maxOf(last,time)
                    if(!input.advance()) break
                }
                require(last>base)
                base+=durations.getOrNull(index) ?: (last-base)
            } finally { input.release() }
        }
        mux.stop()
    } finally { mux.release() }
}

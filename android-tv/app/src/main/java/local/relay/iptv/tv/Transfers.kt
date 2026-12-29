package local.relay.iptv.tv

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.ServiceInfo
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.work.*
import kotlinx.coroutines.*
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

fun Catalog.folder(id: Long) = context.noBackupFilesDir.resolve("record-$id")
fun Catalog.recorded(id: Long): File {
    val folder = folder(id)
    return folder.resolve("live.m3u8").takeIf { it.exists() } ?: folder.resolve("video.ts")
}

fun Catalog.enqueue(id: Long, start: Long, stop: Long) {
    val work = OneTimeWorkRequestBuilder<Transfer>()
        .setInputData(workDataOf("recording" to id, "stop" to stop))
        .setInitialDelay((start-System.currentTimeMillis()).coerceAtLeast(0),TimeUnit.MILLISECONDS)
        .build()
    WorkManager.getInstance(context).enqueueUniqueWork("record-$id",ExistingWorkPolicy.KEEP,work)
}

suspend fun Catalog.record(item: Item, programme: Programme? = null, series: Boolean = false) {
    if (channel(item.id).transport.isNotEmpty()) throw ImportError("Recording requires HTTP video.")
    val now = System.currentTimeMillis()
    val active = read { db ->
        db.rawQuery("SELECT 1 FROM jobs WHERE src=? AND station=? AND state='Recording' AND stop>? LIMIT 1",
            arrayOf(item.source.toString(),item.station,now.toString())).use { it.moveToFirst() }
    }
    if (active && programme==null) throw ImportError("Already recording. Open Recordings to stop.")
    if (series && programme!=null) {
        read { db ->
            db.execSQL("INSERT OR IGNORE INTO rules(src,station,title) VALUES(?,?,?)",
                arrayOf<Any>(item.source,item.station,programme.title))
        }
        scheduleSeries(item.source)
        return
    }
    val start = programme?.start ?: now
    val stop = programme?.stop ?: now+7200000
    if (stop<=now) throw ImportError("This programme has ended.")
    val id = read { db ->
        db.compileStatement("""INSERT OR IGNORE INTO jobs(src,station,title,start,stop,data,state)
            SELECT src,station,?,?,?,data,'Scheduled' FROM media WHERE id=?""").use {
            it.bindString(1,programme?.title ?: item.name)
            it.bindLong(2,start)
            it.bindLong(3,stop)
            it.bindLong(4,item.id)
            it.executeInsert()
        }
    }
    if (id<0) throw ImportError("Already scheduled.")
    enqueue(id,start,stop)
}

suspend fun Catalog.scheduleSeries(source: Long) {
    read { db ->
        db.execSQL("""INSERT OR IGNORE INTO jobs(src,station,title,start,stop,data,state,rule)
            SELECT r.src,r.station,r.title,g.start,g.stop,m.data,'Scheduled',r.id
            FROM rules r JOIN guide g ON g.src=r.src AND g.station=r.station AND g.title=r.title
            JOIN media m ON m.src=r.src AND m.station=r.station
            WHERE r.src=? AND g.stop>?""",arrayOf(source,System.currentTimeMillis()))
        db.rawQuery("SELECT id,start,stop FROM jobs WHERE src=? AND state='Scheduled' AND rule IS NOT NULL",
            arrayOf(source.toString())).use {
            while(it.moveToNext()) enqueue(it.getLong(0),it.getLong(1),it.getLong(2))
        }
    }
}

suspend fun Catalog.state(id: Long, value: String) = read { db ->
    db.execSQL("UPDATE jobs SET state=? WHERE id=?",arrayOf<Any>(value,id))
}

class Transfer(context: Context, params: WorkerParameters) : CoroutineWorker(context,params) {
    private val catalog = Catalog(context)
    private val recording = inputData.getLong("recording",0)
    private val movie = inputData.getLong("movie",0)

    private fun notification(): ForegroundInfo {
        val service = applicationContext.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT>=26) service.createNotificationChannel(
            NotificationChannel("transfers","Recordings and downloads",NotificationManager.IMPORTANCE_LOW))
        val notification = NotificationCompat.Builder(applicationContext,"transfers")
            .setSmallIcon(R.drawable.relay).setOngoing(true)
            .setContentTitle(if(movie!=0L) "Downloading in Relay" else "Recording in Relay")
            .addAction(R.drawable.relay,"Stop",WorkManager.getInstance(applicationContext).createCancelPendingIntent(id))
            .build()
        return ForegroundInfo(id.hashCode().or(1),notification,
            if(Build.VERSION.SDK_INT>=29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0)
    }

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val until = inputData.getLong("stop",0)
        var state = "Failed"
        try {
            if(recording!=0L && until<=System.currentTimeMillis()) {
                state="Missed"
                return@withContext Result.failure()
            }
            setForeground(notification())
            if(movie!=0L) {
                catalog.saveMovie(catalog.channel(movie))
            } else {
                val channel = catalog.recordingChannel(recording)
                val directory = catalog.folder(recording)
                directory.mkdirs()
                catalog.state(recording,"Recording")
                if(channel.hls || channel.url.encodedPath.endsWith(".m3u8",true))
                    captureHls(channel,directory,0,until) {}
                else recordTransport(channel,directory.resolve("video.ts"),until)
                state="Saved"
            }
            Result.success()
        } catch(e: CancellationException) {
            state="Stopped"
            throw e
        } catch(e: ImportError) {
            state=e.reason
            Result.failure(workDataOf("message" to e.reason))
        } catch(_: IOException) {
            if(movie!=0L && runAttemptCount<3) Result.retry() else Result.failure()
        } catch(_: Exception) {
            Result.failure()
        } finally {
            if(recording!=0L) withContext(NonCancellable) {
                catalog.state(recording,if(state!="Saved" && catalog.recorded(recording).length()>0) "Partial" else state)
            }
        }
    }
}

class GuideRefresh(context: Context, params: WorkerParameters) : CoroutineWorker(context,params) {
    override suspend fun doWork(): Result {
        val catalog=Catalog(applicationContext)
        val source=inputData.getLong("source",0)
        return try {
            catalog.loadGuide(source,"",false)
            Result.success()
        } catch(e: CancellationException) { throw e }
        catch(_: IOException) { if(runAttemptCount<2) Result.retry() else Result.failure() }
        catch(_: Exception) { Result.failure() }
    }
}

fun Catalog.automaticGuide(source: Long, enabled: Boolean) {
    val name="guide-$source"
    val work=WorkManager.getInstance(context)
    if(enabled) {
        val task=PeriodicWorkRequestBuilder<GuideRefresh>(12,TimeUnit.HOURS)
            .setInputData(workDataOf("source" to source))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .build()
        work.enqueueUniquePeriodicWork(name,ExistingPeriodicWorkPolicy.KEEP,task)
    } else work.cancelUniqueWork(name)
    settings.edit().putBoolean(name,enabled).apply()
}

package local.relay.iptv.tv

import android.Manifest
import android.app.*
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.util.JsonReader
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.dp
import androidx.tv.material3.Text
import kotlinx.coroutines.*
import okhttp3.Request
import org.json.JSONObject

class Reminder : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val channel = "programmes"
        val notification = if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(channel,"Programme reminders",NotificationManager.IMPORTANCE_HIGH))
            Notification.Builder(context,channel)
        } else Notification.Builder(context)
        val launch = PendingIntent.getActivity(context,0,Intent(context,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE)
        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) return
        manager.notify(intent.action.hashCode(),notification.setSmallIcon(R.drawable.relay)
            .setContentTitle(intent.getStringExtra("title")).setContentText(intent.getStringExtra("station"))
            .setAutoCancel(true).setContentIntent(launch).build())
    }
}

@Composable
fun Remind(context: Context, item: Item, program: Programme) {
    val intent = Intent(context,Reminder::class.java).setAction("${item.id}/${program.start}")
        .putExtra("title",program.title).putExtra("station",item.name)
    fun existing() = PendingIntent.getBroadcast(context,0,intent,PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE)
    var enabled by remember { mutableStateOf(existing()!=null) }
    var denied by remember { mutableStateOf(false) }
    val alarm = context.getSystemService(AlarmManager::class.java)
    fun schedule() {
        val pending = PendingIntent.getBroadcast(context,0,intent,PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE)
        alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP,program.start-300000,pending)
        enabled=true
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (it) schedule() else denied=true
    }
    Action(if(enabled) "Cancel reminder" else "Remind me") {
        if(enabled) {
            existing()?.let { alarm.cancel(it); it.cancel() }
            enabled=false
        } else if(Build.VERSION.SDK_INT>=33) permission.launch(Manifest.permission.POST_NOTIFICATIONS)
        else schedule()
    }
    if(denied) Text("Notifications disabled",color=accent)
}

private suspend fun station(catalog: Catalog,id: String) = withContext(Dispatchers.IO) {
    JsonReader(catalog.context.assets.open("Stations.json").reader()).use { reader ->
        reader.beginObject()
        if (reader.nextName()=="stations") {
            reader.beginObject()
            while (reader.hasNext()) {
                val key = reader.nextName()
                if (key.equals(id.substringBefore('@'),true)) {
                    reader.beginArray()
                    return@withContext reader.nextString()+" · "+reader.nextString() to reader.nextString()
                }
                reader.skipValue()
            }
        }
        null
    }
}

private val images = object : android.util.LruCache<String,Bitmap>(4*1024*1024) {
    override fun sizeOf(key: String,value: Bitmap) = value.byteCount
}
private suspend fun picture(url: String): Bitmap? = withContext(Dispatchers.IO) {
    images.get(url)?.let { return@withContext it }
    val link = address(url)
    if (!link.isHttps) return@withContext null
    http.newCall(Request.Builder().url(link).build()).execute().use { response ->
        if(!response.isSuccessful) return@withContext null
        val input = response.body!!.source()
        if (input.request(3L*1024*1024)) return@withContext null
        val bytes = input.readByteArray()
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes,0,bytes.size,options)
        if (options.outWidth !in 1..8192 || options.outHeight !in 1..8192) return@withContext null
        while(maxOf(options.outWidth,options.outHeight)/options.inSampleSize.coerceAtLeast(1)>512)
            options.inSampleSize = options.inSampleSize.coerceAtLeast(1)*2
        options.inJustDecodeBounds=false
        BitmapFactory.decodeByteArray(bytes,0,bytes.size,options)?.also { images.put(url,it) }
    }
}

private suspend fun tmdb(token: String, item: Item): Pair<String,String>? = withContext(Dispatchers.IO) {
    val path = if (item.kind=="movie") "movie" else "tv"
    val url = address("https://api.themoviedb.org/3/search/"+path).newBuilder()
        .addQueryParameter("query",item.show.ifBlank { item.name })
    val request = Request.Builder()
    if (token.matches(Regex("[a-fA-F0-9]{32}"))) url.addQueryParameter("api_key",token)
    else request.header("Authorization","Bearer $token")
    http.newCall(request.url(url.build()).build()).execute().use {
        if(!it.isSuccessful) throw ImportError("Check your TMDB credentials.")
        val source = it.body!!.source()
        if(source.request(2000000)) throw ImportError("Metadata response too large.")
        val result = JSONObject(source.readUtf8()).getJSONArray("results").optJSONObject(0) ?: return@withContext null
        val poster = result.optString("poster_path")
        result.optString("overview") to if(poster.startsWith("/")) "https://image.tmdb.org/t/p/w342$poster" else ""
    }
}

@Composable
fun Artwork(catalog: Catalog,item: Item,logo: String) {
    var text by remember { mutableStateOf("") }
    var bitmap by remember { mutableStateOf<Bitmap?>(null) }
    val scope = rememberCoroutineScope()
    val live = item.kind=="live"
    if (live && logo.isBlank() && item.station.isBlank()) return
    Action(if(live) "Channel information" else "Look up on TMDB") {
        scope.launch {
            try {
                val match = if (live) station(catalog,item.station) else {
                    val token = catalog.credential()
                    if (token.isBlank()) throw ImportError("Connect TMDB in Settings.")
                    tmdb(token,item)
                }
                text = match?.first ?: "No match found"
                val url = match?.second.orEmpty().ifEmpty { logo }
                if(url.isNotBlank()) bitmap=picture(url)
            } catch (e: CancellationException) { throw e }
            catch (e: ImportError) { text=e.reason }
            catch (_: Exception) { text="Information unavailable" }
        }
    }
    Row(horizontalArrangement=Arrangement.spacedBy(12.dp)) {
        bitmap?.let { Image(it.asImageBitmap(),null,Modifier.size(120.dp)) }
        if(text.isNotEmpty()) Text(text,color=ink)
    }
}

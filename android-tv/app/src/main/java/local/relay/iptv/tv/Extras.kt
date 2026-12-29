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
import okio.buffer
import okio.source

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

private suspend fun station(catalog: Catalog,id: String,name: String) = withContext(Dispatchers.IO) {
    JsonReader(catalog.context.assets.open("Stations.json").reader()).use { reader ->
        var candidate: Pair<String,String>?=null
        var ambiguous=false
        reader.beginObject()
        if (reader.nextName()=="stations") {
            var candidate: Pair<String,String>?=null
        var ambiguous=false
        reader.beginObject()
            while (reader.hasNext()) {
                val key = reader.nextName()
                if (key.equals(id.substringBefore('@'),true)) {
                    reader.beginArray()
                    return@withContext reader.nextString()+" · "+reader.nextString() to reader.nextString()
                }
                if(id.isBlank()) {
                    reader.beginArray()
                    val title=reader.nextString()
                    if(title.equals(name,true)) {
                        ambiguous=candidate!=null
                        candidate=title+" · "+reader.nextString() to reader.nextString()
                    }
                    while(reader.hasNext()) reader.skipValue()
                    reader.endArray()
                } else reader.skipValue()
            }
        }
        if(ambiguous) null else candidate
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
        decodePicture(bytes)?.also { images.put(url,it) }
    }
}

private fun decodePicture(bytes: ByteArray): Bitmap? {
    val options=BitmapFactory.Options().apply { inJustDecodeBounds=true; inSampleSize=1 }
    BitmapFactory.decodeByteArray(bytes,0,bytes.size,options)
    if(options.outWidth !in 1..8192 || options.outHeight !in 1..8192) return null
    while(maxOf(options.outWidth,options.outHeight)/options.inSampleSize>512) options.inSampleSize*=2
    options.inJustDecodeBounds=false
    return BitmapFactory.decodeByteArray(bytes,0,bytes.size,options)
}

private data class MovieInfo(val summary: String,val poster: String,val trailer: String?)
private suspend fun tmdb(token: String,item: Item): MovieInfo? = withContext(Dispatchers.IO) {
    fun get(route: String,param: String,value: String): JSONObject {
        val url=address("https://api.themoviedb.org/3/"+route).newBuilder().addQueryParameter(param,value)
        val request=Request.Builder()
        if(token.matches(Regex("[a-fA-F0-9]{32}"))) url.addQueryParameter("api_key",token)
        else request.header("Authorization","Bearer $token")
        return http.newCall(request.url(url.build()).build()).execute().use {
            if(!it.isSuccessful) throw ImportError("Check your TMDB credentials.")
            val source=it.body!!.source()
            if(source.request(2000000)) throw ImportError("Metadata response too large.")
            JSONObject(source.readUtf8())
        }
    }
    val path=if(item.kind=="movie") "movie" else "tv"
    val hit=get("search/$path","query",item.show.ifBlank { item.name }).getJSONArray("results")
        .optJSONObject(0) ?: return@withContext null
    val result=get(path+"/"+hit.getInt("id"),"append_to_response","credits,videos")
    val poster=result.optString("poster_path")
    val cast=result.optJSONObject("credits")?.optJSONArray("cast")
    val stars=(0 until minOf(6,cast?.length() ?: 0)).map { cast!!.getJSONObject(it).optString("name") }
    val videos=result.optJSONObject("videos")?.optJSONArray("results")
    val video=(0 until (videos?.length() ?: 0)).map { videos!!.getJSONObject(it) }
        .firstOrNull { it.optString("type")=="Trailer" && it.optString("site")=="YouTube" }
        ?.optString("key")?.takeIf { it.matches(Regex("[a-zA-Z0-9_-]{11}")) }
    val summary=listOf("TMDB · "+result.optDouble("vote_average",0.0).toString().take(4)+"/10",
        result.optString("overview"),stars.joinToString()).filter { it.isNotEmpty() }.joinToString("\n")
    MovieInfo(summary,if(poster.startsWith("/")) "https://image.tmdb.org/t/p/w342$poster" else "",video)
}

@Composable
fun Artwork(catalog: Catalog,item: Item,logo: String) {
    var text by remember { mutableStateOf("") }
    var bitmap by remember { mutableStateOf<Bitmap?>(null) }
    val scope = rememberCoroutineScope()
    val live = item.kind=="live"
    var trailer by remember { mutableStateOf<String?>(null) }
    var revision by remember { mutableIntStateOf(0) }
    val logoKey="logo-${item.source}-${item.name}"
    val picker=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if(uri!=null) try {
            catalog.context.contentResolver.takePersistableUriPermission(uri,Intent.FLAG_GRANT_READ_URI_PERMISSION)
            catalog.settings.edit().putString(logoKey,uri.toString()).apply()
            revision++
        } catch(_: SecurityException) { text="Image access denied" }
    }
    if(live) {
        LaunchedEffect(revision) {
            try {
                val local=catalog.localArtwork(item)
                if(local!=null) bitmap=withContext(Dispatchers.IO) {
                    catalog.context.contentResolver.openInputStream(local)?.source()?.buffer()?.use {
                        if(it.request(3L*1024*1024)) null else decodePicture(it.readByteArray())
                    }
                }
                if(catalog.settings.getBoolean("directory",true))
                    text=station(catalog,item.station,item.name)?.first.orEmpty()
            } catch(e: CancellationException) { throw e }
            catch(_: Exception) { text="Channel artwork unavailable" }
        }
        Action(if(catalog.settings.contains(logoKey)) "Reset logo" else "Choose channel logo") {
            if(catalog.settings.contains(logoKey)) {
                catalog.settings.edit().remove(logoKey).apply()
                bitmap=null
                revision++
            } else try { picker.launch(arrayOf("image/*")) }
            catch(_: android.content.ActivityNotFoundException) { text="No document picker installed" }
        }
    }
    Action(if(live) "Channel information" else "Look up on TMDB") {
        scope.launch {
            try {
                val match = if (live) station(catalog,item.station,item.name) else {
                    val token = catalog.credential()
                    if (token.isBlank()) throw ImportError("Connect TMDB in Settings.")
                    tmdb(token,item)?.let { trailer=it.trailer; it.summary to it.poster }
                }
                text = match?.first ?: "No match found"
                val url = match?.second.orEmpty().ifEmpty { logo }
                if(url.isNotBlank()) bitmap=picture(url)
            } catch (e: CancellationException) { throw e }
            catch (e: ImportError) { text=e.reason }
            catch (_: Exception) { text="Information unavailable" }
        }
    }
    trailer?.let { key ->
        Action("Open trailer on YouTube") {
            try {
                catalog.context.startActivity(Intent(Intent.ACTION_VIEW,android.net.Uri.parse("https://www.youtube.com/watch?v=$key")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch(_: android.content.ActivityNotFoundException) { text="No video app available." }
        }
    }
    Row(horizontalArrangement=Arrangement.spacedBy(12.dp)) {
        bitmap?.let { Image(it.asImageBitmap(),null,Modifier.size(120.dp)) }
        if(text.isNotEmpty()) Text(text,color=ink)
    }
}

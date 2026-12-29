package local.relay.iptv.tv

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
fun Panel(title: String, back: () -> Unit, body: @Composable ColumnScope.(Modifier) -> Unit) {
    val first = remember { FocusRequester() }
    BackHandler(onBack = back)
    LaunchedEffect(Unit) { first.requestFocus() }
    Column(Modifier.fillMaxSize().background(background).verticalScroll(rememberScrollState()).padding(48.dp,26.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(title, color = ink, fontSize = 29.sp, lineHeight = 34.sp,maxLines=2)
        body(Modifier.focusRequester(first))
    }
}

@Composable
fun Providers(catalog: Catalog, back: () -> Unit, add: (Long) -> Unit, browse: (Long) -> Unit) {
    var sources by remember { mutableStateOf<List<Provider>>(emptyList()) }
    var chosen by remember { mutableStateOf<Provider?>(null) }
    var value by remember { mutableStateOf("") }
    var httpAllowed by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    fun run(task: suspend () -> String) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                message = task()
                sources = catalog.sources()
                chosen = sources.find { it.id == chosen?.id }
            } catch (e: CancellationException) { throw e }
            catch (e: ImportError) { message = e.reason }
            catch (_: Exception) { message = "Operation failed. Check the source and network." }
            finally { busy = false }
        }
    }
    LaunchedEffect(Unit) { run { "" } }
    val provider = chosen
    key(provider?.id) {
        if (provider == null) Panel("Playlists",back) { first ->
            Action("Add playlist",first) { add(0) }
            sources.forEach { source ->
                Action(source.name+"   ·   "+source.count+" titles") {
                    chosen = source
                    message = ""
                    value = ""
                    httpAllowed = false
                    confirm = false
                }
            }
            if (message.isNotBlank()) Text(message,color=accent)
        } else Panel(provider.name,{ if (!busy) chosen = null }) { first ->
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Action("Browse",first) { if (!busy) browse(provider.id) }
                if (provider.refreshable) Action("Refresh") { run { catalog.refresh(provider.id); "Playlist updated" } }
                Action("Replace") { if (!busy) add(provider.id) }
                Action(if (confirm) "Confirm removal" else "Remove") {
                    if (confirm) run { catalog.remove(provider.id); catalog.automaticGuide(provider.id,false); "Playlist removed" } else confirm = true
                }
            }
            Text(if (busy) "Updating…" else message.ifBlank { "Leave blank to load the guide supplied by your provider." },color=accent,fontSize=16.sp)
            Entry("XMLTV URL or new playlist name",value) { value = it }
            Row(horizontalArrangement=Arrangement.spacedBy(10.dp)) {
                Action("Load guide") { run { val count = catalog.loadGuide(provider.id,value.trim(),httpAllowed); "$count programmes loaded" } }
                Action(if (httpAllowed) "✓ Allow HTTP" else "Allow HTTP") { httpAllowed = !httpAllowed }
                Action("Rename") {
                    val name = value.trim()
                    if (name.isBlank() || name.contains("://")) message = "Enter a playlist name."
                    else run { catalog.rename(provider.id,name); value = ""; "Playlist renamed" }
                }
            }
            var automatic by remember { mutableStateOf(catalog.settings.getBoolean("guide-${provider.id}",false)) }
            Action(if(automatic) "Automatic guide · Every 12 hours" else "Automatic guide · Off") {
                automatic=!automatic
                catalog.automaticGuide(provider.id,automatic)
            }
            Text("HTTP is unencrypted. Only load trusted guides.",color=ink)
        }
    }
}

@Composable
fun Settings(catalog: Catalog, back: () -> Unit) {
    val prefs = catalog.settings
    val scope = rememberCoroutineScope()
    var message by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf(false) }
    var token by remember { mutableStateOf("") }
    Panel("Settings",back) { first ->
        listOf("resume" to "Resume movies and episodes","next" to "Play next episode",
            "captions" to "Prefer subtitles","stats" to "Playback statistics",
            "history" to "Remember viewing history","directory" to "IPTV-org channel matching","preview" to "Muted channel preview · extra connection").forEachIndexed { i,(key,label) ->
            var enabled by remember { mutableStateOf(prefs.getBoolean(key,key in listOf("resume","history","next","directory"))) }
            Action(label + if (enabled) "   ·   On" else "   ·   Off",if (i==0) first else Modifier) {
                enabled = !enabled
                prefs.edit().putBoolean(key,enabled).apply()
            }
        }
        var minutes by remember { mutableIntStateOf(prefs.getInt("dvr",0)) }
        Action("HLS time-shift · "+if(minutes==0) "Off" else "$minutes minutes") {
            val durations=listOf(0,5,15,30,60,90,120)
            minutes=durations[(durations.indexOf(minutes)+1)%durations.size]
            prefs.edit().putInt("dvr",minutes).apply()
        }
        Action("Change accent color") { changeAccent(catalog) }
        Action(if (confirm) "Confirm clear history" else "Clear history") {
            if (!confirm) confirm = true else scope.launch {
                try { catalog.clearHistory(); message = "Viewing history cleared" }
                catch (_: android.database.sqlite.SQLiteException) { message = "Could not clear history" }
                confirm = false
            }
        }
        Profile(catalog)
        Text("TMDB · Only explicit lookups send a movie or series title. This product uses the TMDB API but is not endorsed or certified by TMDB.",color=ink)
        Entry("TMDB read token or v3 API key",token,masked=true) { token=it }
        Action(if(token.isBlank()) "Disconnect TMDB" else "Save TMDB credentials") {
            val key=token.trim()
            scope.launch {
                try {
                    catalog.saveCredential(key)
                    message=if(key.isBlank()) "TMDB disconnected" else "Saved. Choose a title to look it up."
                    token=""
                } catch(e: CancellationException) { throw e }
                catch(_: Exception) { message="Cannot change TMDB connection" }
            }
        }
        if (message.isNotEmpty()) Text(message,color=accent)
    }
}

@Composable
fun Choices(title: String, labels: List<String>, back: () -> Unit, select: (Int) -> Unit) {
    val focus = remember { FocusRequester() }
    BackHandler(onBack=back)
    Column(Modifier.fillMaxSize().background(background).padding(48.dp,24.dp)) {
        Text(title,color=ink,fontSize=30.sp,modifier=Modifier.padding(bottom=14.dp))
        val state = rememberLazyListState()
        LazyColumn(state=state,verticalArrangement=Arrangement.spacedBy(6.dp)) {
            items(labels.size) { i ->
                Action(labels[i], Modifier.fillMaxWidth().then(if(i==0) Modifier.focusRequester(focus) else Modifier)) { select(i) }
            }
        }
        LaunchedEffect(labels.isEmpty()) { if(labels.isNotEmpty()) focus.requestFocus() }
    }
}

package local.relay.iptv.tv

import android.view.SurfaceView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.Log
import androidx.media3.exoplayer.ExoPlayer
import androidx.tv.material3.Text
import kotlinx.coroutines.CancellationException

@Composable
fun Multiview(catalog: Catalog, tiles: List<Item>, back: () -> Unit) {
    var audible by remember { mutableIntStateOf(0) }
    val focus = remember { FocusRequester() }
    BackHandler(onBack=back)
    LaunchedEffect(Unit) { focus.requestFocus() }
    Column(Modifier.fillMaxSize().background(Color.Black),verticalArrangement=Arrangement.Center) {
        tiles.chunked(2).forEachIndexed { row,pair ->
            Row(Modifier.fillMaxWidth().weight(1f),verticalAlignment=Alignment.CenterVertically) {
                pair.forEachIndexed { column,item ->
                    val index = row*2+column
                    var focused by remember { mutableStateOf(false) }
                    Box(Modifier.weight(1f).aspectRatio(16f/9)
                        .then(if(index==0) Modifier.focusRequester(focus) else Modifier)
                        .onFocusChanged { focused=it.isFocused }.clickable { audible=index }
                        .border(3.dp,if(focused) accent else background).padding(4.dp)) {
                        Tile(catalog,item,index==audible)
                    }
                }
                if(pair.size==1) Spacer(Modifier.weight(1f))
            }
        }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
fun Tile(catalog: Catalog,item: Item,audible: Boolean,preview: Boolean=false) {
    val context = LocalContext.current
    var player by remember { mutableStateOf<ExoPlayer?>(null) }
    var failed by remember { mutableStateOf(false) }
    LifecycleStartEffect(item.id) {
        Log.setLogLevel(Log.LOG_LEVEL_OFF)
        val active = ExoPlayer.Builder(context).build()
        active.volume=if(audible) 1f else 0f
        active.addListener(object: Player.Listener {
            override fun onPlayerError(error: PlaybackException) { failed=true }
        })
        player=active
        onStopOrDispose { player=null; active.release() }
    }
    LaunchedEffect(audible,player) { player?.volume=if(audible) 1f else 0f }
    LaunchedEffect(player) {
        val active = player ?: return@LaunchedEffect
        try {
            failed=false
            active.setMediaSource(media(catalog.channel(item.id)))
            active.prepare()
            active.play()
        } catch(e: CancellationException) { throw e }
        catch(_: Exception) { failed=true }
    }
    player?.let { active ->
        key(active) {
            AndroidView(factory={ SurfaceView(it).apply { keepScreenOn=true; active.setVideoSurfaceView(this) } },
                modifier=Modifier.fillMaxSize())
        }
    }
    val prefix = if(failed) "Unavailable · " else if(audible) "Audio · " else if(preview) "Preview · " else "OK for audio · "
    Text(prefix+item.name,color=ink,modifier=Modifier.background(background).padding(8.dp),maxLines=1)
}

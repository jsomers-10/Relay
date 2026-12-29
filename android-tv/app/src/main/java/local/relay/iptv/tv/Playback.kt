package local.relay.iptv.tv

import android.view.KeyEvent
import android.view.SurfaceView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.media3.common.C
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.text.CueGroup
import androidx.media3.ui.SubtitleView
import androidx.media3.common.AudioAttributes
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.Log
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.SingleSampleMediaSource
import androidx.media3.datasource.DefaultDataSource
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.tv.material3.Text
import kotlinx.coroutines.delay

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
fun media(channel: Channel): androidx.media3.exoplayer.source.MediaSource {
    val client = streamClient(channel)
    val item = MediaItem.Builder().setUri(channel.url.toString()).apply {
        if (channel.hls) setMimeType(MimeTypes.APPLICATION_M3U8)
    }.build()
    return DefaultMediaSourceFactory(OkHttpDataSource.Factory(client)).createMediaSource(item)
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
fun Playback(catalog: Catalog, shelf: Shelf, index: Int, total: Int, tune: (Int) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val prefs = catalog.settings
    val owner = LocalLifecycleOwner.current
    var options by remember { mutableStateOf(false) }
    var ratio by remember { mutableIntStateOf(prefs.getInt("ratio",0)) }
    var stats by remember { mutableStateOf(prefs.getBoolean("stats",false)) }
    val subtitles = remember { SubtitleView(context) }
    var external by remember(index) { mutableStateOf<MediaItem.SubtitleConfiguration?>(null) }
    var subtitleType by remember { mutableStateOf(MimeTypes.TEXT_VTT) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if(uri!=null && uri.scheme=="content") {
            external=MediaItem.SubtitleConfiguration.Builder(uri).setMimeType(subtitleType)
                .setSelectionFlags(C.SELECTION_FLAG_DEFAULT).setLabel("Local subtitles").build()
            options=false
        }
    }
    val focus = remember { FocusRequester() }
    var player by remember { mutableStateOf<ExoPlayer?>(null) }
    var channel by remember(index) { mutableStateOf<Channel?>(null) }
    var error by remember(index) { mutableStateOf<String?>(null) }
    var status by remember { mutableStateOf("") }
    var aspect by remember { mutableFloatStateOf(16f / 9) }
    var attempt by remember(index) { mutableIntStateOf(0) }

    fun record(active: ExoPlayer, ended: Boolean = false) {
        val item = channel ?: return
        if (!prefs.getBoolean("history",true) || active.currentMediaItem == null) return
        val progress = if (item.info.kind=="live" || ended) 0L else active.currentPosition.coerceAtLeast(0)
        owner.lifecycleScope.launch {
            try { catalog.progress(item.id,progress) }
            catch (_: android.database.sqlite.SQLiteException) { status = "Could not save progress" }
        }
    }
    val saveLatest by rememberUpdatedState<(ExoPlayer)->Unit> { record(it,it.playbackState==Player.STATE_ENDED) }
    BackHandler(onBack = close)
    LifecycleStartEffect(Unit) {
        // Media3 exception messages can contain signed URLs.
        Log.setLogLevel(Log.LOG_LEVEL_OFF)
        val active = ExoPlayer.Builder(context).build().apply {
            setAudioAttributes(AudioAttributes.DEFAULT, true)
            trackSelectionParameters = trackSelectionParameters.buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT,!prefs.getBoolean("captions",false)).build()
        }
        player = active
        onStopOrDispose {
            saveLatest(active)
            player = null
            active.release()
        }
    }
    LaunchedEffect(index, attempt, player, external) {
        val active = player ?: return@LaunchedEffect
        active.clearMediaItems()
        error = null
        status = "Connecting…"
        try {
            val row = catalog.list(shelf,index,1).items.single()
            val current = catalog.channel(row.id)
            channel = current
            val file = catalog.download(current.id)
            val base = if (file.exists()) DefaultMediaSourceFactory(context)
                .createMediaSource(MediaItem.fromUri(android.net.Uri.fromFile(file))) else media(current)
            val caption = external
            if (caption == null) active.setMediaSource(base) else {
                val text = SingleSampleMediaSource.Factory(DefaultDataSource.Factory(context))
                    .createMediaSource(caption,C.TIME_UNSET)
                active.trackSelectionParameters = active.trackSelectionParameters.buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_TEXT).setTrackTypeDisabled(C.TRACK_TYPE_TEXT,false).build()
                active.setMediaSource(MergingMediaSource(base,text))
            }
            if (current.info.kind!="live" && attempt==0 && prefs.getBoolean("resume",true)) active.seekTo(current.resume)
            active.prepare()
            active.play()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            error = "Cannot open this channel. Check the playlist."
        }
    }
    DisposableEffect(player, index) {
        val active = player
        val listener = object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) {
                status = when (player.playbackState) {
                    Player.STATE_BUFFERING -> "Buffering…"
                    Player.STATE_ENDED -> "Stream ended · OK to replay"
                    Player.STATE_READY -> if (player.playWhenReady) "" else "Paused · OK to play"
                    else -> "Connecting…"
                }
            }
            override fun onCues(cueGroup: CueGroup) { subtitles.setCues(cueGroup.cues) }
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY && active != null) record(active)
                if (state == Player.STATE_ENDED && active != null) {
                    record(active,true)
                    val item = channel
                    if (item?.info?.kind=="series" && shelf.kind=="series" && shelf.collection.isEmpty() &&
                        index+1<total && prefs.getBoolean("next",true)) {
                        owner.lifecycleScope.launch {
                            val next = try { catalog.list(shelf,index+1,1).items.firstOrNull() }
                            catch (_: android.database.sqlite.SQLiteException) { null }
                            if (next?.show==item.info.show && player===active && active.playbackState==Player.STATE_ENDED) tune(index+1)
                        }
                    }
                }
            }
            override fun onVideoSizeChanged(size: VideoSize) {
                if (size.width > 0 && size.height > 0) aspect = size.width * size.pixelWidthHeightRatio / size.height
            }
            override fun onPlayerError(failure: PlaybackException) {
                error = when (failure.errorCode) {
                    in 2000..2999 -> "Stream unavailable. Check the network or login."
                    in 3000..5999 -> "Unsupported stream or decoder error."
                    else -> "Playback failed."
                }
            }
        }
        active?.addListener(listener)
        onDispose { active?.removeListener(listener) }
    }
    var hint by remember(index, attempt) { mutableStateOf(true) }
    LaunchedEffect(player,channel) {
        val active = player ?: return@LaunchedEffect
        while (channel != null && channel?.info?.kind != "live") {
            delay(15000)
            if (active.isPlaying) record(active)
        }
    }
    LaunchedEffect(index, attempt, options) {
        if (options) return@LaunchedEffect
        focus.requestFocus()
        delay(3500)
        hint = false
    }
    Box(Modifier.fillMaxSize().background(Color.Black).focusRequester(focus).onPreviewKeyEvent {
        val event = it.nativeKeyEvent
        val key = event.keyCode
        if (event.action != KeyEvent.ACTION_DOWN || event.repeatCount != 0) return@onPreviewKeyEvent false
        if (options) return@onPreviewKeyEvent false
        fun switch(next: Int) {
            player?.let { record(it) }
            if (total>1) tune(next)
        }
        when (key) {
            KeyEvent.KEYCODE_DPAD_LEFT,KeyEvent.KEYCODE_DPAD_RIGHT,KeyEvent.KEYCODE_MEDIA_REWIND,KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> {
                val active = player
                if (channel?.info?.kind=="live") options=true
                else if (active != null && active.isCurrentMediaItemSeekable) {
                    val delta = if(key==KeyEvent.KEYCODE_DPAD_LEFT || key==KeyEvent.KEYCODE_MEDIA_REWIND) -10000L else 10000L
                    active.seekTo((active.currentPosition+delta).coerceAtLeast(0))
                }
            }
            KeyEvent.KEYCODE_MENU -> options = true
            KeyEvent.KEYCODE_DPAD_UP -> if (channel?.info?.kind=="live") switch((index+1)%total) else options=true
            KeyEvent.KEYCODE_CHANNEL_UP, KeyEvent.KEYCODE_MEDIA_NEXT -> switch((index + 1) % total)
            KeyEvent.KEYCODE_DPAD_DOWN -> if (channel?.info?.kind=="live") switch((index+total-1)%total) else options=true
            KeyEvent.KEYCODE_CHANNEL_DOWN, KeyEvent.KEYCODE_MEDIA_PREVIOUS -> switch((index + total - 1) % total)
            KeyEvent.KEYCODE_MEDIA_PAUSE -> player?.pause()
            KeyEvent.KEYCODE_MEDIA_PLAY, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_DPAD_CENTER -> {
                val active = player
                if (error != null || active?.playbackState == Player.STATE_ENDED) attempt++
                else if (active != null && active.playWhenReady && key != KeyEvent.KEYCODE_MEDIA_PLAY) active.pause()
                else active?.play()
            }
            KeyEvent.KEYCODE_MEDIA_STOP -> close()
            else -> return@onPreviewKeyEvent false
        }
        true
    }.focusable(), contentAlignment = Alignment.Center) {
        player?.let { active ->
            key(active) {
                AndroidView(factory = { SurfaceView(it).apply {
                    keepScreenOn = true
                    active.setVideoSurfaceView(this)
                } }, modifier = when(ratio) {
                    1 -> Modifier.fillMaxSize()
                    2 -> Modifier.aspectRatio(4f/3)
                    else -> Modifier.aspectRatio(aspect)
                })
                AndroidView(factory={ subtitles },modifier=Modifier.fillMaxSize())
            }
        }
        if (stats) player?.videoFormat?.let { format ->
            Text("${format.width} × ${format.height}   ${format.sampleMimeType}   ${player?.audioFormat?.sampleMimeType.orEmpty()}",
                color=Color.White,modifier=Modifier.align(Alignment.TopEnd).background(Color.Black).padding(10.dp))
        }
        if (hint || error != null || status.isNotEmpty()) {
            Column(Modifier.align(Alignment.BottomStart).fillMaxWidth().background(Color(0xE6111419)).padding(40.dp, 24.dp)) {
                Text("${index + 1}  ${channel?.name.orEmpty()}", color = Color.White, fontSize = 24.sp, maxLines = 1)
                Text(error?.plus("  OK to retry") ?: status.ifEmpty { if(channel?.info?.kind=="live") "↑ ↓  Channel    ← →  Options    OK  Pause" else "← →  Seek 10s    ↑ ↓  Options    OK  Pause" },
                    color = Color(0xFFB6C3D2), fontSize = 16.sp)
            }
        }
    }

    if (options) player?.let { active ->
        val choices = mutableListOf<Pair<String,()->Unit>>()
        choices.add("Return to video" to { options=false })
        if (channel?.info?.kind=="live" && active.isCurrentMediaItemSeekable) {
            choices.add("Rewind 30 seconds" to { active.seekTo((active.currentPosition-30000).coerceAtLeast(0)); options=false })
            choices.add("Go live" to { active.seekToDefaultPosition(); options=false })
        }
        if (android.os.Build.VERSION.SDK_INT>=26 && context.packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            choices.add("Picture in picture" to {
                options=false
                try { (context as? android.app.Activity)?.enterPictureInPictureMode(android.app.PictureInPictureParams.Builder().build()) }
                catch (_: IllegalStateException) { status="Picture in picture unavailable" }
            })
        }
        choices.add("Aspect ratio · "+listOf("Fit","Stretch","4:3")[ratio] to {
            ratio=(ratio+1)%3
            prefs.edit().putInt("ratio",ratio).apply()
        })
        choices.add("Playback statistics" to { stats=!stats; prefs.edit().putBoolean("stats",stats).apply() })
        if(channel?.info?.kind!="live") choices.add("Start over" to { active.seekTo(0); options=false })
        for ((label,mime) in listOf("Open SRT" to MimeTypes.APPLICATION_SUBRIP,"Open WebVTT" to MimeTypes.TEXT_VTT)) {
            choices.add(label to {
                subtitleType=mime
                try { picker.launch(arrayOf("*/*")) }
                catch(_: android.content.ActivityNotFoundException) { options=false; error="No document picker installed." }
            })
        }
        choices.add("Subtitles off" to {
            active.trackSelectionParameters=active.trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_TEXT,true).build()
            subtitles.setCues(emptyList())
            options=false
        })
        active.currentTracks.groups.forEach { group ->
            if(group.type==C.TRACK_TYPE_AUDIO || group.type==C.TRACK_TYPE_TEXT) {
                for(i in 0 until group.length) if(group.isTrackSupported(i)) {
                    val format = group.getTrackFormat(i)
                    val kind = if(group.type==C.TRACK_TYPE_AUDIO) "Audio" else "Subtitles"
                    val name = format.label ?: format.language ?: "Track ${choices.size}"
                    choices.add("$kind · $name" to {
                        active.trackSelectionParameters=active.trackSelectionParameters.buildUpon()
                            .setTrackTypeDisabled(group.type,false)
                            .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup,i)).build()
                        options=false
                    })
                }
            }
        }
        Choices("Playback",choices.map { it.first },{ options=false }) { choices[it].second() }
    }
}

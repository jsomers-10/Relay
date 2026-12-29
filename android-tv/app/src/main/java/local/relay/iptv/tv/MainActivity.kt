package local.relay.iptv.tv

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Button
import androidx.tv.material3.ButtonDefaults
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text

private val sections = listOf(
    "Live TV" to "Connect a playlist to browse live channels.",
    "Movies" to "Connect a playlist to browse movies.",
    "TV shows" to "Connect a playlist to browse TV shows.",
    "Guide" to "Connect a guide to see what’s on now and what’s coming up."
)
private val ink = Color(0xFFF1F5FA)
private val background = Color(0xFF111419)
private val accent = Color(0xFF79BAFF)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { MaterialTheme { Relay() } }
    }
}

@Composable
private fun Relay() {
    var selected by rememberSaveable { mutableIntStateOf(0) }
    var playlists by rememberSaveable { mutableStateOf(false) }
    var inContent by rememberSaveable { mutableStateOf(false) }
    val tabs = remember { sections.map { FocusRequester() } }
    val action = remember { FocusRequester() }

    BackHandler(playlists || inContent || selected != 0) {
        when {
            playlists -> playlists = false
            inContent -> tabs[selected].requestFocus()
            else -> tabs.first().requestFocus()
        }
    }
    LaunchedEffect(playlists) {
        if (playlists || inContent) action.requestFocus() else tabs[selected].requestFocus()
    }

    Box(Modifier.fillMaxSize().background(background)) {
        Image(painterResource(R.drawable.horizon), null, Modifier.fillMaxSize(),
            contentScale = ContentScale.FillBounds)
        Row(
            Modifier.fillMaxWidth().padding(start = 44.dp, end = 52.dp, top = 28.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Image(painterResource(R.drawable.relay), null, Modifier.size(48.dp))
            Text("Relay", color = ink, fontSize = 26.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.weight(1f))
            if (!playlists) sections.forEachIndexed { index, (title, _) ->
                Button(
                    onClick = {
                        selected = index
                        action.requestFocus()
                    },
                    modifier = Modifier.focusRequester(tabs[index])
                        .focusProperties { down = action }
                        .onFocusChanged {
                            if (it.isFocused) {
                                selected = index
                                inContent = false
                            }
                        },
                    colors = ButtonDefaults.colors(
                        containerColor = Color.Transparent,
                        contentColor = if (selected == index) accent else ink,
                        focusedContainerColor = accent,
                        focusedContentColor = background
                    )
                ) { Text(title, fontSize = 16.sp) }
            }
        }
        Column(Modifier.align(Alignment.CenterStart).padding(start = 56.dp)) {
            Text(if (playlists) "Playlists" else sections[selected].first,
                fontSize = 46.sp, lineHeight = 54.sp, color = ink, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(12.dp))
            Text(
                if (playlists) "No playlists saved. Playlist import is unavailable in this build."
                else sections[selected].second,
                modifier = Modifier.width(355.dp),
                fontSize = 18.sp, lineHeight = 26.sp, color = Color(0xFFB6C3D2)
            )
            Spacer(Modifier.height(28.dp))
            Button(
                onClick = { playlists = !playlists },
                modifier = Modifier.focusRequester(action)
                    .focusProperties { if (!playlists) up = tabs[selected] }
                    .onFocusChanged { if (it.isFocused) inContent = true },
                colors = ButtonDefaults.colors(
                    containerColor = Color(0xFF283544), contentColor = ink,
                    focusedContainerColor = accent, focusedContentColor = background
                )
            ) { Text(if (playlists) "Back to ${sections[selected].first}" else "View playlists", fontSize = 16.sp) }
        }
    }
}

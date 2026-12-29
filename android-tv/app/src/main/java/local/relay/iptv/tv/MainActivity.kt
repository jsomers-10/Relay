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
val ink = Color(0xFFF1F5FA)
val background = Color(0xFF111419)
private val colors = listOf(Color(0xFF79BAFF),Color(0xFF80DEC4),Color(0xFFFFCB85),Color(0xFFC6A9FF))
private var tint by mutableIntStateOf(0)
val accent get() = colors[tint]
fun changeAccent(catalog: Catalog) {
    tint = (tint+1)%colors.size
    catalog.settings.edit().putInt("accent",tint).apply()
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { MaterialTheme { Relay() } }
    }
}

@Composable
private fun Relay() {
    var selected by rememberSaveable { mutableIntStateOf(0) }
    val context = androidx.compose.ui.platform.LocalContext.current
    val catalog = remember { Catalog(context.applicationContext) }
    var screen by remember { mutableStateOf("Home") }
    var source by remember { mutableLongStateOf(0) }
    var total by remember { mutableIntStateOf(-1) }
    var failure by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }
    val tabs = remember { sections.map { FocusRequester() } }
    val action = remember { FocusRequester() }
    var inContent by rememberSaveable { mutableStateOf(false) }
    var shelf by remember { mutableStateOf(Shelf()) }
    val kinds = listOf("live","movie","series","guide")
    fun home() { reload++; screen = "Home" }
    fun open(value: Shelf) { shelf = value; screen = "Browse" }
    LaunchedEffect(reload) {
        try { total = catalog.initialize(); tint = catalog.settings.getInt("accent",0) }
        catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (_: Exception) { failure = true }
    }
    if (failure) {
        Panel("Could not open your library",{ ((context as? android.app.Activity)?.finish()) }) {
            Action("Retry",it) { failure = false; reload++ }
        }
        return
    }
    if (total < 0) return
    when (screen) {
        "Import" -> {
            ImportScreen(catalog,source,{ screen = if(total == 0) "Home" else "Playlists" }) {
                selected = 0
                reload++
                open(Shelf(source=it,kind=""))
            }
            return
        }
        "Playlists" -> {
            Providers(catalog,::home,{ source = it; screen = "Import" }) { open(Shelf(source=it,kind="")) }
            return
        }
        "Recordings" -> { Recordings(catalog,::home); return }
        "Settings" -> { Settings(catalog,::home); return }
        "Browse" -> { Browser(catalog,shelf,::home) { screen = "Playlists" }; return }
    }
    BackHandler(inContent || selected != 0) {
        when {
            inContent -> tabs[selected].requestFocus()
            else -> tabs.first().requestFocus()
        }
    }
    LaunchedEffect(Unit) {
        if (inContent) action.requestFocus() else tabs[selected].requestFocus()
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
            sections.forEachIndexed { index, (title, _) ->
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
            Text(sections[selected].first,
                fontSize = 46.sp, lineHeight = 54.sp, color = ink, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(12.dp))
            Text(
                if (total > 0) listOf("Browse channels, groups and favorites.", "Pick a movie or continue watching.", "Browse shows by season and episode.", "Explore now and next on your channels.")[selected]
                else sections[selected].second,
                modifier = Modifier.width(355.dp),
                fontSize = 18.sp, lineHeight = 26.sp, color = Color(0xFFB6C3D2)
            )
            Spacer(Modifier.height(28.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Button(
                onClick = { if (total > 0) open(Shelf(kind=kinds[selected])) else { source = 0; screen = "Import" } },
                modifier = Modifier.focusRequester(action)
                    .focusProperties { up = tabs[selected] }
                    .onFocusChanged { if (it.isFocused) inContent = true },
                colors = ButtonDefaults.colors(
                    containerColor = Color(0xFF283544), contentColor = ink,
                    focusedContainerColor = accent, focusedContentColor = background
                )
            ) { Text(if (total > 0) listOf("Browse channels","Browse movies","Browse shows","View guide")[selected] else "View playlists", fontSize = 16.sp) }
            if (total > 0) {
                Action("Search") { open(Shelf(collection="Search")) }
                Action("My library") { open(Shelf(collection="Favorites")) }
                Action("Playlists") { screen = "Playlists" }
            }
            Action("Settings") { screen = "Settings" }
            Action("Recordings") { screen = "Recordings" }
            }
        }
    }
}

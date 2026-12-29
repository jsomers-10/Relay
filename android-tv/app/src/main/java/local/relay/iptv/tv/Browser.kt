package local.relay.iptv.tv

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

private val collections = listOf("Favorites","Watchlist","Continue","Recent","Downloads","Hidden")
private val titles = mapOf("live" to "Live TV","movie" to "Movies","series" to "TV shows","guide" to "Guide","" to "All titles")

@Composable
fun Browser(catalog: Catalog, initial: Shelf, exit: () -> Unit, playlists: () -> Unit) {
    var shelf by remember { mutableStateOf(initial) }
    var mode by remember { mutableStateOf(if(initial.collection=="Search") "Search" else "List") }
    var position by remember { mutableIntStateOf(0) }
    var page by remember { mutableStateOf<Listing?>(null) }
    val tiles = remember { mutableStateListOf<Item>() }
    var chosen by remember { mutableStateOf<Item?>(null) }
    var failed by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    val offset = position / 50 * 50
    fun select(value: Shelf) {
        shelf = value
        position = 0
        page = null
        revision++
        mode = "List"
    }
    fun back() {
        if (mode != "List") {
            if (mode=="Search" && shelf.query.isEmpty() && initial.collection=="Search") exit()
            else mode = "List"
        } else if (shelf != initial && initial.collection!="Search") select(initial) else exit()
    }
    LaunchedEffect(shelf,offset,revision) {
        failed = false
        page = null
        try {
            val result = catalog.list(shelf,offset)
            if (position >= result.count) position = maxOf(0,result.count-1)
            page = result
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { failed = true }
    }

    when (mode) {
        "Search" -> {
            var query by remember { mutableStateOf(shelf.query) }
            Panel("Search all playlists",::back) { first ->
                Entry("Title, channel, group or programme",query,first) { query = it }
                Action("Search") { if(query.isNotBlank()) select(Shelf(collection="Search",query=query.trim())) }
            }
            return
        }
        "Groups","Organize" -> {
            Groups(catalog,shelf,if(mode=="Organize") chosen else null,::back,::select)
            return
        }
        "Library" -> {
            Choices("My library",collections,::back) { select(Shelf(collection=collections[it])) }
            return
        }
        "Play" -> {
            val total = remember { page?.count ?: 0 }
            if (total > 0) Playback(catalog,shelf,position,total,{ position=it }, {
                mode = "List"
                revision++
            }) else mode = "List"
            return
        }
        "Multiview" -> { Multiview(catalog,tiles,::back); return }
        "Details" -> {
            val item = chosen ?: return
            Details(catalog,item,shelf.collection=="Hidden",{mode="Organize"},tiles,{ mode="Multiview" },::back,{ mode="Play" },
                { select(Shelf(kind="series",source=item.source,show=item.show)) }) { field ->
                scope.launch {
                    try {
                        catalog.toggle(item.id,field)
                        mode = "List"
                        revision++
                    } catch (_: android.database.sqlite.SQLiteException) { mode = "List"; failed = true }
                }
            }
            return
        }
    }
    BackHandler(onBack=::back)
    val result = page
    val heading = shelf.show.ifBlank { shelf.group.ifBlank { shelf.collection.ifBlank { titles[shelf.kind].orEmpty() } } }
    Column(Modifier.fillMaxSize().background(background).padding(42.dp,22.dp),verticalArrangement=Arrangement.spacedBy(10.dp)) {
        Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
            Text(heading,Modifier.weight(1f),color=ink,fontSize=25.sp,maxLines=1)
            if(tiles.size>=2) Action("Watch ${tiles.size}") { mode="Multiview" }
            Action("Search") { mode = "Search" }
            Action("Groups") { mode = "Groups" }
            Action("Library") { mode = "Library" }
            Action("Playlists",click=playlists)
        }
        if (result == null && !failed) Text("Loading…",color=ink)
        else if (failed || result == null || result.items.isEmpty()) {
            val first = remember { FocusRequester() }
            LaunchedEffect(Unit) { first.requestFocus() }
            Text(if (failed) "Unable to open this list." else "No matching titles.",color=ink,fontSize=18.sp)
            Action("Back",Modifier.focusRequester(first),::back)
        } else key(offset,revision) {
            val first = remember { FocusRequester() }
            val index = (position-offset).coerceIn(result.items.indices)
            val state = rememberLazyListState(index)
            Row(horizontalArrangement=Arrangement.spacedBy(10.dp)) {
                if (offset>0) Action("Previous") { position=offset-50 }
                if (offset+50<result.count) Action("Next") { position=offset+50 }
                Text("${offset+1}–${offset+result.items.size} of ${result.count}    ·    OK  Details    ·    Right  Play",
                    color=accent,fontSize=15.sp,modifier=Modifier.padding(vertical=10.dp))
            }
            LazyColumn(state=state,verticalArrangement=Arrangement.spacedBy(5.dp)) {
                items(result.items.size) { i ->
                    val item = result.items[i]
                    val suffix = when {
                        item.kind=="series" -> "${item.show}   S${item.season} E${item.episode}"
                        item.now.isNotEmpty() -> item.now
                        shelf.kind=="guide" -> "No schedule"
                        else -> item.group
                    }
                    val label = listOfNotNull(if(item.favorite) "★" else null,item.name,suffix.takeIf { it.isNotBlank() }).joinToString("    ")
                    Action(label,Modifier.fillMaxWidth().then(if(i==index) Modifier.focusRequester(first) else Modifier)
                        .onFocusChanged { if (it.isFocused) position=offset+i }
                        .onPreviewKeyEvent {
                            if (it.type==KeyEventType.KeyDown && it.key in listOf(Key.DirectionRight,Key.MediaPlay)) {
                                position=offset+i
                                mode="Play"
                                true
                            } else false
                        }) {
                        chosen=item
                        position=offset+i
                        mode="Details"
                    }
                }
            }
            LaunchedEffect(Unit) { first.requestFocus() }
        }
    }
}

@Composable
private fun Details(catalog: Catalog,item: Item,hidden: Boolean,organize: ()->Unit,tiles: MutableList<Item>,watch: () -> Unit,back: () -> Unit,play: () -> Unit,episodes: () -> Unit,toggle: (String)->Unit) {
    var schedule by remember { mutableStateOf(emptyList<Programme>()) }
    var channel by remember { mutableStateOf<Channel?>(null) }
    var description by remember { mutableStateOf("") }
    LaunchedEffect(item.id) {
        try {
            val info = catalog.channel(item.id).also { channel=it }.info
            description = info.description
            if(item.kind=="live") schedule = catalog.schedule(item)
        } catch(e: CancellationException) { throw e }
        catch(_: Exception) { description = "Unable to load details." }
    }
    val time = remember { DateFormat.getDateTimeInstance(DateFormat.SHORT,DateFormat.SHORT) }
    Panel(item.name,back) { first ->
        if (item.group.isNotEmpty() || item.show.isNotEmpty()) Text(listOf(item.group,item.show).filter { it.isNotEmpty() }.joinToString("   ·   "),color=accent)
        Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
            Action(if(item.resume>0 && catalog.settings.getBoolean("resume",true)) "Resume" else "Play",first,play)
            Action(if(item.favorite) "Unfavorite" else "Favorite") { toggle("fav") }
            Action(if(item.saved) "Remove from watchlist" else "Watchlist") { toggle("saved") }
            if(item.kind=="series") Action("Episodes",click=episodes)
            Action(if(hidden) "Unhide" else "Hide") { toggle("hidden") }
        }
        if(item.kind=="live") {
            if (catalog.settings.getBoolean("preview",false)) {
                Box(Modifier.width(288.dp).aspectRatio(16f/9)) { Tile(catalog,item,false,preview=true) }
            }
            if(channel?.transport.isNullOrEmpty()) RecordActions(catalog,item)
            val pinned = tiles.any { it.id==item.id }
            Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                if (pinned || tiles.size<4) Action(if(pinned) "Remove from multiview" else "Add to multiview") {
                    if(pinned) tiles.removeAll { it.id==item.id } else tiles.add(item)
                    back()
                }
                if(tiles.size>=2) Action("Watch ${tiles.size} streams",click=watch)
            }
            if(tiles.isNotEmpty()) Text("Each tile uses one connection. Check your provider’s limit.",color=accent)
        }
        Action("Manage groups",click=organize)
        if(description.isNotBlank()) Text(description,color=ink,fontSize=17.sp,lineHeight=23.sp)
        val transport=channel?.transport.orEmpty()
        if (transport.isNotEmpty() && transport.substringBefore(':').lowercase() !in setOf("rtsp","udp")) {
            var consent by remember { mutableStateOf(false) }
            Action(if(consent) "Share stream URL with chosen player" else "Use external TV player") {
                if(!consent) consent=true else try {
                    val intent=android.content.Intent(android.content.Intent.ACTION_VIEW)
                        .setDataAndType(android.net.Uri.parse(transport),"video/*")
                    catalog.context.startActivity(android.content.Intent.createChooser(intent,"Choose a trusted player")
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch(_: android.content.ActivityNotFoundException) { description="No compatible player installed." }
            }
        }
        channel?.let { Download(catalog,item,it); Artwork(catalog,item,it.info.logo) }
        if(item.kind=="live" && schedule.isEmpty()) Text("No schedule. Load XMLTV under Playlists.",color=ink)
        schedule.forEach { program ->
            var expanded by remember(program) { mutableStateOf(false) }
            Action(time.format(Date(program.start))+"    "+program.title,Modifier.fillMaxWidth()) { expanded = !expanded }
            if(expanded) {
                Text(program.summary.ifBlank { "No description available." },color=ink)
                RecordActions(catalog,item,program)
                if(program.start>System.currentTimeMillis()) Remind(catalog.context,item,program)
            }
        }
    }
}

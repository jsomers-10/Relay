package local.relay.iptv.tv

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Button
import androidx.tv.material3.ButtonDefaults
import androidx.tv.material3.Text
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
private fun Action(label: String, modifier: Modifier = Modifier, click: () -> Unit) {
    Button(onClick = click, modifier = modifier, colors = ButtonDefaults.colors(
        containerColor = Color(0xFF212B37), contentColor = ink,
        focusedContainerColor = accent, focusedContentColor = background
    ), scale = ButtonDefaults.scale(focusedScale = 1f)) {
        Text(label, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun Entry(label: String, value: String, modifier: Modifier = Modifier, masked: Boolean = false, change: (String) -> Unit) {
    var focused by remember { mutableStateOf(false) }
    val manager = LocalFocusManager.current
    BasicTextField(value, change,
        modifier.fillMaxWidth().onFocusChanged { focused = it.isFocused }
            .onPreviewKeyEvent {
                if (it.type != KeyEventType.KeyDown) false
                else when (it.key) {
                    Key.DirectionDown -> manager.moveFocus(FocusDirection.Down)
                    Key.DirectionUp -> manager.moveFocus(FocusDirection.Up)
                    else -> false
                }
            }
            .semantics { contentDescription = label }
            .background(Color(0xFF1B2027)).border(2.dp, if (focused) accent else Color.Transparent)
            .padding(14.dp),
        singleLine = true, textStyle = TextStyle(color = ink, fontSize = 17.sp),
        cursorBrush = SolidColor(accent),
        keyboardActions = KeyboardActions(onNext = { manager.moveFocus(FocusDirection.Down) }),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next, keyboardType = if (masked) KeyboardType.Password else KeyboardType.Uri),
        visualTransformation = if (masked) PasswordVisualTransformation() else VisualTransformation.None,
        decorationBox = { edit ->
            Box(Modifier.fillMaxWidth()) {
                if (value.isEmpty()) Text(label, color = Color(0xFFB6C3D2), fontSize = 17.sp)
                edit()
            }
        })
}

@Composable
fun ImportScreen(catalog: Catalog, total: Int, back: () -> Unit, imported: (Int) -> Unit) {
    var type by remember { mutableStateOf(Source.Playlist) }
    var url by remember { mutableStateOf("") }
    var user by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var allowHttp by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val first = remember { FocusRequester() }
    val field = remember { FocusRequester() }
    val submit = remember { FocusRequester() }
    BackHandler(onBack = back)
    LaunchedEffect(Unit) { first.requestFocus() }

    Column(Modifier.fillMaxSize().background(background).verticalScroll(rememberScrollState())
        .padding(56.dp, 32.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(if (total == 0) "Add playlist" else "Replace current playlist", color = ink, fontSize = 32.sp)
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Source.entries.forEach { source ->
                Action(if (type == source) "✓  " + source.label else source.label,
                    (if (source == Source.Playlist) Modifier.focusRequester(first) else Modifier)
                        .focusProperties { if (!busy) down = field }) {
                    if (!busy) {
                        type = source
                        message = ""
                        field.requestFocus()
                    }
                }
            }
        }
        if (busy) {
            Text("Loading channels…   Back to cancel", color = accent, fontSize = 18.sp)
        } else {
            Entry(when (type) {
                Source.Xtream -> "Server address"
                Source.Direct -> "Stream URL"
                Source.Playlist -> "Playlist URL"
            }, url, modifier = Modifier.focusRequester(field).focusProperties {
                if (type != Source.Xtream) down = submit
            }) { url = it }
            if (type == Source.Xtream) {
                Entry("Username", user) { user = it }
                Entry("Password", password, Modifier.focusProperties { down = submit }, masked = true) { password = it }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                Action(if (total > 0) "Replace playlist" else "Import", Modifier.focusRequester(submit)) {
                    first.requestFocus()
                    busy = true
                    scope.launch {
                        try {
                            val link = if (type == Source.Xtream) xtream(url.trim(), user, password) else address(url)
                            imported(catalog.replace(type, link, allowHttp))
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: ImportError) {
                            message = e.reason
                        } catch (_: Exception) {
                            message = "Import failed. Check the address, format and connection."
                        } finally {
                            busy = false
                        }
                    }
                }
                Action(if (allowHttp) "✓  Allow HTTP" else "Allow HTTP") { allowHttp = !allowHttp }
                Action("Cancel", click = back)
            }
            Text(message.ifEmpty {
                if (allowHttp) "HTTP exposes login details and streams on the network."
                else "HTTPS only. Use a trusted source you have permission to watch."
            }, color = if (message.isEmpty()) ink else Color(0xFFFFBB99), fontSize = 16.sp)
        }
    }
}

@Composable
fun Channels(catalog: Catalog, position: Int, total: Int, back: () -> Unit, replace: () -> Unit, play: (Int) -> Unit) {
    val pageSize = 50
    var start by remember { mutableIntStateOf(position / pageSize * pageSize) }
    BackHandler(onBack = back)
    Column(Modifier.fillMaxSize().background(background).padding(48.dp, 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Live TV", Modifier.weight(1f), color = ink, fontSize = 30.sp)
            if (start > 0) Action("Previous 50") { start -= pageSize }
            if (start + pageSize < total) Action("Next 50") { start += pageSize }
            Action("Playlists", click = replace)
        }
        key(start) {
            var rows by remember { mutableStateOf<List<Channel>?>(null) }
            LaunchedEffect(Unit) {
                rows = try { catalog.page(start, pageSize) }
                catch (e: CancellationException) { throw e }
                catch (_: Exception) { emptyList() }
            }
            val items = rows
            if (items == null) Text("Loading channels…", color = ink)
            else if (items.isEmpty()) Text("Cannot read channels. Import your playlist again.", color = ink)
            else {
                val offset = if (position in start until start + items.size) position - start else 0
                val focus = remember { FocusRequester() }
                val list = rememberLazyListState(offset)
                LaunchedEffect(items) {
                    list.scrollToItem(offset)
                    focus.requestFocus()
                }
                LazyColumn(state = list, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    items(items.size) { i ->
                        val channel = items[i]
                        val group = if (channel.group.isEmpty()) "" else "   ·   " + channel.group
                        Action("${start + i + 1}     ${channel.name}$group",
                            Modifier.fillMaxWidth().then(if (i == offset) Modifier.focusRequester(focus) else Modifier)) {
                            play(start + i)
                        }
                    }
                }
            }
        }
    }
}

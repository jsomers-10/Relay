package local.relay.iptv.tv

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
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
fun Action(label: String, modifier: Modifier = Modifier, click: () -> Unit) {
    Button(onClick = click, modifier = modifier, colors = ButtonDefaults.colors(
        containerColor = Color(0xFF212B37), contentColor = ink,
        focusedContainerColor = accent, focusedContentColor = background
    ), scale = ButtonDefaults.scale(focusedScale = 1f)) {
        Text(label, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
fun Entry(label: String, value: String, modifier: Modifier = Modifier, masked: Boolean = false, change: (String) -> Unit) {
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
fun ImportScreen(catalog: Catalog, sourceId: Long, back: () -> Unit, imported: (Long) -> Unit) {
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
    val picker = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            busy = true
            scope.launch {
                try {
                    catalog.context.contentResolver.takePersistableUriPermission(uri,android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    imported(catalog.import(Source.Playlist,uri.toString(),allowHttp,sourceId))
                } catch (e: CancellationException) { throw e }
                catch (e: ImportError) { message = e.reason }
                catch (_: Exception) { message = "Cannot open this document. Try a playlist URL." }
                finally { busy = false }
            }
        }
    }
    BackHandler(onBack = back)
    LaunchedEffect(Unit) { first.requestFocus() }

    Column(Modifier.fillMaxSize().background(background).verticalScroll(rememberScrollState())
        .padding(56.dp, 32.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(if (sourceId == 0L) "Add playlist" else "Replace current playlist", color = ink, fontSize = 32.sp)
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
                Action(if (sourceId > 0L) "Replace playlist" else "Import", Modifier.focusRequester(submit)) {
                    first.requestFocus()
                    busy = true
                    scope.launch {
                        try {
                            val link = if (type == Source.Xtream) xtream(url.trim(), user, password).toString() else url.trim().removePrefix("vlc://")
                            imported(catalog.import(type, link, allowHttp, sourceId))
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
                Action(if (allowHttp) "✓  Allow insecure streams" else "Allow insecure streams") { allowHttp = !allowHttp }
                Action("Cancel", click = back)
            }
            if (type == Source.Playlist) Action("Open local M3U or XSPF") {
                try { picker.launch(arrayOf("*/*")) }
                catch (_: android.content.ActivityNotFoundException) { message = "No TV document picker available. Use a playlist URL." }
            }
            Text(message.ifEmpty {
                if (allowHttp) "HTTP exposes login details and streams on the network."
                else "HTTPS only. Use a trusted source you have permission to watch."
            }, color = if (message.isEmpty()) ink else Color(0xFFFFBB99), fontSize = 16.sp)
        }
    }
}

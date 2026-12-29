package org.markdownshelf.reader

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.text.format.DateUtils
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    private val library: Library by viewModels()
    private var offered by mutableStateOf<Result<ShelfPairing>?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) accept(intent)
        setContent {
            ShelfTheme {
                BackHandler(library.screens.size > 1, library::back)
                when (val screen = library.screens.last()) {
                    Screen.Home -> HomeScreen(library)
                    is Screen.Folder -> FolderScreen(library, screen)
                    // A linked document needs a new AndroidView, not the WebView
                    // that was just destroyed along with the preceding page.
                    is Screen.Document -> key(screen.source) { ReaderScreen(library, screen.source) }
                    Screen.Credits -> CreditsScreen(library)
                }
                offered?.let { offer -> key(offer) { OfferedPairing(library, offer) { offered = null } } }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        library.startWatching()
    }

    override fun onStop() {
        library.stopWatching()
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        accept(intent)
    }

    private fun accept(intent: Intent) {
        if (intent.action == Intent.ACTION_VIEW) offered = runCatching { ShelfPairing.parse(intent.dataString.orEmpty()) }
    }
}

@Composable
private fun ShelfTheme(content: @Composable () -> Unit) {
    val colors = if (isSystemInDarkTheme()) darkColorScheme(
        primary = Color(0xFF7CC4D8), onPrimary = Color(0xFF00363F), background = Color(0xFF14181B), surface = Color(0xFF14181B),
    ) else lightColorScheme(
        primary = Color(0xFF14647C), onPrimary = Color.White, background = Color.White, surface = Color.White,
    )
    MaterialTheme(colors, content = content)
}

/** A code opened from a link is only accepted after the person agrees to it. */
@Composable
private fun OfferedPairing(library: Library, offer: Result<ShelfPairing>, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf(offer.exceptionOrNull()?.shelfMessage) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(if (problem != null) "Couldn’t pair" else "Pair with ${offer.getOrNull()?.name}?") },
        text = { Text(problem ?: if (busy) "Connecting to your Mac…" else "Only pair with a Mac you trust.") },
        confirmButton = {
            if (problem != null) TextButton(close) { Text("OK") }
            else TextButton(enabled = !busy, onClick = {
                busy = true
                scope.launch { problem = attempt { library.pair(offer.getOrThrow()) } ?: return@launch close() }
            }) { Text("Pair") }
        },
        dismissButton = { if (problem == null) TextButton(close) { Text("Cancel") } },
    )
}

/** Runs the work and returns a message if it failed. */
suspend fun attempt(work: suspend () -> Unit): String? = try {
    work()
    null
} catch (error: CancellationException) {
    throw error
} catch (error: Exception) {
    error.shelfMessage
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShelfScaffold(title: String, back: (() -> Unit)?, actions: @Composable () -> Unit = {}, content: @Composable (Modifier) -> Unit) {
    Scaffold(topBar = {
        TopAppBar(
            title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { back?.let { IconButton(it) { Icon(painterResource(R.drawable.ic_back), "Back") } } },
            actions = { actions() },
        )
    }) { padding -> content(Modifier.fillMaxSize().padding(padding)) }
}

private const val PRIVACY_POLICY = "https://github.com/tobyglenn/markdown-shelf/blob/main/PRIVACY.md"

private fun Context.openWeb(address: String) {
    try { startActivity(Intent(Intent.ACTION_VIEW, address.toUri())) } catch (_: ActivityNotFoundException) {}
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HomeScreen(library: Library) {
    val context = LocalContext.current
    var adding by remember { mutableStateOf(false) }
    var dialog by rememberSaveable { mutableStateOf("") }
    var search by rememberSaveable { mutableStateOf("") }
    val empty = library.macs.isEmpty() && library.github.isEmpty()
    fun matches(vararg text: String?) = text.any { it?.contains(search.trim(), ignoreCase = true) == true }

    ShelfScaffold("Markdown Shelf", back = null, actions = {
        Box {
            IconButton({ adding = true }) { Icon(painterResource(R.drawable.ic_add), "Add") }
            DropdownMenu(adding, { adding = false }) {
                DropdownMenuItem({ Text("Pair a Mac") }, { adding = false; dialog = "pair" })
                DropdownMenuItem({ Text("Open from GitHub") }, { adding = false; dialog = "github" })
                DropdownMenuItem({ Text("Credits") }, { adding = false; library.screens += Screen.Credits })
                DropdownMenuItem({ Text("Privacy Policy") }, { adding = false; context.openWeb(PRIVACY_POLICY) })
            }
        }
    }) { modifier ->
        if (empty) {
            Message("Your Mac’s Markdown, here", "On your Mac, choose File > Read on Your Phone, then scan the code.", modifier) {
                Button({ dialog = "pair" }) { Text("Pair a Mac") }
                TextButton({ dialog = "github" }) { Text("Open from GitHub") }
            }
        } else PullToRefreshBox(library.macs.any { it.state == MacState.Loading }, library::refreshAll, modifier) {
            LazyColumn(Modifier.fillMaxSize()) {
                item {
                    OutlinedTextField(
                        search, { search = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                        placeholder = { Text("Find a file") }, singleLine = true,
                        trailingIcon = { if (search.isNotEmpty()) IconButton({ search = "" }) { Icon(painterResource(R.drawable.ic_close), "Clear") } },
                    )
                }
                for (mac in library.macs) {
                    val server = mac.pairing.sid
                    item(key = server) { MacHeader(library, mac) }
                    val files = mac.recents.filter { matches(it.name, it.folder) }
                    fileRows(server, files, library)
                    if (mac.recents.isEmpty() && mac.state == MacState.Online) item { Note("Files you open on this Mac appear here.") }
                    val folders = mac.folders.filter { matches(it.name) }
                    if (folders.isNotEmpty()) item { Header("Project folders") }
                    fileRows(server, folders, library)
                }
                val saved = library.github.filter { matches(it.path, it.repo) }
                if (saved.isNotEmpty()) item { Header("GitHub") }
                items(saved) { location ->
                    val source = Source.GitHub(location)
                    Row1(source.name, "${location.owner}/${location.repo}", R.drawable.ic_document, trailing = {
                        IconButton({ library.forget(location) }) { Icon(painterResource(R.drawable.ic_close), "Remove ${source.name}") }
                    }) { library.screens += Screen.Document(source) }
                }
            }
        }
    }
    when (dialog) {
        "pair" -> PairDialog(library) { dialog = "" }
        "github" -> GitHubDialog(library) { dialog = "" }
    }
}

private fun LazyListScope.fileRows(server: String, files: List<ShelfItem>, library: Library) = items(files, key = { "$server/${it.isFolder}/${it.id}" }) { item ->
    val age = item.modified?.let { DateUtils.getRelativeTimeSpanString(it).toString() }
    val detail = if (item.isFolder) null else listOfNotNull(item.folder, age).joinToString(" · ")
    Row1(item.name, detail, if (item.isFolder) R.drawable.ic_folder else R.drawable.ic_document) {
        library.screens += if (item.isFolder) Screen.Folder(server, item) else Screen.Document(Source.Mac(server, item.id, item.name))
    }
}

@Composable
private fun Row1(name: String, detail: String?, icon: Int, trailing: @Composable (() -> Unit)? = null, open: () -> Unit) = ListItem(
    headlineContent = { Text(name, maxLines = 2, overflow = TextOverflow.Ellipsis) },
    supportingContent = detail?.ifEmpty { null }?.let { { Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis) } },
    leadingContent = { Icon(painterResource(icon), null, tint = MaterialTheme.colorScheme.primary) },
    trailingContent = trailing,
    modifier = Modifier.clickable(onClick = open),
)

@Composable
private fun Header(text: String, modifier: Modifier = Modifier) = Text(
    text, modifier.padding(start = 16.dp, top = 20.dp, bottom = 4.dp).semantics { heading() },
    style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
)

@Composable
private fun Note(text: String) =
    Text(text, Modifier.padding(horizontal = 16.dp, vertical = 8.dp), MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)

@Composable
private fun MacHeader(library: Library, mac: PairedMac) {
    var menu by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val name = mac.pairing.name
    Row(verticalAlignment = Alignment.CenterVertically) {
        Header(name, Modifier.weight(1f))
        Box {
            IconButton({ menu = true }) { Icon(painterResource(R.drawable.ic_more), "Options for $name") }
            DropdownMenu(menu, { menu = false }) { DropdownMenuItem({ Text("Forget This Mac") }, { menu = false; confirming = true }) }
        }
    }
    if (mac.state == MacState.Offline) {
        Note("Showing saved copies. Open the app on this Mac and join the same network.")
    }
    if (confirming) AlertDialog(
        onDismissRequest = { confirming = false },
        title = { Text("Forget $name?") },
        text = { Text("Its saved copies are deleted from this phone. Files on the Mac aren’t affected.") },
        confirmButton = {
            TextButton({
                confirming = false
                try { library.forget(mac.pairing.sid) } catch (error: StorageException) { problem = error.shelfMessage }
            }) { Text("Forget This Mac") }
        },
        dismissButton = { TextButton({ confirming = false }) { Text("Cancel") } },
    )
    problem?.let {
        AlertDialog({ problem = null }, confirmButton = { TextButton({ problem = null }) { Text("OK") } }, text = { Text(it) })
    }
}

@Composable
fun Message(title: String, detail: String, modifier: Modifier = Modifier, actions: @Composable () -> Unit) = Column(
    modifier.verticalScroll(rememberScrollState()).padding(32.dp), Arrangement.spacedBy(12.dp, Alignment.CenterVertically), Alignment.CenterHorizontally,
) {
    Text(title, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
    Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
    actions()
}

@Composable
private fun FolderScreen(library: Library, screen: Screen.Folder) {
    var folder by remember(screen) { mutableStateOf<LoadedFolder?>(null) }
    var problem by remember(screen) { mutableStateOf<String?>(null) }
    var attempts by remember(screen) { mutableIntStateOf(0) }
    LaunchedEffect(screen, attempts, library.checks) {
        problem = null
        problem = attempt { folder = library.contents(screen.server, screen.item.id) }
    }
    ShelfScaffold(screen.item.name, back = library::back) { modifier ->
        val found = folder
        when {
            problem != null -> Message("Couldn’t open this folder", problem.orEmpty(), modifier) { Button({ attempts++ }) { Text("Try Again") } }
            found == null -> Box(modifier, Alignment.Center) { CircularProgressIndicator() }
            found.items.isEmpty() -> Message("No Markdown files", "This folder has nothing to read.", modifier) {}
            else -> LazyColumn(modifier) {
                if (found.isSavedCopy) item { Note("Showing the saved folder. Only files saved on this phone are available offline.") }
                fileRows(screen.server, found.items, library)
            }
        }
    }
}

@Composable
private fun PairDialog(library: Library, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    // Never put a pairing secret into an Activity saved-state bundle.
    var code by remember { mutableStateOf("") }
    var problem by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    fun pair(text: String) {
        if (busy) return
        busy = true
        problem = null
        scope.launch {
            problem = attempt { library.pair(ShelfPairing.parse(text)) }
            busy = false
            if (problem == null) close()
        }
    }
    val scanner = rememberLauncherForActivityResult(ScanContract()) { result -> result.contents?.let(::pair) }
    AlertDialog(
        onDismissRequest = close,
        title = { Text("Pair a Mac") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("On your Mac, choose File > Read on Your Phone.")
                Button({
                    scanner.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setOrientationLocked(false)
                        .setBeepEnabled(false).setPrompt("Point the camera at the code on your Mac"))
                }, Modifier.fillMaxWidth(), enabled = !busy) { Text("Scan the Code") }
                OutlinedTextField(
                    code, { code = it; problem = null }, Modifier.fillMaxWidth(), label = { Text("Or paste the code") }, singleLine = true, isError = problem != null,
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { pair(code) }),
                )
                if (busy) Text("Connecting to your Mac…")
                problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { TextButton({ pair(code) }, enabled = code.isNotBlank() && !busy) { Text("Pair") } },
        dismissButton = { TextButton(close) { Text("Cancel") } },
    )
}

@Composable
private fun GitHubDialog(library: Library, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var address by rememberSaveable { mutableStateOf("") }
    var location by remember { mutableStateOf<GitHubLocation?>(null) }
    var files by remember { mutableStateOf(emptyList<String>()) }
    var problem by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    fun open(file: GitHubLocation) {
        close()
        library.screens += Screen.Document(Source.GitHub(file))
    }
    fun find() {
        if (busy) return
        files = emptyList()
        problem = null
        val parsed = GitHubLocation.parse(address) ?: run { problem = "That isn’t a GitHub file or repository address."; return }
        if (parsed.isFile) return open(parsed)
        location = parsed
        busy = true
        scope.launch {
            problem = attempt { files = withContext(Dispatchers.IO) { GitHubClient.markdownFiles(parsed) } }
                ?: if (files.isEmpty()) "There are no Markdown files there." else null
            busy = false
        }
    }
    AlertDialog(
        onDismissRequest = close,
        title = { Text("Open from GitHub") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    address, { address = it; files = emptyList(); problem = null }, Modifier.fillMaxWidth(), label = { Text("owner/repo or address") },
                    enabled = !busy, singleLine = true, isError = problem != null,
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { find() }),
                )
                when {
                    problem != null -> Text(problem.orEmpty(), color = MaterialTheme.colorScheme.error)
                    busy -> CircularProgressIndicator(Modifier.size(24.dp))
                    files.isEmpty() -> Text("Works with public files, folders and repositories.")
                }
                LazyColumn(Modifier.heightIn(max = 320.dp)) {
                    items(files) { file ->
                        Text(file, Modifier.fillMaxWidth().clickable { location?.let { open(it.file(file)) } }.padding(vertical = 12.dp))
                    }
                }
            }
        },
        confirmButton = { TextButton(::find, enabled = address.isNotBlank() && !busy) { Text("Find") } },
        dismissButton = { TextButton(close) { Text("Cancel") } },
    )
}

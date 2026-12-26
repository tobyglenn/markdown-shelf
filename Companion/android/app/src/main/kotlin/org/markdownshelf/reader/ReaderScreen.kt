package org.markdownshelf.reader

import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.print.PrintManager
import android.util.Base64
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.FileProvider
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import kotlin.coroutines.resume
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

@Composable
fun ReaderScreen(library: Library, source: Source) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var document by remember(source) { mutableStateOf<LoadedDocument?>(null) }
    var problem by remember(source) { mutableStateOf<String?>(null) }
    var notice by remember(source) { mutableStateOf<String?>(null) }
    var attempts by remember(source) { mutableStateOf(0) }
    var sharing by remember { mutableStateOf(false) }
    var sizing by remember { mutableStateOf(false) }
    val page = remember(source) {
        ReaderPage(context, image = { library.image(it, source) }, openWeb = { url ->
            try { context.startActivity(Intent(Intent.ACTION_VIEW, url)) } catch (_: ActivityNotFoundException) { notice = "No app on this phone opens that link." }
        }, openDocument = { path ->
            scope.launch { notice = attempt { library.screens += Screen.Document(library.linked(path, source)) } }
        })
    }
    DisposableEffect(page) { onDispose { page.view.destroy() } }
    LaunchedEffect(page, attempts, library.stamp(source)) {
        val updating = document != null
        problem = null
        val failure = attempt {
            if (document == null) library.saved(source)?.let { page.show(it.text, library.scale); document = it }
            val loaded = library.load(source)
            if (loaded.text != document?.text) page.show(loaded.text, library.scale, stay = document != null)
            document = loaded
        }
        if (failure != null && !updating) { // Otherwise keep showing what is already on screen.
            problem = failure
            document = null
        }
    }
    LaunchedEffect(page, library.scale) { page.setScale(library.scale) }

    val baseName = source.name.substringBeforeLast('.')
    fun share(action: suspend () -> Unit) {
        sharing = false
        scope.launch { notice = attempt(action) }
    }
    ShelfScaffold(source.name, back = { library.screens.removeAt(library.screens.lastIndex) }, actions = {
        Box {
            IconButton({ sizing = true }) { Icon(painterResource(R.drawable.ic_text_size), "Text size") }
            DropdownMenu(sizing, { sizing = false }) {
                DropdownMenuItem({ Text("Larger") }, { library.scale += 0.1f }, enabled = library.scale < 2f)
                DropdownMenuItem({ Text("Smaller") }, { library.scale -= 0.1f }, enabled = library.scale > 0.7f)
                DropdownMenuItem({ Text("Reset") }, { library.scale = 1f }, enabled = library.scale != 1f)
            }
        }
        Box {
            IconButton({ sharing = true }, enabled = document != null) { Icon(painterResource(R.drawable.ic_share), "Share") }
            DropdownMenu(sharing, { sharing = false }) {
                DropdownMenuItem({ Text("Print or save as PDF") }, { share { page.print(context, baseName) } })
                DropdownMenuItem({ Text("Share web page") }, { share { context.shareFile("$baseName.html", "text/html", page.html(baseName).toByteArray()) } })
                DropdownMenuItem({ Text("Share Markdown") }, { share { context.shareFile("$baseName.md", "text/markdown", document?.text.orEmpty().toByteArray()) } })
            }
        }
    }) { modifier ->
        if (problem != null) Message("Couldn’t open this file", problem.orEmpty(), modifier) { Button({ attempts++ }) { Text("Try Again") } }
        else Column(modifier) {
            if (document?.isSavedCopy == true) {
                Text("Showing the copy saved on this phone", Modifier.fillMaxWidth().padding(16.dp, 6.dp),
                    MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            }
            Box(Modifier.fillMaxSize(), Alignment.Center) {
                AndroidView({ page.view }, Modifier.fillMaxSize().alpha(if (document == null) 0f else 1f))
                if (document == null) CircularProgressIndicator()
            }
        }
    }
    notice?.let {
        AlertDialog({ notice = null }, confirmButton = { TextButton({ notice = null }) { Text("OK") } }, text = { Text(it) })
    }
}

/** The projects this app is built on, and their licenses. */
@Composable
fun CreditsScreen(library: Library) {
    val context = LocalContext.current
    val page = remember {
        ReaderPage(context, image = { throw IOException() }, openWeb = { url ->
            try { context.startActivity(Intent(Intent.ACTION_VIEW, url)) } catch (_: ActivityNotFoundException) {}
        }, openDocument = {})
    }
    DisposableEffect(page) { onDispose { page.view.destroy() } }
    LaunchedEffect(page) {
        page.show(listOf("credits.md", "vendor/LICENSES.md").joinToString("\n") { path -> context.assets.open(path).use { String(it.readBytes()) } }, library.scale)
    }
    ShelfScaffold("Credits", back = { library.screens.removeAt(library.screens.lastIndex) }) { modifier ->
        AndroidView({ page.view }, modifier)
    }
}

private suspend fun Context.shareFile(name: String, type: String, data: ByteArray) {
    val file = withContext(Dispatchers.IO) {
        val folder = File(cacheDir, "shared").apply { deleteRecursively(); mkdirs() }
        File(folder, name.replace("/", "-")).apply { writeBytes(data) }
    }
    val uri = FileProvider.getUriForFile(this, "$packageName.share", file)
    startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null))
}

/** The web view that draws a document. It loads only the bundled page, the document's own images and pictures from the web. */
@SuppressLint("SetJavaScriptEnabled")
class ReaderPage(
    private val context: Context,
    private val image: suspend (String) -> Picture,
    private val openWeb: (Uri) -> Unit,
    private val openDocument: (String) -> Unit,
) : WebViewClient() {
    private val loaded = CompletableDeferred<Unit>()

    val view = WebView(context).apply {
        settings.javaScriptEnabled = true
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.textZoom = 100
        setBackgroundColor(0)
        webViewClient = this@ReaderPage
        loadUrl(START)
    }

    suspend fun show(text: String, scale: Float, stay: Boolean = false) {
        loaded.await()
        val options = JSONObject().put("assets", ASSETS).put("links", LINKS).put("scale", scale.toDouble()).put("stay", stay)
        evaluate("showMarkdown(${JSONObject.quote(text)}, $options)")
    }

    fun setScale(scale: Float) {
        if (loaded.isCompleted) view.evaluateJavascript("setScale($scale)", null)
    }

    fun print(context: Context, name: String) {
        context.getSystemService(PrintManager::class.java).print(name, view.createPrintDocumentAdapter(name), null)
    }

    /** One file with the styles and local images inside it. */
    suspend fun html(title: String): String {
        var body = JSONArray("[${evaluate("exportedBody()")}]").getString(0)
        for (match in Regex(Regex.escape(ASSETS) + "([^\"]+)").findAll(body).toSet()) {
            val picture = try { image(Uri.decode(match.groupValues[1])) } catch (_: Exception) { continue }
            body = body.replace("\"${match.value}\"", "\"data:${picture.mime};base64,${Base64.encodeToString(picture.data, Base64.NO_WRAP)}\"")
        }
        val styles = listOf("vendor/highlight.css", "reader.css").joinToString("\n") { path -> context.assets.open(path).use { String(it.readBytes()) } }
        return """<!DOCTYPE html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title.replace("&", "&amp;").replace("<", "&lt;")}</title><style>$styles</style></head>
<body><main>$body</main></body></html>
"""
    }

    private suspend fun evaluate(script: String): String =
        suspendCancellableCoroutine { done -> view.evaluateJavascript(script) { done.resume(it) } }

    override fun onPageFinished(view: WebView, url: String) { loaded.complete(Unit) }

    // Called on a background thread that may wait.
    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
        val address = request.url.toString()
        if (!address.startsWith(ORIGIN)) return null
        return try {
            if (address.startsWith(ASSETS)) {
                val picture = runBlocking { image(Uri.decode(address.removePrefix(ASSETS))) }
                WebResourceResponse(picture.mime, null, ByteArrayInputStream(picture.data))
            } else {
                val path = address.removePrefix(APP)
                val type = when (path.substringAfterLast('.')) { "html" -> "text/html"; "css" -> "text/css"; else -> "text/javascript" }
                WebResourceResponse(type, "utf-8", context.assets.open(path))
            }
        } catch (_: Exception) {
            WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        }
    }

    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
        val address = request.url.toString()
        when {
            !request.hasGesture() -> {}
            address.startsWith(LINKS) -> openDocument(Uri.decode(address.removePrefix(LINKS)))
            request.url.scheme in listOf("http", "https", "mailto", "tel") -> openWeb(request.url)
        }
        return true
    }

    private companion object {
        const val ORIGIN = "https://shelf.invalid/"
        const val APP = ORIGIN + "app/"
        const val START = APP + "reader.html"
        const val ASSETS = ORIGIN + "image/"
        const val LINKS = ORIGIN + "link/"
    }
}

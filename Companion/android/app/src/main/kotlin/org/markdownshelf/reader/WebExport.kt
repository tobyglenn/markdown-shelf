package org.markdownshelf.reader

import java.util.Base64
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

internal class ExportTooLarge : Exception("This web page is too large to share. Try sharing the Markdown instead.")

private const val MAX_HTML_LENGTH = 32 * 1024 * 1024
private val imageTypes = setOf("image/png", "image/jpeg", "image/gif", "image/webp", "image/bmp",
    "image/heic", "image/avif", "image/svg+xml")

/** The reader gives only relative image sources a random, single-use marker.
 * Never infer files to read from text or other attributes in the document. */
internal suspend fun webPage(
    title: String,
    styles: String,
    document: JSONObject,
    marker: String,
    image: suspend (String) -> Picture,
): String {
    val body = document.getString("body")
    val sources = document.getJSONArray("sources")
    val encoded = mutableMapOf<Int, String>()
    val prefix = " src=\"$marker"
    val output = StringBuilder()
    var start = 0
    while (true) {
        val next = body.indexOf(prefix, start)
        if (next < 0) break
        output.append(body, start, next)
        val end = body.indexOf('"', next + prefix.length)
        val index = body.substring(next + prefix.length, end).toInt()
        val data = encoded.getOrPut(index) {
            val picture = try {
                image(sources.getString(index))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null // Keep alt text when the original picture is unavailable.
            }
            if (picture == null || picture.mime !in imageTypes) ""
            else {
                if (output.length + picture.data.size * 4L / 3 > MAX_HTML_LENGTH) throw ExportTooLarge()
                " src=\"data:${picture.mime};base64,${Base64.getEncoder().encodeToString(picture.data)}\""
            }
        }
        if (output.length + data.length > MAX_HTML_LENGTH) throw ExportTooLarge()
        output.append(data)
        start = end + 1
    }
    if (output.length + body.length - start > MAX_HTML_LENGTH) throw ExportTooLarge()
    output.append(body, start, body.length)
    val safeTitle = title.replace("&", "&amp;").replace("<", "&lt;")
    return """<!DOCTYPE html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<meta name="referrer" content="no-referrer">
<title>$safeTitle</title><style>$styles</style></head>
<body><main>$output</main></body></html>
"""
}

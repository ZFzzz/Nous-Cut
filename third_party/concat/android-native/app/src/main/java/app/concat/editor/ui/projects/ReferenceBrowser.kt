// SPDX-License-Identifier: AGPL-3.0-or-later
package app.concat.editor.ui.projects

import android.net.Uri
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import app.concat.editor.R
import app.concat.editor.ui.localizedStringResource as stringResource
import org.json.JSONObject
import org.json.JSONTokener

@Composable
internal fun ReferenceBrowser(url: String, onClose: () -> Unit, onMedia: (String, String) -> Unit) {
    val context = LocalContext.current
    var noVideo by remember { mutableStateOf(false) }
    val browser = remember(url) {
        WebView(context).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            webChromeClient = WebChromeClient()
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                    request.url.scheme?.lowercase() != "https"
            }
            loadUrl(url)
        }
    }
    DisposableEffect(browser) { onDispose { browser.stopLoading(); browser.destroy() } }
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text(stringResource(R.string.reference_browser_title)) },
        text = { Column {
            Text(stringResource(R.string.reference_browser_hint))
            AndroidView(factory = { browser }, modifier = Modifier.fillMaxWidth().height(430.dp))
            if (noVideo) Text(stringResource(R.string.reference_browser_no_video))
        } },
        dismissButton = { TextButton(onClick = onClose) { Text(stringResource(R.string.close)) } },
        confirmButton = { TextButton(onClick = {
            browser.evaluateJavascript("""(function(){
                const video = Array.from(document.querySelectorAll('video')).find(v => v.currentSrc || v.src);
                return JSON.stringify({url: video ? (video.currentSrc || video.src) : '', page: location.href});
            })()""") { result ->
                val data = runCatching { JSONObject(JSONTokener(result).nextValue() as String) }.getOrNull()
                val media = data?.optString("url").orEmpty()
                val page = data?.optString("page").orEmpty()
                val parsed = Uri.parse(media)
                if (parsed.scheme?.lowercase() == "https" && !parsed.host.isNullOrBlank() && parsed.userInfo == null) onMedia(media, page)
                else noVideo = true
            }
        }) { Text(stringResource(R.string.reference_submit)) } },
    )
}

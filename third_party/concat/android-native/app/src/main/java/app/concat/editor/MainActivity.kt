// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah

package app.concat.editor

import app.concat.editor.ui.localizedStringResource as stringResource
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.WindowManager
import android.widget.MediaController
import android.widget.VideoView
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.height
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.platform.LocalContext
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import androidx.lifecycle.viewmodel.compose.viewModel
import app.concat.editor.engine.Wakefulness
import app.concat.editor.ui.EngineFailedScreen
import app.concat.editor.ui.LanguageDialog
import app.concat.editor.ui.LocalizedApp
import app.concat.editor.ui.ai.ModelSettingsDialog
import app.concat.editor.ui.editor.EditorScreen
import app.concat.editor.ui.projects.AiHowTo
import app.concat.editor.ui.projects.AssetSelection
import app.concat.editor.ui.projects.HomeTab
import app.concat.editor.ui.projects.MAX_INITIAL_MEDIA
import app.concat.editor.ui.projects.NousHome
import app.concat.editor.ui.projects.ProjectsViewModel
import app.concat.editor.ui.projects.ReferenceBrowser
import app.concat.editor.ui.projects.appendVisualMedia
import app.concat.editor.ui.theme.ConcatTheme
import kotlinx.coroutines.launch
import java.io.File

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
        )
        super.onCreate(savedInstanceState)
        val opening = if (BuildConfig.DEBUG || BuildConfig.SMOKE) intent.getStringExtra("open") else null
        val openingTool = if (opening != null) intent.getStringExtra("tool") else null
        val failure = concat.engineFailure
        if (failure != null) {
            setContent { LocalizedApp { ConcatTheme { EngineFailedScreen(failure) } } }
            return
        }

        Smoke.run(concat)
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                Wakefulness.held.collect { held ->
                    if (held) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            }
        }
        val preferences = getSharedPreferences("nous-onboarding", MODE_PRIVATE)

        setContent {
            LocalizedApp {
                ConcatTheme {
                    val projects: ProjectsViewModel = viewModel()
                    val state by projects.ui.collectAsStateWithLifecycle()
                    val export by concat.exports.state.collectAsStateWithLifecycle()
                    var open by rememberSaveable { mutableStateOf(opening) }
                    var tab by rememberSaveable { mutableStateOf(HomeTab.Create) }
                    var selected by rememberSaveable { mutableStateOf(arrayListOf<Uri>()) }
                    var available by rememberSaveable { mutableStateOf(arrayListOf<Uri>()) }
                    var language by rememberSaveable { mutableStateOf(false) }
                    var settings by rememberSaveable { mutableStateOf(false) }
                    var help by rememberSaveable { mutableStateOf<Int?>(null) }
                    var referenceSheet by rememberSaveable { mutableStateOf(false) }
                    var referenceText by rememberSaveable { mutableStateOf("") }
                    var referenceError by rememberSaveable { mutableStateOf(false) }
                    var referenceJobId by rememberSaveable { mutableStateOf<String?>(null) }
                    var referencePreview by remember { mutableStateOf<String?>(null) }
                    var referenceConsent by rememberSaveable { mutableStateOf<String?>(null) }
                    var referencePage by rememberSaveable { mutableStateOf<String?>(null) }
                    var onboarding by rememberSaveable {
                        mutableStateOf(opening == null && !preferences.getBoolean("intro-seen", false))
                    }
                    val picker = rememberLauncherForActivityResult(
                        ActivityResultContracts.PickMultipleVisualMedia(MAX_INITIAL_MEDIA),
                    ) { picked ->
                        if (picked.isNotEmpty()) {
                            available = ArrayList((available + picked).distinct())
                            selected = appendVisualMedia(selected, picked)
                        }
                    }
                    val pick = {
                        picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
                    }
                    val referencePicker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { picked ->
                        if (picked != null) projects.analyzeReference(picked, null) { referenceSheet = false; tab = HomeTab.Processing }
                    }

                    val path = open
                    LaunchedEffect(path) { if (path == null) projects.reload() }
                    BackHandler(enabled = path == null && available.isEmpty() && tab != HomeTab.Create) {
                        tab = HomeTab.Create
                    }

                    if (path != null) {
                        key(path) {
                            val session = remember {
                                object : ViewModelStoreOwner {
                                    override val viewModelStore = ViewModelStore()
                                }
                            }
                            DisposableEffect(session) { onDispose { session.viewModelStore.clear() } }
                            CompositionLocalProvider(LocalViewModelStoreOwner provides session) {
                                EditorScreen(
                                    path, session = 0,
                                    onClosed = { open = null },
                                    startTool = openingTool.takeIf { path == opening },
                                )
                            }
                        }
                    } else if (available.isNotEmpty()) {
                        AssetSelection(
                            selected, available, state.importing,
                            onSelected = { selected = it },
                            onMore = pick,
                            onContinue = {
                                projects.createFromMedia(selected) { created ->
                                    selected = arrayListOf()
                                    available = arrayListOf()
                                    open = created
                                }
                            },
                            onClose = {
                                selected = arrayListOf()
                                available = arrayListOf()
                            },
                        )
                    } else {
                        NousHome(
                            tab, state, export,
                            onTab = { tab = it },
                            onCreate = pick,
                            onReference = { referenceText = ""; referenceError = false; referenceSheet = true },
                            onReferenceJob = { referenceJobId = it.id },
                            onOpen = { open = it },
                            onSettings = { settings = true },
                            onLanguage = { language = true },
                            onHelp = { help = it ?: 0 },
                            onTrash = projects::trash,
                            onRestore = projects::restore,
                            onPurge = projects::purge,
                            onCancelExport = concat.exports::cancel,
                            onShareExport = { startActivity(Intent.createChooser(concat.exports.shareIntent(it), concat.languages.text(R.string.share_video))) },
                        )
                    }

                    if (referenceSheet) {
                        AlertDialog(
                            onDismissRequest = { referenceSheet = false },
                            title = { Text(stringResource(R.string.reference_title)) },
                            text = {
                                Column {
                                    OutlinedTextField(referenceText, { referenceText = it; referenceError = false },
                                        Modifier.fillMaxWidth().testTag("reference.input"),
                                        label = { Text(stringResource(R.string.reference_input)) }, isError = referenceError, minLines = 2)
                                    if (referenceError) Text(stringResource(R.string.reference_invalid))
                                    Text(stringResource(R.string.reference_note), Modifier.padding(top = 10.dp))
                                    TextButton(onClick = { referencePicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.VideoOnly)) },
                                        modifier = Modifier.testTag("reference.album")) { Text(stringResource(R.string.reference_album)) }
                                }
                            },
                            dismissButton = { TextButton(onClick = { referenceSheet = false }) { Text(stringResource(R.string.close)) } },
                            confirmButton = { TextButton(onClick = {
                                val match = Regex("https://[^\\s<>\"']+", RegexOption.IGNORE_CASE).find(referenceText)
                                val link = match?.value?.trimEnd('.', ',', '，', '。', ')', '）')
                                val parsed = link?.let(Uri::parse)
                                if (parsed?.host.isNullOrBlank() || parsed?.userInfo != null) referenceError = true
                                else {
                                    val host = parsed!!.host!!.lowercase()
                                    val social = listOf("douyin.com", "iesdouyin.com", "xiaohongshu.com", "xhslink.com")
                                        .any { host == it || host.endsWith(".$it") }
                                    if (social) referenceConsent = link
                                    else projects.analyzeReference(null, link, referenceText) { referenceSheet = false; tab = HomeTab.Processing }
                                }
                            }, modifier = Modifier.testTag("reference.submit")) { Text(stringResource(R.string.reference_submit)) } },
                        )
                    }
                    referenceConsent?.let { link ->
                        AlertDialog(
                            onDismissRequest = { referenceConsent = null },
                            title = { Text(stringResource(R.string.reference_browser_title)) },
                            text = { Text(stringResource(R.string.reference_consent)) },
                            dismissButton = { TextButton(onClick = { referenceConsent = null }) { Text(stringResource(R.string.cancel)) } },
                            confirmButton = { TextButton(onClick = { referenceConsent = null; referencePage = link }) { Text(stringResource(R.string.reference_open_page)) } },
                        )
                    }
                    referencePage?.let { page ->
                        ReferenceBrowser(page, onClose = { referencePage = null }, onMedia = { media, currentPage ->
                            projects.analyzeReference(null, media, referenceText, currentPage) {
                                referencePage = null; referenceSheet = false; tab = HomeTab.Processing
                            }
                        })
                    }
                    state.referenceJobs.firstOrNull { it.id == referenceJobId }?.let { job ->
                        AlertDialog(
                            onDismissRequest = { referenceJobId = null },
                            title = { Text(stringResource(R.string.reference_title)) },
                            text = { Column {
                                Text(job.detail + if (job.cuts.isEmpty()) "" else "\n" + job.cuts.joinToString(", ") { "%.1f s".format(it) })
                                if (job.status == "done") {
                                    Text(stringResource(R.string.reference_estimated))
                                    if (job.guidance.isNotBlank()) Text("AI · " + job.guidance)
                                    TextButton(onClick = { referencePreview = File(job.path, "imports/reference.mp4").absolutePath; referenceJobId = null }) {
                                        Text(stringResource(R.string.reference_preview))
                                    }
                                }
                            } },
                            dismissButton = { TextButton(onClick = { referenceJobId = null }) { Text(stringResource(R.string.close)) } },
                            confirmButton = {
                                if (job.status == "done") TextButton(onClick = { referenceJobId = null; open = job.path }) { Text(stringResource(R.string.reference_open)) }
                                else if (job.status == "failed") TextButton(onClick = { referenceJobId = null; referenceText = job.input; referenceError = false; referenceSheet = true }) { Text(stringResource(R.string.reference_retry)) }
                            },
                        )
                    }
                    referencePreview?.let { path ->
                        val context = LocalContext.current
                        AlertDialog(onDismissRequest = { referencePreview = null },
                            title = { Text(stringResource(R.string.reference_preview)) },
                            text = { AndroidView(factory = {
                                val video = VideoView(context)
                                video.setMediaController(MediaController(context).apply { setAnchorView(video) })
                                video.setVideoPath(path)
                                video.setOnPreparedListener { video.start() }
                                video
                            }, modifier = Modifier.fillMaxWidth().height(300.dp)) },
                            confirmButton = { TextButton(onClick = { referencePreview = null }) { Text(stringResource(R.string.close)) } })
                    }

                    if (onboarding) {
                        val proceed = {
                            preferences.edit().putBoolean("intro-seen", true).apply()
                            onboarding = false
                        }
                        AlertDialog(
                            onDismissRequest = proceed,
                            title = { Text(stringResource(R.string.setup_model)) },
                            text = { Text(stringResource(R.string.setup_model_detail)) },
                            confirmButton = {
                                TextButton(onClick = { proceed(); settings = true }) { Text(stringResource(R.string.model_settings)) }
                            },
                            dismissButton = { TextButton(onClick = proceed) { Text(stringResource(R.string.later)) } },
                        )
                    }
                    if (language) LanguageDialog(onDismiss = { language = false })
                    if (settings) ModelSettingsDialog(onDismiss = { settings = false })
                    help?.let { example ->
                        AiHowTo(featured = example.takeIf { it != 0 }) { help = null }
                    }
                    state.message?.let { message ->
                        AlertDialog(
                            onDismissRequest = projects::dismissMessage,
                            title = { Text("Nous Cut") },
                            text = { Text(message) },
                            confirmButton = { TextButton(onClick = projects::dismissMessage) { Text(stringResource(R.string.close)) } },
                        )
                    }
                }
            }
        }
    }
}

// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah

package app.concat.editor.ui.editor

import android.app.Application
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import app.concat.editor.api.CaptionSegment
import app.concat.editor.api.Clip
import app.concat.editor.api.JobTracker
import app.concat.editor.api.errorMessage
import app.concat.editor.api.wasCancelled
import app.concat.editor.concat
import app.concat.editor.ui.Palette
import app.concat.editor.ui.components.ToolPanel
import app.concat.editor.ui.theme.ConcatColors
import app.concat.editor.ui.timecode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import org.json.JSONObject

/** The languages offered; null is "find it by ear". */
val CAPTION_LANGUAGES: List<Pair<String?, String>> = listOf(
    null to "自动识别", "zh" to "中文", "en" to "英语", "es" to "西班牙语", "fr" to "法语", "de" to "德语",
    "pt" to "葡萄牙语", "it" to "意大利语", "nl" to "荷兰语", "ar" to "阿拉伯语", "hi" to "印地语",
    "ur" to "乌尔都语", "tr" to "土耳其语", "ru" to "俄语", "ja" to "日语", "ko" to "韩语",
)

private val captionPlacements = mapOf("top" to "顶部", "middle" to "居中", "bottom" to "底部")
private val captionSizes = mapOf("small" to "小", "medium" to "中", "large" to "大")

enum class CaptionsStep { Setup, Hearing, Review }

data class CaptionsUi(
    val step: CaptionsStep = CaptionsStep.Setup,
    val clipId: String? = null,
    val model: String? = null,
    val language: String? = null,
    val placement: String = "bottom",
    val size: String = "medium",
    val stage: String = "",
    val fraction: Float = 0f,
    val cancelling: Boolean = false,
    val segments: List<CaptionSegment> = emptyList(),
    val error: String? = null,
)

/**
 * Captions for one project: `captions.transcribe` as a job, its words
 * held for correcting, then `captions.place` through the editor, one undo
 * step. The job outlives the sheet: close it while hearing and open it
 * again to find it still going.
 */
class CaptionsViewModel(application: Application, private val path: String) : AndroidViewModel(application) {
    private val api = application.concat.api
    private val _ui = MutableStateFlow(CaptionsUi())
    val ui: StateFlow<CaptionsUi> = _ui
    private val tracker = JobTracker("captions", ::handle)

    init {
        viewModelScope.launch { api.rawEvents.collect { tracker.offer(it) } }
    }

    private fun handle(event: JSONObject) {
        when (event.optString("event")) {
            "captions.progress" -> _ui.update {
                if (it.cancelling) it else it.copy(
                    stage = when (event.optString("stage")) {
                        "reading" -> "读取素材音频"
                        "loading" -> "加载字幕模型"
                        else -> "识别字幕"
                    },
                    fraction = event.optDouble("fraction", 0.0).toFloat(),
                )
            }
            "captions.done" -> {
                tracker.stop()
                val segments = CaptionSegment.list(event.optJSONArray("segments"))
                _ui.update {
                    if (it.cancelling) it.copy(step = CaptionsStep.Setup, cancelling = false) else it.copy(
                        step = if (segments.isEmpty()) CaptionsStep.Setup else CaptionsStep.Review,
                        segments = segments,
                        error = if (segments.isEmpty()) "所选素材中未识别到人声。" else null,
                    )
                }
            }
            "captions.failed" -> {
                tracker.stop()
                _ui.update {
                    it.copy(step = CaptionsStep.Setup, cancelling = false, error = if (event.wasCancelled()) null else event.errorMessage())
                }
            }
        }
    }

    fun chooseClip(id: String) = _ui.update { if (it.step == CaptionsStep.Setup) it.copy(clipId = id) else it }
    fun chooseModel(id: String) = _ui.update { it.copy(model = id) }
    fun chooseLanguage(code: String?) = _ui.update { it.copy(language = code) }
    fun choosePlacement(value: String) = _ui.update { it.copy(placement = value) }
    fun chooseSize(value: String) = _ui.update { it.copy(size = value) }
    fun dismissError() = _ui.update { it.copy(error = null) }

    fun transcribe() {
        val now = _ui.value
        val clip = now.clipId ?: return
        val model = now.model ?: return
        _ui.update { it.copy(step = CaptionsStep.Hearing, stage = "准备字幕模型", fraction = 0f, error = null, cancelling = false) }
        tracker.expect()
        viewModelScope.launch {
            try {
                val job = api.captionsTranscribe(path, clip, model, now.language)
                tracker.start(job)
                if (_ui.value.cancelling) cancelJob(job)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                tracker.stop()
                _ui.update {
                    it.copy(step = CaptionsStep.Setup, cancelling = false, error = error.message ?: "字幕识别启动失败")
                }
            }
        }
    }

    fun cancel() {
        if (_ui.value.cancelling) return
        _ui.update { it.copy(cancelling = true, stage = "正在取消") }
        val job = tracker.job ?: return
        viewModelScope.launch { cancelJob(job) }
    }

    private suspend fun cancelJob(job: String) {
        try {
            api.captionsCancel(job)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            tracker.stop()
            _ui.update { it.copy(step = CaptionsStep.Setup, cancelling = false) }
        }
    }

    fun editSegment(index: Int, text: String) = _ui.update { ui ->
        ui.copy(segments = ui.segments.mapIndexed { i, segment -> if (i == index) segment.copy(text = text) else segment })
    }

    fun discard() = _ui.update { it.copy(step = CaptionsStep.Setup, segments = emptyList()) }

    /** The words, as corrected, over their clip as titles. */
    fun place(editor: EditorViewModel, done: () -> Unit) {
        val now = _ui.value
        val clip = now.clipId ?: return
        val segments = now.segments.filter { it.text.isNotBlank() }
        if (segments.isEmpty()) return
        editor.edit("添加字幕") { api.captionsPlace(path, clip, segments, now.placement, now.size) }
        _ui.update { it.copy(step = CaptionsStep.Setup, segments = emptyList()) }
        done()
    }
}

@Composable
fun CaptionsSheet(captions: CaptionsViewModel, editor: EditorViewModel, preferClip: String?, onDismiss: () -> Unit) {
    val ui by captions.ui.collectAsStateWithLifecycle()
    val editorUi by editor.ui.collectAsStateWithLifecycle()
    val store = editor.models
    val models by store.state.collectAsStateWithLifecycle()
    val view = editorUi.view
    val sound: List<Clip> = view?.clips?.filter { it.kind.hasSound } ?: emptyList()

    LaunchedEffect(Unit) { store.refresh() }
    LaunchedEffect(preferClip, sound.size) {
        val wanted = preferClip?.takeIf { id -> sound.any { it.id == id } } ?: ui.clipId?.takeIf { id -> sound.any { it.id == id } }
        (wanted ?: sound.firstOrNull()?.id)?.let(captions::chooseClip)
    }
    LaunchedEffect(models.info.transcribers) {
        if (ui.model == null || models.info.transcribers.none { it.id == ui.model && it.downloaded }) {
            val available = models.info.transcribers.filter { it.downloaded }
            (available.firstOrNull { it.id == "base" } ?: available.firstOrNull { !it.englishOnly } ?: available.firstOrNull())
                ?.let { captions.chooseModel(it.id) }
        }
    }

    ToolPanel("自动字幕", onClose = onDismiss, scroll = false, padding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp).imePadding(),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ui.error?.let { Text(it, color = ConcatColors.warn, fontSize = 12.sp) }
            when (ui.step) {
                CaptionsStep.Setup -> Column(
                    Modifier.heightIn(max = 520.dp).verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    if (sound.isEmpty()) {
                        SectionLabel("请先添加有人声的视频或音频。")
                    } else {
                        SectionLabel("识别素材")
                        ChoiceChips(sound.map { it.id }, ui.clipId ?: "", { id ->
                            val clip = sound.first { it.id == id }
                            "${clip.name.ifBlank { "素材" }.take(18)} · ${timecode(clip.start, view?.fps ?: 30.0)}"
                        }, captions::chooseClip)
                    }
                    SectionLabel("字幕识别模型")
                    ModelPicker(models.info.transcribers, ui.model, models.downloads, { captions.chooseModel(it.id) }, store::download)
                    val englishOnly = models.info.transcribers.firstOrNull { it.id == ui.model }?.englishOnly == true
                    if (!englishOnly) {
                        SectionLabel("识别语言")
                        ChoiceChips(CAPTION_LANGUAGES, CAPTION_LANGUAGES.first { it.first == ui.language }, { it.second }) {
                            captions.chooseLanguage(it.first)
                        }
                    }
                    SectionLabel("字幕位置")
                    ChoiceChips(captionPlacements.keys.toList(), ui.placement, captionPlacements::getValue, captions::choosePlacement)
                    SectionLabel("字幕大小")
                    ChoiceChips(captionSizes.keys.toList(), ui.size, captionSizes::getValue, captions::chooseSize)
                    Button(
                        onClick = captions::transcribe,
                        enabled = ui.clipId != null && models.info.transcribers.any { it.id == ui.model && it.downloaded },
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text("开始识别") }
                }
                CaptionsStep.Hearing -> {
                    JobProgress(ui.stage, ui.fraction)
                    SectionLabel("关闭该面板后，字幕识别会继续。")
                    OutlinedButton(onClick = captions::cancel, enabled = !ui.cancelling, modifier = Modifier.fillMaxWidth()) {
                        Text("取消")
                    }
                }
                CaptionsStep.Review -> {
                    SectionLabel("识别到 ${ui.segments.size} 条字幕，添加前可修改文字。")
                    LazyColumn(Modifier.fillMaxWidth().heightIn(max = 380.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        itemsIndexed(ui.segments) { index, segment ->
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    timecode(segment.start, view?.fps ?: 30.0),
                                    color = Palette.muted,
                                    fontSize = 11.sp,
                                    modifier = Modifier.padding(end = 8.dp),
                                )
                                OutlinedTextField(
                                    value = segment.text,
                                    onValueChange = { captions.editSegment(index, it) },
                                    modifier = Modifier.weight(1f),
                                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                                    maxLines = 3,
                                )
                            }
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = captions::discard, modifier = Modifier.weight(1f)) { Text("放弃") }
                        Button(
                            onClick = { captions.place(editor, onDismiss) },
                            enabled = ui.segments.any { it.text.isNotBlank() },
                            modifier = Modifier.weight(1f),
                        ) { Text("添加到时间线") }
                    }
                }
            }
            Spacer(Modifier.navigationBarsPadding().padding(bottom = 8.dp))
        }
    }
}

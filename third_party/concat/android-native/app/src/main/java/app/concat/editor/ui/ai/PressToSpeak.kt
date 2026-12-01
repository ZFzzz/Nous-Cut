// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.ai

import app.concat.editor.ui.LocalAppLanguage
import app.concat.editor.ui.localizedStringResource as stringResource
import app.concat.editor.R
import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitLongPressOrCancellation
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.concat.editor.ui.components.ConcatIcon
import app.concat.editor.ui.icons.ConcatIcons
import app.concat.editor.ui.theme.ConcatColors
import app.concat.editor.ui.theme.ConcatType

private enum class VoicePhase { Idle, Listening, Processing }

@Composable
fun PressToSpeak(enabled: Boolean, onText: (String) -> Unit, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val speechTag = LocalAppLanguage.current.speechTag
    val hold = stringResource(R.string.voice_hold)
    val speak = stringResource(R.string.voice_speak)
    val result by rememberUpdatedState(onText)
    val session = remember(context) { VoiceRecognition(context) { result(it) } }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            Toast.makeText(context, context.getString(R.string.voice_permission_hint), Toast.LENGTH_SHORT).show()
        }
    }
    val begin by rememberUpdatedState {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            session.start(speechTag)
        } else {
            ask.launch(Manifest.permission.RECORD_AUDIO)
        }
    }
    DisposableEffect(lifecycle, session) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) session.release(commit = false)
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            session.release(commit = false)
        }
    }

    Box(
        modifier.size(38.dp)
            .background(ConcatColors.well, CircleShape)
            .semantics {
                role = Role.Button
                contentDescription = hold
                if (!enabled) disabled()
                else onLongClick(label = speak) {
                    if (session.phase == VoicePhase.Idle) {
                        begin()
                        session.accessibilityTimeout()
                    }
                    true
                }
            }
            .pointerInput(enabled, session) {
                if (!enabled) return@pointerInput
                awaitEachGesture {
                    val down = awaitFirstDown()
                    val held = awaitLongPressOrCancellation(down.id)
                    if (held != null) {
                        held.consume()
                        begin()
                        try {
                            val up = waitForUpOrCancellation()
                            session.release(commit = up != null)
                        } finally {
                            if (session.phase == VoicePhase.Listening) session.release(commit = false)
                        }
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        val active = session.phase != VoicePhase.Idle
        ConcatIcon(
            ConcatIcons.Mic,
            size = 18.dp,
            tint = if (enabled) ConcatColors.fg else ConcatColors.fgDim,
        )
        if (active) {
            val offset = with(LocalDensity.current) { IntOffset(0, -48.dp.roundToPx()) }
            Popup(
                alignment = Alignment.TopCenter,
                offset = offset,
                properties = PopupProperties(focusable = false, dismissOnClickOutside = false, dismissOnBackPress = false),
            ) {
                Row(
                    Modifier.background(ConcatColors.raised, RoundedCornerShape(11.dp)).padding(horizontal = 12.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (session.phase == VoicePhase.Processing) {
                        CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.5.dp)
                    } else {
                        ConcatIcon(ConcatIcons.Waveform, size = 16.dp)
                    }
                    Text(
                        if (session.phase == VoicePhase.Processing) stringResource(R.string.voice_processing) else stringResource(R.string.voice_release),
                        style = ConcatType.label,
                        color = ConcatColors.fg,
                    )
                }
            }
        }
    }
}

private class VoiceRecognition(private val context: Context, private val onText: (String) -> Unit) {
    var phase by mutableStateOf(VoicePhase.Idle)
        private set

    private val handler = Handler(Looper.getMainLooper())
    private val finishTimeout = Runnable { clear() }
    private val accessibilityRelease = Runnable { release(commit = true) }
    private var recognizer: SpeechRecognizer? = null
    private var recognized: String? = null

    fun start(language: String) {
        if (phase != VoicePhase.Idle) return
        if (!SpeechRecognizer.isRecognitionAvailable(context)) {
            Toast.makeText(context, context.getString(R.string.voice_missing), Toast.LENGTH_SHORT).show()
            return
        }
        runCatching {
            val active = SpeechRecognizer.createSpeechRecognizer(context)
            recognizer = active
            phase = VoicePhase.Listening
            active.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) = Unit
                override fun onBeginningOfSpeech() = Unit
                override fun onRmsChanged(rmsdB: Float) = Unit
                override fun onBufferReceived(buffer: ByteArray?) = Unit
                override fun onEndOfSpeech() = Unit
                override fun onPartialResults(partialResults: Bundle?) = Unit
                override fun onEvent(eventType: Int, params: Bundle?) = Unit
                override fun onError(error: Int) {
                    if (recognizer !== active) return
                    if (error == SpeechRecognizer.ERROR_NO_MATCH || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) {
                        recognized = ""
                        if (phase == VoicePhase.Processing) clear()
                    } else {
                        clear()
                        Toast.makeText(context, context.getString(R.string.voice_error), Toast.LENGTH_SHORT).show()
                    }
                }
                override fun onResults(results: Bundle?) {
                    if (recognizer !== active) return
                    recognized = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()?.trim().orEmpty()
                    if (phase == VoicePhase.Processing) acceptResult()
                }
            })
            active.startListening(
                Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
                    .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1),
            )
        }.onFailure {
            clear()
            Toast.makeText(context, context.getString(R.string.voice_error), Toast.LENGTH_SHORT).show()
        }
    }

    fun accessibilityTimeout() {
        if (phase == VoicePhase.Listening) handler.postDelayed(accessibilityRelease, 9_000L)
    }

    fun release(commit: Boolean) {
        if (!commit) {
            clear()
            return
        }
        if (phase != VoicePhase.Listening) return
        phase = VoicePhase.Processing
        if (recognized != null) {
            acceptResult()
        } else {
            handler.postDelayed(finishTimeout, 8_000L)
            runCatching { recognizer?.stopListening() }.onFailure { clear() }
        }
    }

    private fun acceptResult() {
        val text = recognized.orEmpty()
        clear()
        if (text.isNotBlank()) onText(text)
    }

    private fun clear() {
        handler.removeCallbacks(accessibilityRelease)
        handler.removeCallbacks(finishTimeout)
        val active = recognizer
        recognizer = null
        phase = VoicePhase.Idle
        recognized = null
        runCatching { active?.destroy() }
    }
}

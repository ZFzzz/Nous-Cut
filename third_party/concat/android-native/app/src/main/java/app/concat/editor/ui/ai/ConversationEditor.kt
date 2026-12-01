// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.ai

import app.concat.editor.ui.LocalAppLanguage
import app.concat.editor.ui.localizedStringResource as stringResource
import app.concat.editor.R
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.concat.editor.ui.editor.EditorViewModel
import app.concat.editor.ui.theme.ConcatColors

@Composable
fun ConversationEditor(model: EditorViewModel, modifier: Modifier = Modifier) {
    val ui by model.ui.collectAsStateWithLifecycle()
    val config by model.editModel.config.collectAsStateWithLifecycle()
    val focus = LocalFocusManager.current
    val language = LocalAppLanguage.current
    var input by rememberSaveable { mutableStateOf("") }
    var settings by remember { mutableStateOf(false) }
    var questionHidden by remember { mutableStateOf<EditQuestion?>(null) }
    val history = rememberLazyListState()
    val canSend = model.supportsConversation && ui.view != null && !ui.busy &&
        ui.reversing == null && !ui.aiActive

    fun send(text: String) {
        if (!canSend || text.isBlank()) return
        focus.clearFocus()
        if (!config.ready) {
            settings = true
            return
        }
        model.sendEditMessage(text, language.tag)
        input = ""
    }

    LaunchedEffect(ui.conversation.size, ui.conversation.lastOrNull()) {
        if (ui.conversation.isNotEmpty()) history.scrollToItem(ui.conversation.lastIndex)
    }

    Column(
        modifier = modifier.fillMaxWidth().background(ConcatColors.launchPanel).padding(horizontal = 12.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (!model.supportsConversation) {
            Text(stringResource(R.string.chat_engine_missing), color = ConcatColors.fgMuted, style = MaterialTheme.typography.bodySmall)
            return
        }
        if (ui.conversation.isNotEmpty()) {
            LazyColumn(
                modifier = Modifier.fillMaxWidth().weight(1f),
                state = history,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                items(ui.conversation) { message ->
                    Box(Modifier.fillMaxWidth(), contentAlignment = if (message.user) Alignment.CenterEnd else Alignment.CenterStart) {
                        Text(
                            message.text,
                            modifier = Modifier.fillMaxWidth(0.9f)
                                .background(if (message.user) ConcatColors.raised else ConcatColors.well, RoundedCornerShape(8.dp))
                                .padding(horizontal = 10.dp, vertical = 7.dp),
                            color = ConcatColors.fg,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        }
        val trial = ui.trialDescription
        when {
            trial != null -> {
                Text(trial, maxLines = 2, color = ConcatColors.fg, style = MaterialTheme.typography.bodySmall)
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                    TextButton(onClick = { model.finishEditTrial(false) }, enabled = !ui.aiWorking) { Text(stringResource(R.string.discard)) }
                    Button(onClick = { model.finishEditTrial(true) }, enabled = !ui.aiWorking) { Text(stringResource(R.string.apply)) }
                }
            }
            ui.aiWorking -> {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.ai_editing), Modifier.weight(1f), color = ConcatColors.fg, style = MaterialTheme.typography.bodyMedium)
                    if (ui.aiCancelable) TextButton(onClick = model::stopEditMessage) { Text(stringResource(R.string.stop)) }
                }
            }
            !config.ready -> {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.chat_needs_model), Modifier.weight(1f), color = ConcatColors.fgMuted, style = MaterialTheme.typography.bodySmall)
                    TextButton(onClick = { settings = true }) { Text(stringResource(R.string.model_settings)) }
                }
            }
            else -> {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    OutlinedTextField(
                        value = input,
                        onValueChange = { input = it.take(1200) },
                        modifier = Modifier.weight(1f),
                        placeholder = { Text(stringResource(R.string.chat_placeholder)) },
                        textStyle = MaterialTheme.typography.bodyMedium,
                        maxLines = 2,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                        keyboardActions = KeyboardActions(onSend = { send(input) }),
                    )
                    PressToSpeak(enabled = canSend, onText = { recognized ->
                        input = listOf(input.trim(), recognized).filter(String::isNotBlank).joinToString(" ").take(1200)
                    })
                    TextButton(enabled = canSend && input.isNotBlank(), onClick = { send(input) }) { Text(stringResource(R.string.chat_send)) }
                }
            }
        }
    }
    val question = ui.question
    if (question != null && question !== questionHidden && !ui.aiActive && config.ready) {
        AlertDialog(
            onDismissRequest = { questionHidden = question },
            properties = DialogProperties(dismissOnClickOutside = false),
            title = { Text(stringResource(R.string.chat_confirm)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(question.text)
                    question.options.forEach { answer ->
                        TextButton(onClick = { send(answer) }, enabled = canSend, modifier = Modifier.fillMaxWidth()) {
                            Text(answer)
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { questionHidden = question }) { Text(stringResource(R.string.chat_custom_reply)) }
            },
        )
    }
    if (settings) ModelSettingsDialog(onDismiss = { settings = false })
}

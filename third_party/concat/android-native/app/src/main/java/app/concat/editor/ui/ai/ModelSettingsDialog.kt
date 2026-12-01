// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.ai

import app.concat.editor.ui.localizedStringResource as stringResource
import app.concat.editor.R
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import app.concat.editor.concat
import app.concat.editor.ui.icons.ConcatIcons
import app.concat.editor.ui.theme.ConcatColors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun ModelSettingsDialog(onDismiss: () -> Unit) {
    val context = LocalContext.current
    val store = context.concat.editModel
    val initial = remember { store.config.value }
    var endpoint by remember { mutableStateOf(initial.endpoint) }
    var key by remember { mutableStateOf(initial.apiKey) }
    var model by remember { mutableStateOf(initial.model) }
    var reveal by remember { mutableStateOf(false) }
    var dropDown by remember { mutableStateOf(false) }
    var models by remember { mutableStateOf(emptyList<String>()) }
    var loading by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(endpoint, key) {
        val candidate = EditModelConfig(endpoint, key, "")
        status = null
        models = emptyList()
        loading = false
        if (key.isBlank() || runCatching { candidate.baseUrl() }.isFailure) return@LaunchedEffect
        delay(650)
        loading = true
        try {
            models = EditModelClient.models(candidate)
            if (models.isEmpty()) status = context.getString(R.string.models_none)
        } catch (error: CancellationException) {
            throw error
        } catch (error: ModelServiceError) {
            status = context.getString(error.stringId, *error.arguments)
        } catch (_: Exception) {
            status = context.getString(R.string.model_unreadable)
        } finally {
            loading = false
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(dismissOnClickOutside = false, dismissOnBackPress = false),
        title = { Text(stringResource(R.string.model_settings)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                OutlinedTextField(
                    value = endpoint,
                    onValueChange = { endpoint = it.trim() },
                    label = { Text(stringResource(R.string.model_endpoint)) },
                    modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                    singleLine = true,
                )
                OutlinedTextField(
                    value = key,
                    onValueChange = { key = it.trim() },
                    label = { Text("API Key") },
                    modifier = Modifier.fillMaxWidth(),
                    visualTransformation = if (reveal) VisualTransformation.None else PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    singleLine = true,
                    trailingIcon = {
                        IconButton(onClick = { reveal = !reveal }) {
                            Icon(if (reveal) ConcatIcons.EyeOff else ConcatIcons.Eye, if (reveal) stringResource(R.string.hide_api_key) else stringResource(R.string.show_api_key))
                        }
                    },
                )
                Box {
                    OutlinedTextField(
                        value = model,
                        onValueChange = { model = it },
                        label = { Text(stringResource(R.string.edit_model)) },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        trailingIcon = {
                            if (models.isNotEmpty()) IconButton(onClick = { dropDown = !dropDown }) {
                                Text("▾", color = ConcatColors.fg)
                            }
                        },
                    )
                    DropdownMenu(expanded = dropDown && models.isNotEmpty(), onDismissRequest = { dropDown = false },
                        modifier = Modifier.heightIn(max = 240.dp)) {
                        models.forEach { choice ->
                            DropdownMenuItem(
                                text = { Text(choice, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                                onClick = {
                                    model = choice
                                    dropDown = false
                                },
                            )
                        }
                    }
                }
                val hint = if (loading) stringResource(R.string.models_loading) else status
                if (hint != null) Text(hint, color = ConcatColors.fgMuted, style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = {
            TextButton(
                enabled = !saving && endpoint.isNotBlank() && key.isNotBlank() && model.isNotBlank(),
                onClick = {
                    saving = true
                    scope.launch {
                        try {
                            store.save(EditModelConfig(endpoint, key, model))
                            onDismiss()
                        } catch (error: CancellationException) {
                            throw error
                        } catch (error: ModelInputError) {
                            status = context.getString(error.stringId)
                        } catch (_: Exception) {
                            status = context.getString(R.string.model_save_error)
                        } finally {
                            saving = false
                        }
                    }
                },
            ) { Text(stringResource(R.string.save)) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !saving) { Text(stringResource(R.string.close)) }
        },
    )
}

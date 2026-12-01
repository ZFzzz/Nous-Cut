// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.projects

import app.concat.editor.ui.localizedStringResource as stringResource
import app.concat.editor.R
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import app.concat.editor.ui.theme.ConcatColors
import app.concat.editor.ui.theme.ConcatType

internal val homeExamples = listOf(
    R.string.example_trim_first,
    R.string.example_speed_last,
    R.string.example_music_volume,
)

@Composable
internal fun AiHowTo(selectedClip: Boolean = false, featured: Int? = null, onClose: () -> Unit) {
    val examples = if (selectedClip) {
        listOf(
            stringResource(R.string.example_trim_split) to listOf(stringResource(R.string.example_trim_selected), stringResource(R.string.example_split_selected)),
            stringResource(R.string.example_pacing_sound) to listOf(stringResource(R.string.example_speed_selected), stringResource(R.string.example_mute_selected), stringResource(R.string.example_volume_selected)),
            stringResource(R.string.example_framing_media) to listOf(stringResource(R.string.example_flip_selected), stringResource(R.string.example_rotate_selected), stringResource(R.string.example_opacity_selected), stringResource(R.string.example_duplicate_selected), stringResource(R.string.example_remove_selected)),
        )
    } else {
        listOf(
            stringResource(R.string.example_trim_arrange) to listOf(stringResource(R.string.example_trim_first), stringResource(R.string.example_split_first), stringResource(R.string.example_duplicate_second), stringResource(R.string.example_remove_last)),
            stringResource(R.string.example_pacing_sound) to listOf(stringResource(R.string.example_speed_last), stringResource(R.string.example_mute_first), stringResource(R.string.example_music_volume)),
            stringResource(R.string.example_image_text) to listOf(stringResource(R.string.example_aspect), stringResource(R.string.example_flip_first), stringResource(R.string.example_add_title)),
        )
    }
    Dialog(onDismissRequest = onClose) {
        Column(
            Modifier.fillMaxWidth().background(ConcatColors.launchPanel, RoundedCornerShape(18.dp)).padding(horizontal = 16.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.how_to_ai), Modifier.weight(1f), style = ConcatType.title, color = ConcatColors.fg)
                TextButton(onClick = onClose) { Text(stringResource(R.string.close)) }
            }
            Column(
                Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState()).padding(bottom = 18.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(
                    if (selectedClip) stringResource(R.string.example_intro_selected) else stringResource(R.string.example_intro),
                    style = ConcatType.body,
                    color = ConcatColors.fgMuted,
                )
                if (featured != null) {
                    Box(
                        Modifier.fillMaxWidth().background(ConcatColors.raised, RoundedCornerShape(9.dp))
                            .padding(10.dp),
                    ) { Text(stringResource(featured), style = ConcatType.heading, color = ConcatColors.fg) }
                }
                examples.forEach { (label, lines) ->
                    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                        Text(label, style = ConcatType.heading, color = ConcatColors.fg)
                        lines.forEach { line ->
                            Text(line, style = ConcatType.body, color = ConcatColors.fgMuted)
                        }
                    }
                }
            }
        }
    }
}

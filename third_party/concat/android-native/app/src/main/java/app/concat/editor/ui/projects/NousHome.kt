// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.projects

import app.concat.editor.ui.localizedStringResource as stringResource
import app.concat.editor.R
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.platform.testTag
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import app.concat.editor.export.ExportState
import app.concat.editor.ui.components.ConcatIcon
import app.concat.editor.ui.components.IconAction
import app.concat.editor.ui.icons.ConcatIcons
import app.concat.editor.ui.secondsLabel
import app.concat.editor.ui.theme.ConcatColors
import app.concat.editor.ui.theme.ConcatType

internal enum class HomeTab(val label: Int) {
    Create(R.string.create),
    Processing(R.string.processing),
    Drafts(R.string.drafts),
}

@Composable
internal fun NousHome(
    tab: HomeTab,
    state: ProjectsUi,
    export: ExportState,
    onTab: (HomeTab) -> Unit,
    onCreate: () -> Unit,
    onReference: () -> Unit,
    onReferenceJob: (ReferenceJob) -> Unit,
    onOpen: (String) -> Unit,
    onSettings: () -> Unit,
    onLanguage: () -> Unit,
    onHelp: (Int?) -> Unit,
    onTrash: (Set<String>) -> Unit,
    onRestore: (Set<String>) -> Unit,
    onPurge: (Set<String>) -> Unit,
    onCancelExport: () -> Unit,
    onShareExport: (ExportState.Done) -> Unit,
) {
    Column(Modifier.fillMaxSize().background(ConcatColors.page).safeDrawingPadding()) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when (tab) {
                HomeTab.Create -> CreatePage(state.projects, state.importing, onCreate, onReference, onOpen, onSettings, onLanguage, onHelp) {
                    onTab(HomeTab.Drafts)
                }
                HomeTab.Processing -> ProcessingPage(export, state.referenceJobs, onReferenceJob, onCancelExport, onShareExport)
                HomeTab.Drafts -> DraftsPage(state, onOpen, onTrash, onRestore, onPurge)
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(ConcatColors.line))
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            HomeTab.entries.forEach { item ->
                val active = tab == item
                val tint = if (active) ConcatColors.fg else ConcatColors.fgMuted
                Column(
                    Modifier.weight(1f).height(52.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(if (active) ConcatColors.launchPanel else Color.Transparent)
                        .semantics { selected = active }
                        .clickable(role = Role.Tab) { onTab(item) },
                    verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    val icon = when (item) {
                        HomeTab.Create -> ConcatIcons.Plus
                        HomeTab.Processing -> ConcatIcons.Clock
                        HomeTab.Drafts -> ConcatIcons.Folder
                    }
                    ConcatIcon(icon, tint = tint, size = 19.dp)
                    Text(stringResource(item.label), style = ConcatType.label, color = tint)
                }
            }
        }
    }
}

@Composable
private fun CreatePage(
    drafts: List<ProjectCard>,
    importing: Boolean,
    onCreate: () -> Unit,
    onReference: () -> Unit,
    onOpen: (String) -> Unit,
    onSettings: () -> Unit,
    onLanguage: () -> Unit,
    onHelp: (Int?) -> Unit,
    onMore: () -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxSize().padding(horizontal = 20.dp)) {
        val compact = maxHeight < 530.dp
        val small = maxHeight < 450.dp
        val tileSize = if (compact) 52.dp else 65.dp
        val slots = ((maxWidth.value + 9) / (tileSize.value + 9)).toInt().coerceAtLeast(2)
        val hasMore = drafts.size > slots
        val shown = drafts.take(if (hasMore) slots - 1 else slots)
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().height(52.dp), verticalAlignment = Alignment.CenterVertically) {
                NousGlyph(Modifier.size(24.dp))
                Text(
                    "Nous Cut",
                    Modifier.weight(1f).padding(start = 9.dp),
                    style = ConcatType.title.copy(fontSize = 18.sp),
                    color = ConcatColors.fg,
                )
                TextButton(onClick = onLanguage, contentPadding = PaddingValues(horizontal = 4.dp)) {
                    Text(stringResource(R.string.language), style = ConcatType.label, color = ConcatColors.fg)
                }
                TextButton(onClick = onSettings, contentPadding = PaddingValues(horizontal = 5.dp)) {
                    ConcatIcon(ConcatIcons.Settings, size = 16.dp)
                    Text(stringResource(R.string.model_settings), Modifier.padding(start = 5.dp), style = ConcatType.label, color = ConcatColors.fg)
                }
            }
            Spacer(Modifier.height(if (compact) 12.dp else 27.dp))
            Text(stringResource(R.string.home_title), style = ConcatType.display.copy(fontSize = 22.sp), color = ConcatColors.fg)
            if (!small) {
                Text(stringResource(R.string.home_description), Modifier.padding(top = 5.dp), style = ConcatType.body, color = ConcatColors.fgMuted)
            }
            Spacer(Modifier.height(if (compact) 12.dp else 23.dp))
            val createShape = RoundedCornerShape(if (compact) 15.dp else 18.dp)
            Row(
                Modifier.fillMaxWidth().height(if (compact) 58.dp else 74.dp)
                    .clip(createShape)
                    .background(Brush.horizontalGradient(listOf(Color(0xFF222225), Color(0xFF1A1A1C))))
                    .border(1.dp, ConcatColors.line, createShape)
                    .clickable(enabled = !importing, role = Role.Button, onClick = onCreate)
                    .padding(horizontal = 18.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                ConcatIcon(ConcatIcons.Plus, tint = ConcatColors.fg, size = 23.dp)
                Text(
                    stringResource(R.string.start_creating),
                    Modifier.weight(1f).padding(start = 12.dp),
                    style = ConcatType.heading,
                    color = ConcatColors.fg,
                )
                ConcatIcon(ConcatIcons.ArrowUpRight, tint = ConcatColors.fgMuted, size = 21.dp)
            }
            Spacer(Modifier.height(if (compact) 6.dp else 10.dp))
            Row(Modifier.fillMaxWidth().height(42.dp).testTag("home.reference").clip(RoundedCornerShape(12.dp))
                .background(ConcatColors.launchPanel).clickable(role = Role.Button, onClick = onReference).padding(horizontal = 15.dp),
                verticalAlignment = Alignment.CenterVertically) {
                ConcatIcon(ConcatIcons.Film, tint = ConcatColors.fgMuted, size = 18.dp)
                Text(stringResource(R.string.reference_entry), Modifier.weight(1f).padding(start = 10.dp), style = ConcatType.heading, color = ConcatColors.fg)
                ConcatIcon(ConcatIcons.ChevronRight, tint = ConcatColors.fgMuted, size = 16.dp)
            }
            Spacer(Modifier.height(if (compact) 6.dp else 10.dp))
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.how_to_ai), Modifier.weight(1f), style = ConcatType.heading, color = ConcatColors.fg)
                TextButton(onClick = { onHelp(null) }, contentPadding = PaddingValues(horizontal = 3.dp)) {
                    Text(stringResource(R.string.view_all), style = ConcatType.label, color = ConcatColors.fgMuted)
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(if (compact) 6.dp else 8.dp)) {
                homeExamples.take(if (small) 2 else 3).forEach { example ->
                    Row(
                        Modifier.fillMaxWidth().height(if (compact) 35.dp else 41.dp)
                            .clip(RoundedCornerShape(9.dp)).background(ConcatColors.launchPanel)
                            .clickable(role = Role.Button) { onHelp(example) }.padding(horizontal = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        ConcatIcon(ConcatIcons.Rows, tint = ConcatColors.fgMuted, size = 17.dp)
                        Text(
                            stringResource(example),
                            Modifier.weight(1f).padding(start = 10.dp),
                            style = ConcatType.label,
                            color = ConcatColors.fg,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        ConcatIcon(ConcatIcons.ChevronRight, tint = ConcatColors.fgMuted, size = 16.dp)
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            Text(
                stringResource(R.string.recent_drafts), Modifier.padding(top = 12.dp, bottom = 8.dp),
                style = ConcatType.heading, color = ConcatColors.fg,
            )
            if (shown.isEmpty()) {
                Text(stringResource(R.string.empty_recent_drafts), style = ConcatType.label, color = ConcatColors.fgMuted)
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                    shown.forEach { card ->
                        Column(Modifier.size(width = tileSize, height = tileSize + 22.dp)
                            .clip(RoundedCornerShape(8.dp)).clickable { onOpen(card.info.path) }) {
                            DraftImage(card, Modifier.size(tileSize))
                            Text(
                                card.info.name,
                                Modifier.padding(top = 4.dp),
                                style = ConcatType.caption,
                                color = ConcatColors.fg,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    if (hasMore) {
                        Box(
                            Modifier.size(tileSize).clip(RoundedCornerShape(8.dp)).background(ConcatColors.launchPanel)
                                .clickable(role = Role.Button, onClickLabel = stringResource(R.string.open_drafts), onClick = onMore),
                            contentAlignment = Alignment.Center,
                        ) { ConcatIcon(ConcatIcons.More, label = stringResource(R.string.open_drafts)) }
                    }
                }
            }
            Spacer(Modifier.height(if (compact) 8.dp else 14.dp))
        }
    }
}

@Composable
private fun NousGlyph(modifier: Modifier) {
    Canvas(modifier) {
        val unit = size.minDimension / 24f
        val cream = Color(0xFFEEE6D8)
        val light = Color(0xFFF0B659)
        drawArc(cream, -12f, 289f, false, Offset(3f * unit, 5f * unit),
            Size(14f * unit, 14f * unit), style = Stroke(2.1f * unit, cap = StrokeCap.Round))
        drawCircle(light, 1.25f * unit, Offset(10f * unit, 12f * unit))
        drawLine(light, Offset(15.7f * unit, 7.3f * unit), Offset(20.5f * unit, 2.5f * unit),
            1.8f * unit, StrokeCap.Round)
        drawLine(light, Offset(17.7f * unit, 2.8f * unit), Offset(20.5f * unit, 2.5f * unit),
            1.8f * unit, StrokeCap.Round)
        drawLine(light, Offset(20.1f * unit, 5.3f * unit), Offset(20.5f * unit, 2.5f * unit),
            1.8f * unit, StrokeCap.Round)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun DraftsPage(
    state: ProjectsUi,
    onOpen: (String) -> Unit,
    onTrash: (Set<String>) -> Unit,
    onRestore: (Set<String>) -> Unit,
    onPurge: (Set<String>) -> Unit,
) {
    var deleted by rememberSaveable { mutableStateOf(false) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var paths by remember { mutableStateOf(emptySet<String>()) }
    var confirm by remember { mutableStateOf(false) }
    val cards = if (deleted) state.recentlyDeleted else state.projects
    val current = paths.intersect(cards.map { it.info.path }.toSet())
    val done = {
        paths = emptySet()
        selecting = false
    }
    BackHandler(enabled = deleted || selecting) {
        if (selecting) done() else deleted = false
    }

    Column(Modifier.fillMaxSize().padding(horizontal = 18.dp)) {
        Row(Modifier.fillMaxWidth().height(52.dp), verticalAlignment = Alignment.CenterVertically) {
            if (deleted && !selecting) {
                IconAction(ConcatIcons.ChevronLeft, stringResource(R.string.back_drafts), { deleted = false }, box = 32.dp)
            }
            Text(
                if (selecting) stringResource(R.string.count_chosen, current.size) else if (deleted) stringResource(R.string.recently_deleted) else stringResource(R.string.drafts),
                Modifier.weight(1f), style = ConcatType.title, color = ConcatColors.fg, maxLines = 1,
            )
            if (selecting) {
                if (deleted) TextButton(onClick = { onRestore(current); done() }, enabled = current.isNotEmpty() && !state.changingDrafts) { Text(stringResource(R.string.restore)) }
                TextButton(onClick = { confirm = true }, enabled = current.isNotEmpty() && !state.changingDrafts) {
                    Text(stringResource(R.string.delete), color = if (current.isEmpty()) ConcatColors.fgDim else ConcatColors.danger)
                }
                TextButton(onClick = { paths = cards.map { it.info.path }.toSet() }) { Text(stringResource(R.string.select_all)) }
                IconAction(ConcatIcons.Close, stringResource(R.string.cancel_selection), done, box = 34.dp)
            } else {
                if (!deleted) {
                    TextButton(onClick = { deleted = true }, contentPadding = PaddingValues(horizontal = 4.dp)) { Text(stringResource(R.string.recently_deleted), style = ConcatType.label) }
                }
                TextButton(onClick = { selecting = true }, enabled = cards.isNotEmpty()) { Text(stringResource(R.string.select), style = ConcatType.label) }
            }
        }
        if (cards.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                if (state.loading) CircularProgressIndicator(Modifier.size(25.dp), strokeWidth = 2.dp)
                else Text(
                    if (deleted) stringResource(R.string.empty_deleted) else stringResource(R.string.empty_drafts),
                    style = ConcatType.body, color = ConcatColors.fgMuted,
                )
            }
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(100.dp),
                contentPadding = PaddingValues(top = 8.dp, bottom = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                items(cards, key = { it.info.path }) { card ->
                    val path = card.info.path
                    Column(
                        Modifier.clip(RoundedCornerShape(9.dp))
                            .combinedClickable(
                                enabled = !state.changingDrafts,
                                onClick = {
                                    if (selecting) paths = if (path in current) current - path else current + path
                                    else if (deleted) {
                                        selecting = true
                                        paths = setOf(path)
                                    } else onOpen(path)
                                },
                                onLongClick = {
                                    selecting = true
                                    paths = current + path
                                },
                            ),
                    ) {
                        Box {
                            DraftImage(card, Modifier.fillMaxWidth().aspectRatio(1f))
                            if (selecting) {
                                val chosen = path in current
                                Box(
                                    Modifier.align(Alignment.TopEnd).padding(6.dp).size(22.dp)
                                        .clip(CircleShape)
                                        .background(if (chosen) ConcatColors.accent else Color.Black.copy(alpha = 0.6f))
                                        .border(1.dp, ConcatColors.fgMuted, CircleShape),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    if (chosen) ConcatIcon(ConcatIcons.Check, tint = ConcatColors.onAccent, size = 14.dp, label = stringResource(R.string.chosen))
                                }
                            }
                        }
                        Text(
                            card.info.name,
                            Modifier.padding(top = 6.dp),
                            style = ConcatType.label, color = ConcatColors.fg,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text(if (deleted) stringResource(R.string.purge_drafts_title) else stringResource(R.string.delete_drafts_title)) },
            text = { Text(if (deleted) stringResource(R.string.purge_drafts_message, current.size) else stringResource(R.string.delete_drafts_message)) },
            dismissButton = { TextButton(onClick = { confirm = false }) { Text(stringResource(R.string.cancel)) } },
            confirmButton = {
                TextButton(onClick = {
                    if (deleted) onPurge(current) else onTrash(current)
                    confirm = false
                    done()
                }) { Text(stringResource(R.string.delete), color = ConcatColors.danger) }
            },
        )
    }
}

@Composable
private fun DraftImage(card: ProjectCard, modifier: Modifier) {
    Box(modifier.clip(RoundedCornerShape(8.dp)).background(ConcatColors.launchPanel), contentAlignment = Alignment.Center) {
        val thumbnail = card.thumbnail
        if (thumbnail != null) {
            Image(thumbnail, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        } else {
            ConcatIcon(ConcatIcons.Film, tint = ConcatColors.fgMuted)
        }
        card.duration?.let { seconds ->
            Text(
                secondsLabel(seconds),
                Modifier.align(Alignment.BottomEnd).padding(4.dp)
                    .background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(3.dp))
                    .padding(horizontal = 4.dp, vertical = 2.dp),
                style = ConcatType.badge, color = ConcatColors.fg,
            )
        }
    }
}

@Composable
private fun ProcessingPage(
    export: ExportState,
    referenceJobs: List<ReferenceJob>,
    onReferenceJob: (ReferenceJob) -> Unit,
    onCancel: () -> Unit,
    onShare: (ExportState.Done) -> Unit,
) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp)) {
        Box(Modifier.height(52.dp), contentAlignment = Alignment.CenterStart) {
            Text(stringResource(R.string.processing), style = ConcatType.title, color = ConcatColors.fg)
        }
        referenceJobs.forEach { job ->
            Column(Modifier.fillMaxWidth().padding(bottom = 8.dp).clip(RoundedCornerShape(14.dp))
                .background(ConcatColors.launchPanel).clickable { onReferenceJob(job) }.padding(12.dp)) {
                Text(stringResource(R.string.reference_title), style = ConcatType.heading, color = ConcatColors.fg)
                Text(job.detail, style = ConcatType.label, color = ConcatColors.fgMuted)
            }
        }
        if (export is ExportState.Idle && referenceJobs.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(stringResource(R.string.no_active_jobs), style = ConcatType.body, color = ConcatColors.fgMuted)
            }
        } else if (export !is ExportState.Idle) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 70.dp).clip(RoundedCornerShape(14.dp))
                    .background(ConcatColors.launchPanel).padding(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val title = when (export) {
                    is ExportState.Running -> export.title
                    is ExportState.Done -> export.title
                    is ExportState.Failed -> export.title
                    ExportState.Idle -> ""
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Text(title, style = ConcatType.heading, color = ConcatColors.fg, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    val status = when (export) {
                        is ExportState.Running -> stringResource(R.string.export_progress, (export.fraction.coerceIn(0f, 1f) * 100).toInt())
                        is ExportState.Done -> stringResource(R.string.export_finished)
                        is ExportState.Failed -> if (export.cancelled) stringResource(R.string.export_cancelled) else stringResource(R.string.export_error, export.message)
                        ExportState.Idle -> ""
                    }
                    Text(status, style = ConcatType.label, color = ConcatColors.fgMuted)
                }
                if (export is ExportState.Running) TextButton(onClick = onCancel) { Text(stringResource(R.string.cancel)) }
                if (export is ExportState.Done) TextButton(onClick = { onShare(export) }) { Text(stringResource(R.string.share)) }
            }
        }
    }
}

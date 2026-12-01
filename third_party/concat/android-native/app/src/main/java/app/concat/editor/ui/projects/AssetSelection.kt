// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.projects

import app.concat.editor.ui.localizedStringResource as stringResource
import app.concat.editor.R
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.util.Size
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import app.concat.editor.ui.components.AccentButton
import app.concat.editor.ui.components.ConcatIcon
import app.concat.editor.ui.components.IconAction
import app.concat.editor.ui.icons.ConcatIcons
import app.concat.editor.ui.theme.ConcatColors
import app.concat.editor.ui.theme.ConcatType
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal const val MAX_INITIAL_MEDIA = 50
internal fun appendVisualMedia(initial: List<Uri>, picked: List<Uri>): ArrayList<Uri> =
    ArrayList((initial + picked).take(MAX_INITIAL_MEDIA))

@Composable
internal fun AssetSelection(
    selected: ArrayList<Uri>,
    available: ArrayList<Uri>,
    importing: Boolean,
    onSelected: (ArrayList<Uri>) -> Unit,
    onMore: () -> Unit,
    onContinue: () -> Unit,
    onClose: () -> Unit,
) {
    BackHandler { if (!importing) onClose() }
    Column(
        Modifier.fillMaxSize().background(ConcatColors.page).safeDrawingPadding()
            .padding(horizontal = 16.dp),
    ) {
        Row(Modifier.fillMaxWidth().height(52.dp), verticalAlignment = Alignment.CenterVertically) {
            IconAction(ConcatIcons.ChevronLeft, stringResource(R.string.back), onClose, enabled = !importing)
            Text(stringResource(R.string.choose_media), Modifier.weight(1f), style = ConcatType.title, color = ConcatColors.fg)
            TextButton(onClick = onMore, enabled = !importing && selected.size < MAX_INITIAL_MEDIA) { Text(stringResource(R.string.add_media)) }
        }
        LazyVerticalGrid(
            columns = GridCells.Adaptive(100.dp),
            modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(7.dp),
            verticalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            items(available, key = { it.toString() }) { uri ->
                val count = selected.count { it == uri }
                val first = selected.indexOf(uri)
                Box(
                    Modifier.aspectRatio(1f).clip(RoundedCornerShape(8.dp))
                        .clickable(enabled = !importing && selected.size < MAX_INITIAL_MEDIA, onClickLabel = stringResource(R.string.pick_media)) {
                            onSelected(appendVisualMedia(selected, listOf(uri)))
                        },
                ) {
                    AssetImage(uri, Modifier.fillMaxSize())
                    if (first >= 0) {
                        SelectionBadge("${first + 1}", Modifier.align(Alignment.TopEnd).padding(5.dp))
                        SelectionBadge("×$count", Modifier.align(Alignment.BottomStart).padding(5.dp))
                    }
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(ConcatColors.line))
        Text(
            stringResource(R.string.count_media_chosen, selected.size),
            Modifier.padding(top = 9.dp, bottom = 6.dp),
            style = ConcatType.heading, color = ConcatColors.fg,
        )
        if (selected.isNotEmpty()) {
            Text(stringResource(R.string.reorder_media_hint), style = ConcatType.caption, color = ConcatColors.fgMuted)
            LazyRow(
                modifier = Modifier.fillMaxWidth().height(76.dp),
                contentPadding = PaddingValues(vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                itemsIndexed(selected) { position, uri ->
                    var drag by remember(position) { mutableFloatStateOf(0f) }
                    var dragging by remember(position) { mutableStateOf(false) }
                    val reorder = if (importing) Modifier else Modifier.pointerInput(position, selected) {
                        detectDragGesturesAfterLongPress(
                            onDragStart = { dragging = true },
                            onDragCancel = { drag = 0f; dragging = false },
                            onDragEnd = {
                                val destination = (position + (drag / 68.dp.toPx()).roundToInt()).coerceIn(selected.indices)
                                if (position != destination) {
                                    val reordered = ArrayList(selected)
                                    reordered.add(destination, reordered.removeAt(position))
                                    onSelected(reordered)
                                }
                                drag = 0f
                                dragging = false
                            },
                        ) { change, amount ->
                            change.consume()
                            drag += amount.x
                        }
                    }
                    Box(Modifier.size(60.dp).zIndex(if (dragging) 2f else 0f)
                        .graphicsLayer { translationX = drag }.then(reorder)) {
                        AssetImage(uri, Modifier.fillMaxSize().clip(RoundedCornerShape(7.dp)))
                        SelectionBadge("${position + 1}", Modifier.align(Alignment.TopStart).padding(3.dp))
                        Box(
                            Modifier.align(Alignment.TopEnd).size(23.dp).clip(CircleShape)
                                .background(Color.Black.copy(alpha = 0.65f))
                                .clickable(enabled = !importing, onClickLabel = stringResource(R.string.remove_media_at, position + 1)) {
                                    val remaining = ArrayList(selected)
                                    remaining.removeAt(position)
                                    onSelected(remaining)
                                },
                            contentAlignment = Alignment.Center,
                        ) { ConcatIcon(ConcatIcons.Close, size = 13.dp, label = stringResource(R.string.remove_media_at, position + 1)) }
                    }
                }
            }
        }
        Row(
            Modifier.fillMaxWidth().padding(vertical = 9.dp),
            horizontalArrangement = Arrangement.End,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (importing) CircularProgressIndicator(Modifier.padding(end = 10.dp).size(17.dp), strokeWidth = 2.dp)
            AccentButton(
                if (importing) stringResource(R.string.importing) else stringResource(R.string.next),
                onContinue,
                enabled = !importing && selected.isNotEmpty(),
            )
        }
    }
}

@Composable
private fun SelectionBadge(label: String, modifier: Modifier) {
    Box(
        modifier.clip(RoundedCornerShape(10.dp)).background(Color.Black.copy(alpha = 0.72f))
            .padding(horizontal = 5.dp, vertical = 2.dp),
    ) { Text(label, style = ConcatType.badge, color = Color.White) }
}

@Composable
private fun AssetImage(uri: Uri, modifier: Modifier) {
    val context = LocalContext.current
    val thumbnail by produceState<ImageBitmap?>(null, uri) {
        value = withContext(Dispatchers.IO) { thumbnailFor(context, uri)?.asImageBitmap() }
    }
    Box(modifier.background(ConcatColors.launchRaised), contentAlignment = Alignment.Center) {
        val bitmap = thumbnail
        if (bitmap != null) Image(bitmap, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else ConcatIcon(ConcatIcons.Image, tint = ConcatColors.fgMuted)
    }
}

private fun thumbnailFor(context: Context, uri: Uri): Bitmap? {
    val resolver = context.contentResolver
    val size = 240
    if (Build.VERSION.SDK_INT >= 29) {
        // Some document providers offer the source stream but no thumbnail endpoint.
        runCatching { resolver.loadThumbnail(uri, Size(size, size), null) }.getOrNull()?.let { return it }
    }
    return runCatching {
        if (resolver.getType(uri)?.startsWith("video/") == true) {
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(context, uri)
                if (Build.VERSION.SDK_INT >= 27) {
                    retriever.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, size, size)
                } else {
                    retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                }
            } finally {
                retriever.release()
            }
        } else {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            var sampleSize = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / sampleSize >= size * 2) sampleSize *= 2
            resolver.openInputStream(uri)?.use { stream ->
                BitmapFactory.decodeStream(stream, null, BitmapFactory.Options().apply { inSampleSize = sampleSize })
            }
        }
    }.getOrNull()
}

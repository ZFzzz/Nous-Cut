// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah

package app.concat.editor

import android.util.Log
import app.concat.editor.api.Commands
import app.concat.editor.api.ClipKind
import app.concat.editor.export.EXPORT_PRESETS
import app.concat.editor.export.ExportState
import java.io.File
import kotlin.math.abs
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * The export CI's emulators drive (scripts/ci/smoke-android.sh --export):
 * only in a build made with `-Psmoke=true`, and only when a clip named
 * `smoke-export.*` waits in the app's files folder or its media folder.
 * It makes a project, imports the clip, puts it on the timeline and exports
 * it through the same calls the screens make, then says how it ended in
 * the log under the tag the script reads.
 */
object Smoke {
    private const val TAG = "concat"
    private var ran = false

    /** Once a process, from the activity's first start. */
    fun run(app: ConcatApplication) {
        if (!BuildConfig.SMOKE || ran) return
        ran = true
        // Asking for the files folder makes it, which the script waits for.
        val files = app.getExternalFilesDir(null)
        val folders = listOfNotNull(files, app.externalMediaDirs.firstOrNull())
        val clip = folders.firstNotNullOfOrNull { folder ->
            folder.listFiles()?.firstOrNull { it.isFile && it.nameWithoutExtension == "smoke-export" }
        }
        if (clip == null) {
            Log.i(TAG, "smoke: no smoke-export clip in ${folders.joinToString()}; an ordinary launch")
            return
        }
        app.scope.launch {
            try {
                check(!app.api.engine.isFake) { "Smoke requires the native engine." }
                Log.i(TAG, "smoke: exporting ${clip.absolutePath}")
                val path = app.api.createProject(
                    app.projectsDir.absolutePath, "smoke-${System.currentTimeMillis()}", 720, 1280, 30,
                )
                val imported = app.api.import(path, clip.absolutePath)
                val media = imported.media.single { it.path == clip.absolutePath }
                val original = app.api.apply(path, Commands.addClipsInSequence(listOf(media.id), 0.0))
                val video = original.clips.single { it.kind == ClipKind.Video }
                check(video.duration >= 2.0) { "Use a video at least two seconds long." }
                val split = app.api.apply(path, Commands.splitClips(listOf(video.id), 1.0))
                val pieces = split.clips.filter { it.kind == ClipKind.Video }.sortedBy { it.start }
                check(pieces.size == 2 && abs(pieces.first().duration - 1.0) < 0.04)
                val trimmed = app.api.apply(path, Commands.removeClips(listOf(pieces.last().id)))
                check(abs(trimmed.duration - 1.0) < 0.04)
                check(app.api.undo(path).clips.count { it.kind == ClipKind.Video } == 2)
                check(abs(app.api.redo(path).duration - 1.0) < 0.04)
                app.api.save(path)
                app.api.close(path, save = true)
                check(abs(app.api.open(path).duration - 1.0) < 0.04)
                Log.i(TAG, "smoke: split, remove, undo, redo, save and reopen passed")
                app.exports.start(path, "smoke", 720, 1280, EXPORT_PRESETS.first()).getOrThrow()
                when (val end = app.exports.state.first { it is ExportState.Done || it is ExportState.Failed }) {
                    is ExportState.Done -> Log.i(TAG, "smoke: export finished: ${end.file} (${end.file.length()} bytes)")
                    is ExportState.Failed -> Log.e(TAG, "smoke: the export run failed: ${end.message}")
                    else -> Unit
                }
            } catch (error: Exception) {
                Log.e(TAG, "smoke: the export run failed: ${error.message}", error)
            }
        }
    }
}

// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 Jareer Abdullah

package app.concat.editor.ui.projects

import app.concat.editor.R
import android.app.Application
import android.content.Context
import android.graphics.BitmapFactory
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.webkit.CookieManager
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.concat.editor.api.Commands
import app.concat.editor.api.ProjectInfo
import app.concat.editor.concat
import app.concat.editor.export.ExportState
import app.concat.editor.ui.ai.EditModelClient
import java.io.File
import java.io.IOException
import java.net.URL
import javax.net.ssl.HttpsURLConnection
import java.util.UUID
import java.text.SimpleDateFormat
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import org.json.JSONArray

data class ReferenceJob(val id: String, val status: String, val detail: String, val path: String = "", val cuts: List<Double> = emptyList(), val input: String = "", val guidance: String = "")

data class ProjectCard(val info: ProjectInfo, val thumbnail: ImageBitmap?, val duration: Double?)

data class ProjectsUi(
    val projects: List<ProjectCard> = emptyList(),
    val recentlyDeleted: List<ProjectCard> = emptyList(),
    val loading: Boolean = true,
    val importing: Boolean = false,
    val changingDrafts: Boolean = false,
    val message: String? = null,
    val referenceJobs: List<ReferenceJob> = emptyList(),
)

class ProjectsViewModel(application: Application) : AndroidViewModel(application) {
    private val app = application.concat
    private val preferences = app.getSharedPreferences("nous-drafts", Context.MODE_PRIVATE)
    private val _ui = MutableStateFlow(ProjectsUi())
    val ui: StateFlow<ProjectsUi> = _ui

    init {
        val saved = runCatching { JSONArray(preferences.getString("referenceJobs", "[]")) }.getOrDefault(JSONArray())
        val jobs = (0 until saved.length()).mapNotNull { index ->
            saved.optJSONObject(index)?.let { item ->
                val status = item.optString("status")
                val cuts = item.optJSONArray("cuts") ?: JSONArray()
                ReferenceJob(item.optString("id"), if (status == "running") "failed" else status,
                    if (status == "running") "分析中断，请重新导入" else item.optString("detail"), item.optString("path"),
                    (0 until cuts.length()).map { cuts.optDouble(it) }.filter { it.isFinite() }, item.optString("input"), item.optString("guidance"))
            }
        }
        _ui.update { it.copy(referenceJobs = jobs) }
    }

    private fun updateReference(job: ReferenceJob) {
        val jobs = listOf(job) + _ui.value.referenceJobs.filterNot { it.id == job.id }
        _ui.update { it.copy(referenceJobs = jobs) }
        val saved = JSONArray()
        jobs.forEach { item -> saved.put(JSONObject().put("id", item.id).put("status", item.status)
            .put("detail", item.detail).put("path", item.path).put("cuts", JSONArray(item.cuts))
            .put("input", if (item.status == "failed") item.input else "").put("guidance", item.guidance)) }
        preferences.edit().putString("referenceJobs", saved.toString()).apply()
    }

    fun analyzeReference(uri: Uri?, link: String?, input: String = "", pageUrl: String? = null, onQueued: () -> Unit) {
        if (_ui.value.importing) return
        _ui.update { it.copy(importing = true) }
        val job = ReferenceJob(UUID.randomUUID().toString(), "running", "正在读取参考视频", input = input.take(5000))
        updateReference(job)
        onQueued()
        viewModelScope.launch {
            var temporary: File? = null
            try {
                temporary = withContext(Dispatchers.IO) {
                    val file = File.createTempFile("reference-", ".mp4", app.cacheDir)
                    try {
                        if (uri != null) {
                            val stream = app.contentResolver.openInputStream(uri) ?: throw IOException("无法读取相册视频")
                            stream.use { copyReference(it, file) }
                        } else downloadReference(link!!, pageUrl, file)
                        file
                    } catch (error: Exception) { file.delete(); throw error }
                }
                updateReference(job.copy(detail = "正在检测画面变化"))
                val cuts = withContext(Dispatchers.IO) { detectReferenceCuts(temporary!!) }
                val timestamp = SimpleDateFormat("MM-dd HH-mm-ss-SSS", Locale.ROOT).format(System.currentTimeMillis())
                val created = app.api.createProject(app.projectsDir.absolutePath, "参考视频 $timestamp", 1080, 1920, 30)
                var saved = false
                try {
                    val importedFile = withContext(Dispatchers.IO) {
                        File(created, "imports").apply { mkdirs() }.resolve("reference.mp4").also { temporary!!.copyTo(it) }
                    }
                    val media = app.api.import(created, importedFile.absolutePath)
                    val id = media.createdId ?: media.media.firstOrNull { it.path == importedFile.absolutePath }?.id
                        ?: throw IOException("无法读取参考视频")
                    val source = media.media.firstOrNull { it.id == id }
                    if (source != null && source.width > 0 && source.height > 0) {
                        val probe = app.api.request(JSONObject().put("method", "media.probe").put("path", importedFile.absolutePath)) as? JSONObject
                        val video = probe?.optJSONObject("video")
                        val fraction = video?.optString("frameRateFraction")?.split("/")
                        val numerator = fraction?.getOrNull(0)?.toLongOrNull()?.takeIf { it > 0 }
                        val denominator = fraction?.getOrNull(1)?.toLongOrNull()?.takeIf { it > 0 }
                        app.api.setVideo(created, video?.optInt("width")?.takeIf { it > 0 } ?: source.width,
                            video?.optInt("height")?.takeIf { it > 0 } ?: source.height,
                            if (denominator != null) numerator ?: media.rateNum else media.rateNum,
                            if (numerator != null) denominator ?: media.rateDen else media.rateDen)
                    }
                    var view = app.api.apply(created, Commands.addClipsInSequence(listOf(id), 0.0))
                    if (view.clips.isEmpty()) throw IOException("时间线没有可用视频")
                    for (cut in cuts) {
                        val clip = view.clips.firstOrNull { it.mediaId == id && cut > it.start + 0.05 && cut < it.end - 0.05 } ?: continue
                        view = app.api.apply(created, Commands.splitClips(listOf(clip.id), cut))
                    }
                    val actualCuts = view.clips.filter { it.mediaId == id }.map { it.start }.filter { it > 0 }.sorted()
                    val duration = view.duration
                    app.api.close(created, save = true)
                    saved = true
                    var guidance = ""
                    var guidanceFailed = false
                    val config = app.editModel.config.value
                    if (config.ready) {
                        updateReference(job.copy(detail = "正在生成剪辑建议"))
                        try {
                            val evidence = JSONObject().put("duration", duration).put("cuts", JSONArray(actualCuts.take(60)))
                                .put("method", "每半秒采样画面变化，时间为估计值")
                            val messages = JSONArray()
                                .put(JSONObject().put("role", "system").put("content", "根据提供的视频时长和估计切点给出简短的剪辑和素材替换建议。没有画面或语义证据，不能猜测视频内容。不要修改切点。只输出 JSON 对象，格式为 {\"summary\":\"建议\",\"scenes\":[{\"index\":1,\"guidance\":\"建议\"}]}。"))
                                .put(JSONObject().put("role", "user").put("content", evidence.toString()))
                            val result = EditModelClient.complete(config, messages)
                            val summary = result.opt("summary") as? String ?: throw IOException("模型建议格式无效")
                            val scenes = result.opt("scenes") as? JSONArray ?: throw IOException("模型建议格式无效")
                            if (scenes.length() > 60) throw IOException("模型建议格式无效")
                            val rows = (0 until scenes.length()).map { index ->
                                val item = scenes.optJSONObject(index) ?: throw IOException("模型建议格式无效")
                                val number = item.opt("index") as? Number ?: throw IOException("模型建议格式无效")
                                val value = number.toInt()
                                val advice = item.opt("guidance") as? String ?: throw IOException("模型建议格式无效")
                                if (number.toDouble() != value.toDouble() || value !in 1..(actualCuts.size + 1)) throw IOException("模型建议格式无效")
                                "镜头 $value · " + advice.take(500)
                            }
                            guidance = (listOf(summary.take(1000)) + rows).joinToString("\n")
                        } catch (error: CancellationException) { throw error }
                        catch (_: Exception) { guidanceFailed = true }
                    }
                    val detail = "画面变化检测完成 · " + (actualCuts.size + 1) + " 段" + if (guidanceFailed) " · AI 建议未生成" else ""
                    updateReference(job.copy(status = "done", detail = detail, path = created, cuts = actualCuts, input = "", guidance = guidance))
                } catch (error: Exception) {
                    if (!saved) withContext(NonCancellable + Dispatchers.IO) {
                        runCatching { app.api.close(created, save = false) }
                        File(created).deleteRecursively()
                    }
                    throw error
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                updateReference(job.copy(status = "failed", detail = error.localizedMessage ?: "分析失败，请重新导入"))
            } finally {
                temporary?.delete()
                _ui.update { it.copy(importing = false) }
            }
        }
    }

    private fun copyReference(input: java.io.InputStream, file: File) {
        file.outputStream().use { output ->
            val buffer = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > 160L * 1024 * 1024) throw IOException("参考视频超过 160 MB")
                output.write(buffer, 0, count)
            }
            if (total == 0L) throw IOException("参考视频为空")
        }
    }

    private fun downloadReference(link: String, pageUrl: String?, file: File) {
        var target = URL(link)
        val page = pageUrl?.let { runCatching { URL(it) }.getOrNull() }
        val origin = page?.takeIf { it.protocol == "https" && it.userInfo == null }?.let {
            URL(it.protocol, it.host, it.port, "/").toString()
        }
        for (redirect in 0..5) {
            if (target.protocol != "https" || target.userInfo != null) throw IOException("视频链接必须使用 HTTPS")
            val connection = target.openConnection() as HttpsURLConnection
            try {
                connection.connectTimeout = 15000
                connection.readTimeout = 30000
                connection.instanceFollowRedirects = false
                if (origin != null) {
                    CookieManager.getInstance().getCookie(target.toString())?.let { connection.setRequestProperty("Cookie", it) }
                    connection.setRequestProperty("Referer", origin)
                }
                val status = connection.responseCode
                if (status in 300..399) {
                    val location = connection.getHeaderField("Location") ?: throw IOException("视频链接重定向无效")
                    target = URL(target, location)
                    continue
                }
                if (status !in 200..299) throw IOException("视频下载失败 ($status)")
                val type = connection.contentType.orEmpty()
                if (!type.startsWith("video/") && !type.startsWith("application/octet-stream"))
                    throw IOException("链接没有返回视频，请使用直接视频链接或相册")
                connection.inputStream.use { copyReference(it, file) }
                return
            } finally { connection.disconnect() }
        }
        throw IOException("视频链接重定向过多")
    }

    private fun detectReferenceCuts(file: File): List<Double> {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
                ?: throw IOException("无法读取视频时长")
            if (duration <= 0 || duration > 300_000) throw IOException("请选择 5 分钟以内的视频")
            var previous: IntArray? = null
            val cuts = mutableListOf<Double>()
            var time = 0L
            while (time < duration) {
                val frame = (if (android.os.Build.VERSION.SDK_INT >= 27)
                    retriever.getScaledFrameAtTime(time * 1000, MediaMetadataRetriever.OPTION_CLOSEST, 32, 32)
                else retriever.getFrameAtTime(time * 1000, MediaMetadataRetriever.OPTION_CLOSEST))
                    ?: throw IOException("无法读取视频画面")
                val small = Bitmap.createScaledBitmap(frame, 32, 32, true)
                val pixels = IntArray(1024)
                small.getPixels(pixels, 0, 32, 0, 0, 32, 32)
                if (small !== frame) small.recycle()
                frame.recycle()
                previous?.let { prior ->
                    val delta = pixels.indices.sumOf { index ->
                        val a = pixels[index]; val b = prior[index]
                        kotlin.math.abs((a shr 16 and 255) - (b shr 16 and 255)) +
                            kotlin.math.abs((a shr 8 and 255) - (b shr 8 and 255)) + kotlin.math.abs((a and 255) - (b and 255))
                    }.toDouble() / (pixels.size * 3)
                    val seconds = time / 1000.0
                    if (delta >= 48 && (cuts.lastOrNull()?.let { seconds - it >= 1.0 } != false) && duration - time >= 500) cuts.add(seconds)
                }
                previous = pixels
                time += 500
            }
            return cuts
        } finally { retriever.release() }
    }


    fun reload() {
        viewModelScope.launch {
            try {
                refresh()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                _ui.update { it.copy(loading = false, message = "读取草稿失败：${error.localizedMessage}") }
            }
        }
    }

    private suspend fun refresh() {
        val recents = app.api.listProjects().associateBy { it.path }
        val cards = withContext(Dispatchers.IO) {
            val root = app.projectsDir.canonicalFile
            root.listFiles().orEmpty().mapNotNull { folder ->
                if (!folder.isDirectory || folder.canonicalFile.parentFile != root) return@mapNotNull null
                val info = recents[folder.absolutePath] ?: localProject(folder)
                info?.let(::card)
            }.sortedByDescending { it.info.openedAt }
        }
        val removed = deletedPaths()
        _ui.update { state ->
            state.copy(
                projects = cards.filterNot { it.info.path in removed },
                recentlyDeleted = cards.filter { it.info.path in removed },
                loading = false,
            )
        }
    }

    /** Engine recents are bounded. Older projects remain available in the drafts list. */
    private fun localProject(folder: File): ProjectInfo? = runCatching {
        val manifest = File(folder, "concat.json")
        val data = JSONObject(manifest.readText())
        val video = data.getJSONObject("video")
        ProjectInfo(
            path = folder.absolutePath,
            name = data.getString("name"),
            width = video.getInt("width"),
            height = video.getInt("height"),
            rateNum = video.optLong("rateNum", 30),
            rateDen = video.optLong("rateDen", 1),
            openedAt = manifest.lastModified(),
        )
    }.getOrNull()

    private fun card(info: ProjectInfo): ProjectCard {
        val folder = File(info.path)
        val thumbnail = runCatching {
            val picture = File(folder, ".concat-thumb.png")
            if (picture.isFile) {
                BitmapFactory.decodeFile(
                    picture.absolutePath,
                    BitmapFactory.Options().apply { inSampleSize = 2 },
                )?.asImageBitmap()
            } else null
        }.getOrNull()
        val duration = runCatching {
            JSONObject(File(folder, ".concat-card.json").readText())
                .optDouble("duration").takeIf { it.isFinite() && it > 0 }
        }.getOrNull()
        return ProjectCard(info, thumbnail, duration)
    }

    /** Builds a complete first timeline before handing its session to the editor. */
    fun createFromMedia(uris: List<Uri>, onOpen: (String) -> Unit) {
        if (uris.isEmpty() || _ui.value.importing) return
        _ui.update { it.copy(importing = true, message = null) }
        viewModelScope.launch {
            var path: String? = null
            try {
                val timestamp = SimpleDateFormat("MM-dd HH-mm-ss-SSS", Locale.ROOT)
                    .format(System.currentTimeMillis())
                val name = app.languages.text(R.string.new_project_name, timestamp)
                val created = app.api.createProject(app.projectsDir.absolutePath, name, 1080, 1920, 30)
                path = created
                val imported = linkedMapOf<Uri, String>()
                uris.distinct().forEachIndexed { index, uri ->
                    val file = withContext(Dispatchers.IO) { copyMedia(uri, File(created, "imports"), index + 1) }
                    val view = app.api.import(created, file.absolutePath)
                    val id = view.createdId ?: view.media.firstOrNull { it.path == file.absolutePath }?.id
                        ?: throw IOException("无法读取 ${file.name}")
                    imported[uri] = id
                    if (index == 0) {
                        val media = view.media.firstOrNull { it.id == id }
                        if (media != null && media.width > 0 && media.height > 0) {
                            val frame = when {
                                media.width > media.height -> 1920 to 1080
                                media.width == media.height -> 1080 to 1080
                                else -> 1080 to 1920
                            }
                            if (frame.first != view.width || frame.second != view.height) {
                                app.api.setVideo(created, frame.first, frame.second, view.rateNum, view.rateDen)
                            }
                        }
                    }
                }
                val view = app.api.apply(created, Commands.addClipsInSequence(uris.map(imported::getValue), 0.0))
                if (view.clips.isEmpty()) throw IOException("时间线没有可用素材")
                // Opening a fresh session gives undo a baseline after the first import.
                app.api.close(created, save = true)
                path = null
                onOpen(created)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                _ui.update { it.copy(message = "导入失败：${error.localizedMessage ?: "请检查素材后重试"}") }
            } finally {
                path?.let { failed ->
                    withContext(NonCancellable + Dispatchers.IO) {
                        // Close releases the session before deleting its incomplete project folder.
                        runCatching { app.api.close(failed, save = false) }
                        File(failed).deleteRecursively()
                    }
                }
                _ui.update { it.copy(importing = false) }
            }
        }
    }

    private fun copyMedia(uri: Uri, directory: File, index: Int): File {
        val resolver = app.contentResolver
        val sourceName = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
        val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(resolver.getType(uri))
        val safeName = sourceName?.substringAfterLast('/')?.replace('\\', '_')?.takeIf { it.isNotBlank() }
            ?: "素材." + (extension ?: "mp4")
        val completeName = if (File(safeName).extension.isBlank() && extension != null) "$safeName.$extension" else safeName
        directory.mkdirs()
        val target = File(directory, "$index-$completeName")
        val stream = resolver.openInputStream(uri) ?: throw IOException("无法打开 $safeName")
        stream.use { input -> target.outputStream().use { output -> input.copyTo(output) } }
        if (target.length() == 0L) throw IOException("$safeName 内容为空")
        return target
    }

    private fun deletedPaths(): Set<String> = preferences.getStringSet("deleted", emptySet()).orEmpty().toSet()

    fun trash(paths: Set<String>) = changeDrafts {
        storeDeletedPaths(deletedPaths() + paths)
    }

    fun restore(paths: Set<String>) = changeDrafts {
        storeDeletedPaths(deletedPaths() - paths)
    }

    fun purge(paths: Set<String>) = changeDrafts {
        check(app.exports.state.value !is ExportState.Running) { "导出完成后可永久删除草稿" }
        paths.intersect(deletedPaths()).forEach { path ->
            val directory = File(path).canonicalFile
            check(directory.parentFile == app.projectsDir.canonicalFile) { "该草稿不在应用目录中" }
            withContext(Dispatchers.IO) {
                if (!directory.deleteRecursively()) throw IOException("无法删除 ${directory.name}")
            }
            storeDeletedPaths(deletedPaths() - path)
        }
    }

    private suspend fun storeDeletedPaths(paths: Set<String>) {
        withContext(Dispatchers.IO) {
            check(preferences.edit().putStringSet("deleted", paths).commit()) { "无法更新草稿箱" }
        }
    }

    private fun changeDrafts(change: suspend () -> Unit) {
        if (_ui.value.changingDrafts) return
        _ui.update { it.copy(changingDrafts = true, message = null) }
        viewModelScope.launch {
            try {
                change()
                refresh()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                _ui.update { it.copy(message = error.localizedMessage ?: "无法更新草稿") }
            } finally {
                _ui.update { it.copy(changingDrafts = false) }
            }
        }
    }

    fun dismissMessage() = _ui.update { it.copy(message = null) }
}

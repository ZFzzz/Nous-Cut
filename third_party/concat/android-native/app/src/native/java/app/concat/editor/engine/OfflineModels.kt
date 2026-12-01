// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.engine

import android.content.res.AssetManager
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject

/** Installs a packaged Whisper model when transcription first needs a file path. */
internal class OfflineModels(private val assets: AssetManager, private val data: File) {
    private data class Model(val path: String, val bytes: Long, val sha256: String)

    private val models: Map<String, Model> by lazy {
        val manifest = try {
            assets.open("models/manifest.json").bufferedReader().use { JSONArray(it.readText()) }
        } catch (_: FileNotFoundException) {
            JSONArray()
        }
        buildMap {
            repeat(manifest.length()) { index ->
                val entry = manifest.getJSONObject(index)
                val path = entry.getString("path")
                val id = Regex("""whisper-models/ggml-([a-z]+(?:\.en)?)\.bin""").matchEntire(path)
                    ?.groupValues?.get(1) ?: error("内置字幕模型路径无效")
                put(id, Model(path, entry.getLong("bytes"), entry.getString("sha256")))
            }
        }
    }

    fun markAvailable(reply: String): String {
        if (models.isEmpty()) return reply
        val response = JSONObject(reply)
        val transcribers = response.optJSONObject("result")?.optJSONArray("transcribers") ?: return reply
        repeat(transcribers.length()) { index ->
            val entry = transcribers.getJSONObject(index)
            if (entry.getString("id") in models) {
                entry.put("downloaded", true)
                entry.put("bundled", true)
            }
        }
        return response.toString()
    }

    @Synchronized
    fun installForTranscription(id: String) {
        val model = models[id] ?: return
        val target = File(data, model.path)
        if (target.isFile && target.length() == model.bytes) return
        val folder = target.parentFile ?: throw IOException("字幕模型目录不可用")
        if (!folder.isDirectory && !folder.mkdirs()) throw IOException("无法创建字幕模型目录")
        if (folder.usableSpace < model.bytes) throw IOException("储存空间不足，无法准备内置字幕模型")
        val staged = File(folder, "${target.name}.bundled-part")
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            assets.open("models/${model.path}").use { input ->
                staged.outputStream().buffered().use { output ->
                    val chunk = ByteArray(128 * 1024)
                    while (true) {
                        val count = input.read(chunk)
                        if (count == -1) break
                        digest.update(chunk, 0, count)
                        output.write(chunk, 0, count)
                    }
                }
            }
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            if (staged.length() != model.bytes || actual != model.sha256) {
                throw IOException("内置字幕模型校验失败")
            }
            if (!staged.renameTo(target)) throw IOException("无法安装内置字幕模型")
        } finally {
            staged.delete()
        }
    }
}

// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.ai

import android.util.AtomicFile
import java.io.File
import org.json.JSONArray
import org.json.JSONObject

internal class ConversationLog(draft: String) {
    private val file = AtomicFile(File(draft, ".nous-conversation.json"))

    fun read(): List<EditMessage> {
        val messages = try {
            file.openRead().use { stream ->
                if (stream.channel.size() > 512_000) return emptyList()
                JSONArray(stream.bufferedReader().readText())
            }
        } catch (_: Exception) {
            return emptyList()
        }
        return (maxOf(0, messages.length() - LIMIT) until messages.length()).mapNotNull { index ->
            val item = messages.optJSONObject(index) ?: return@mapNotNull null
            val text = item.optString("text").take(1200)
            if (text.isBlank()) null else EditMessage(item.optBoolean("user"), text)
        }
    }

    fun write(messages: List<EditMessage>) {
        val json = JSONArray()
        messages.takeLast(LIMIT).forEach {
            json.put(JSONObject().put("user", it.user).put("text", it.text))
        }
        val stream = file.startWrite()
        try {
            stream.write(json.toString().toByteArray(Charsets.UTF_8))
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
    }

    companion object {
        const val LIMIT = 80
    }
}

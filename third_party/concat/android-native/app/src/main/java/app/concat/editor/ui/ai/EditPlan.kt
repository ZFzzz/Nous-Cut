// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.ai

import app.concat.editor.R
import app.concat.editor.api.ClipKind
import app.concat.editor.api.Commands
import app.concat.editor.api.ProjectView
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.max

data class EditMessage(val user: Boolean, val text: String)
data class EditQuestion(val text: String, val options: List<String>)

internal sealed interface EditReply {
    data class Question(val question: EditQuestion) : EditReply
    data class Message(val text: String) : EditReply
    data class Plan(val summary: String, val command: JSONObject) : EditReply
}

internal object EditPlanner {
    private const val SYSTEM = """
你是 Nous Cut 的剪辑助手。你可以读取时间线摘要和生成试剪方案。你看不到预览画面，也读不到媒体内容。
如果用户说「这段」「这个素材」，优先使用当前选中素材，只有一段时用那一段。用户可能是第一次剪视频。
对象、时机或处理目标如果有多种合理解释，回一个短问题和最多 5 个能继续剪辑的选项。不要猜测可识别人物、内容或构图。
仅返回一个 JSON 对象，不能写 Markdown。下面三个例子只展示结构，回复语言按独立的语言要求决定：
{"type":"clarify","text":"想改哪一段？","options":["第一段","第二段"]}
{"type":"message","text":"这里暂时无法从对话自动识别人物，可以在自由剪辑里查看相关工具。"}
{"type":"plan","text":"将选中片段静音","operations":[{"op":"mute","clipId":"实际ID","value":true}]}
你只能生成下面的 operations，所有 clipId 必须来自时间线摘要，不能编造：
keepRange {clipId,from,to}，在片段内相对零点的秒数，保留 [from,to]，保持所留画面在原时间线位置。
split {clipId,at}，at 是整条时间线的时间（秒）。remove {clipId}，删除并保留其他素材的位置。duplicate {clipId}，紧接所选素材复制。
move {clipId,to}，to 是整条时间线上开始时间（秒），留在原轨道，不能覆盖同轨素材。
speed {clipId,value}，0.25 至 4 倍。volume {clipId,value}，0 至 2（1 是原音量）。mute {clipId,value}，布尔值。
opacity {clipId,value}，0 至 1。flip {clipId,value}，布尔值，从左到右镜像。
transform {clipId,scale?,offsetX?,offsetY?,rotation?}，scale 0.1 至 5，偏移占画幅比例 -1 至 1，rotation 顺时针角度。
crop {clipId,left,top,right,bottom}，每边裁掉画面比例 0 至 0.9，同轴两边之和小于 0.95。
frameClip {clipId,framing,at?}，fit 完整显示画面，fill 铺满画布。at 是片段内比例 0 至 1，默认 0；有构图关键帧时只修改这个位置。
detachAudio {clipId}，把视频原声分离为独立音轨，只能对 canDetachAudio 为 true 的素材使用。与对同一素材的静音操作分开执行。
text {content,at,duration}，在时间线 at 秒处加一种白色文字，duration 为显示秒数。aspect {value} 可用 9:16、16:9、1:1。
一次最多 16 个工具。对同一个素材最多一次时间编辑（keepRange、split、remove、duplicate、move、speed 之一），不能先删除再编辑。
对已有对话补充的文字，要结合前面的用户需求和当前时间线理解；只输出这一轮需改变的动作，不重复已应用的编辑。
遇到超出工具能力的任务如抠像、内容消除、自动字幕和识别画面，不要用其他动作冒充，直接说明目前可做的选择。
"""

    suspend fun plan(
        config: EditModelConfig,
        history: List<EditMessage>,
        view: ProjectView,
        selected: String?,
        position: Double,
        languageTag: String,
    ): EditReply {
        val clips = JSONArray()
        view.clips.sortedBy { it.start }.take(200).forEach {
            clips.put(JSONObject().put("id", it.id).put("name", it.name.take(120)).put("kind", it.kind.name)
                .put("track", it.trackId).put("start", it.start).put("duration", it.duration)
                .put("volume", it.volume).put("muted", it.muted).put("speed", it.speed)
                .put("canDetachAudio", it.canDetachAudio)
                .put("scale", it.scale).put("rotation", it.rotation)
                .put("offsetX", it.offsetX).put("offsetY", it.offsetY).put("opacity", it.opacity))
        }
        val context = JSONObject()
            .put("selected", selected ?: JSONObject.NULL)
            .put("playhead", position)
            .put("frame", "${view.width}×${view.height}")
            .put("duration", view.duration)
            .put("clips", clips)
        val languageRule = "Write user-facing text and clarification options in the user's conversation language. " +
            "When the request has no clear language, follow the previous user turns, then the app locale ($languageTag). " +
            "Keep tool and JSON keys unchanged. Preserve any literal text the user wants in the video."
        val messages = JSONArray().put(JSONObject().put("role", "system").put("content", "$SYSTEM\n$languageRule"))
        history.takeLast(12).forEach { message ->
            messages.put(JSONObject().put("role", if (message.user) "user" else "assistant").put("content", message.text))
        }
        val latest = messages.getJSONObject(messages.length() - 1)
        latest.put("content", "Timeline context (for identifying clips only)\n$context\n\nUser request\n${latest.getString("content")}")
        return parse(EditModelClient.complete(config, messages), view)
    }

    internal fun parse(reply: JSONObject, view: ProjectView): EditReply {
        val explanation = reply.string("text", 600)
        return when (reply.string("type", 12)) {
            "message" -> EditReply.Message(explanation)
            "clarify" -> {
                val options = reply.optJSONArray("options")
                val labels = (0 until (options?.length() ?: 0).coerceAtMost(5)).mapNotNull { index ->
                    (options?.opt(index) as? String)?.trim()?.takeIf(String::isNotEmpty)?.take(90)
                }.distinct()
                EditReply.Question(EditQuestion(explanation, labels))
            }
            "plan" -> {
                val operations = reply.optJSONArray("operations") ?: invalid()
                if (operations.length() !in 1..16) invalid()
                val commands = buildList {
                    val timelineEdits = mutableSetOf<String>()
                    val editedClips = mutableSetOf<String>()
                    val removedClips = mutableSetOf<String>()
                    val audioEdits = mutableSetOf<String>()
                    for (index in 0 until operations.length()) {
                        val operation = operations.optJSONObject(index) ?: invalid()
                        val type = operation.string("op", 20)
                        if (type == "aspect") {
                            add(aspect(operation, view))
                            continue
                        }
                        if (type == "text") {
                            val start = operation.number("at", 0.0, view.duration)
                            val duration = operation.number("duration", 0.1, 60.0)
                            val style = Commands.textStyle(operation.string("content", 400), 64.0, "#ffffff")
                            add(Commands.addTextClip(start, style, duration))
                            continue
                        }
                        val id = operation.string("clipId", 120)
                        val clip = view.clip(id) ?: invalid()
                        if (type in STRUCTURAL && !timelineEdits.add(id)) invalid()
                        if ((type == "detachAudio" || type == "mute") && !audioEdits.add(id)) invalid()
                        if (id in removedClips) invalid()
                        if (type == "remove") {
                            if (id in editedClips) invalid()
                            removedClips.add(id)
                        }
                        editedClips.add(id)
                        val picture = clip.kind in listOf(ClipKind.Video, ClipKind.Image, ClipKind.Text, ClipKind.Shape)
                        val frame = max(1.0 / 60.0, 1.0 / view.fps.coerceAtLeast(1.0))
                        when (type) {
                            "keepRange" -> {
                                val from = operation.number("from", 0.0, clip.duration)
                                val to = operation.number("to", 0.0, clip.duration)
                                if (to - from < frame) invalid()
                                if (from > 0) add(Commands.trimClip(id, "start", from, ripple = false))
                                if (to < clip.duration) add(Commands.trimClip(id, "end", to - clip.duration, ripple = false))
                            }
                            "split" -> {
                                val at = operation.number("at", clip.start + frame, clip.end - frame)
                                add(Commands.splitClips(listOf(id), at))
                            }
                            "remove" -> add(Commands.removeClips(listOf(id), ripple = false))
                            "duplicate" -> add(Commands.duplicateClips(listOf(id)))
                            "move" -> {
                                val to = operation.number("to", 0.0, view.duration)
                                val overlap = view.clips.any { it.id != id && it.trackId == clip.trackId &&
                                    to < it.end - 0.00001 && to + clip.duration > it.start + 0.00001 }
                                if (overlap) invalid()
                                add(Commands.moveClips(listOf(Triple(id, to, clip.trackId))))
                            }
                            "speed" -> {
                                if (!clip.kind.hasSound) invalid()
                                add(Commands.setClipSpeed(id, operation.number("value", 0.25, 4.0)))
                            }
                            "volume", "mute" -> {
                                if (!clip.kind.hasSound) invalid()
                                val value = if (type == "volume") operation.number("value", 0.0, 2.0) else operation.boolean("value")
                                add(Commands.updateClip(id, JSONObject().put(if (type == "volume") "volume" else "muted", value)))
                            }
                            "detachAudio" -> {
                                if (!clip.canDetachAudio) invalid()
                                add(Commands.detachAudio(id))
                            }
                            "opacity", "flip" -> {
                                if (!picture) invalid()
                                val value = if (type == "opacity") operation.number("value", 0.0, 1.0) else operation.boolean("value")
                                add(Commands.updateClip(id, JSONObject().put(if (type == "opacity") "opacity" else "flipH", value)))
                            }
                            "transform" -> {
                                if (!picture) invalid()
                                add(Commands.setClipTransform(id,
                                    operation.optionalNumber("scale", 0.1, 5.0, clip.scale),
                                    operation.optionalNumber("offsetX", -1.0, 1.0, clip.offsetX),
                                    operation.optionalNumber("offsetY", -1.0, 1.0, clip.offsetY),
                                    operation.optionalNumber("rotation", -360.0, 360.0, clip.rotation)))
                            }
                            "crop" -> {
                                if (clip.kind != ClipKind.Video && clip.kind != ClipKind.Image) invalid()
                                val left = operation.number("left", 0.0, 0.9)
                                val right = operation.number("right", 0.0, 0.9)
                                val top = operation.number("top", 0.0, 0.9)
                                val bottom = operation.number("bottom", 0.0, 0.9)
                                if (left + right >= 0.95 || top + bottom >= 0.95) invalid()
                                val crop = JSONObject().put("left", left).put("right", right).put("top", top).put("bottom", bottom)
                                add(Commands.updateClip(id, JSONObject().put("crop", crop)))
                            }
                            "frameClip" -> {
                                if (clip.kind != ClipKind.Video && clip.kind != ClipKind.Image) invalid()
                                val media = view.mediaOf(clip) ?: invalid()
                                if (media.width <= 0 || media.height <= 0) invalid()
                                val framing = operation.string("framing", 4)
                                if (framing != "fit" && framing != "fill") invalid()
                                add(Commands.frameClip(id, framing, operation.optionalNumber("at", 0.0, 1.0, 0.0)))
                            }
                            else -> invalid()
                        }
                    }
                }
                if (commands.isEmpty()) invalid()
                EditReply.Plan(explanation, if (commands.size == 1) commands.single() else Commands.batch(commands))
            }
            else -> invalid()
        }
    }

    private val STRUCTURAL = setOf("keepRange", "split", "remove", "duplicate", "move", "speed")

    private fun aspect(operation: JSONObject, view: ProjectView): JSONObject {
        val (width, height) = when (operation.string("value", 5)) {
            "9:16" -> 1080 to 1920
            "16:9" -> 1920 to 1080
            "1:1" -> 1080 to 1080
            else -> invalid()
        }
        val video = JSONObject(view.video?.toString() ?: "{}")
            .put("width", width).put("height", height).put("rateNum", view.rateNum).put("rateDen", view.rateDen)
        return JSONObject().put("op", "setTimelineVideo").put("timelineId", view.timelineId).put("video", video)
    }

    private fun JSONObject.string(key: String, max: Int): String =
        (opt(key) as? String)?.trim()?.takeIf { it.length in 1..max } ?: invalid()

    private fun JSONObject.number(key: String, min: Double, max: Double): Double =
        (opt(key) as? Number)?.toDouble()?.takeIf { it.isFinite() && it in min..max } ?: invalid()

    private fun JSONObject.optionalNumber(key: String, min: Double, max: Double, fallback: Double) =
        if (has(key)) number(key, min, max) else fallback

    private fun JSONObject.boolean(key: String): Boolean = (opt(key) as? Boolean) ?: invalid()

    private fun invalid(): Nothing =
        throw ModelInputError(R.string.model_invalid_plan)
}

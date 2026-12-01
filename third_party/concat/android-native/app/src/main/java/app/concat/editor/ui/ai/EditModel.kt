// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui.ai

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import app.concat.editor.R
import java.io.File
import java.io.IOException
import java.net.URI
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal class ModelInputError(val stringId: Int) : IllegalArgumentException()

internal class ModelServiceError(val stringId: Int, vararg val arguments: Any) : IOException()

class EditModelConfig(val endpoint: String, val apiKey: String, val model: String) {
    val ready get() = apiKey.isNotBlank() && model.isNotBlank()

    fun baseUrl(): String {
        val uri = runCatching { URI(endpoint.trim()) }.getOrNull()
        if (!uri?.scheme.equals("https", true) || uri?.host == null ||
            uri.userInfo != null || uri.rawQuery != null || uri.rawFragment != null) {
            throw ModelInputError(R.string.model_invalid_endpoint)
        }
        return endpoint.trim().trimEnd('/').removeSuffix("/chat/completions").removeSuffix("/models")
    }
}

class EditModelStore(context: Context) {
    private val configFile = AtomicFile(File(context.noBackupFilesDir, "edit-model.json"))
    private val _config = MutableStateFlow(load())
    val config: StateFlow<EditModelConfig> = _config

    suspend fun save(config: EditModelConfig) = withContext(Dispatchers.IO) {
        val endpoint = config.baseUrl()
        val key = config.apiKey.trim()
        val model = config.model.trim()
        if (key.isEmpty() || key.any(Char::isISOControl)) throw ModelInputError(R.string.model_invalid_key)
        if (model.isEmpty()) throw ModelInputError(R.string.model_invalid_name)
        val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, secret()) }
        val json = JSONObject()
            .put("endpoint", endpoint)
            .put("model", model)
            .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("key", Base64.encodeToString(cipher.doFinal(key.toByteArray()), Base64.NO_WRAP))
        val stream = configFile.startWrite()
        try {
            stream.write(json.toString().toByteArray())
            configFile.finishWrite(stream)
        } catch (error: Exception) {
            configFile.failWrite(stream)
            throw error
        }
        _config.value = EditModelConfig(endpoint, key, model)
    }

    private fun load(): EditModelConfig = runCatching {
        val json = JSONObject(configFile.readFully().toString(Charsets.UTF_8))
        val iv = Base64.decode(json.getString("iv"), Base64.DEFAULT)
        val cipher = Cipher.getInstance(CIPHER).apply {
            init(Cipher.DECRYPT_MODE, secret(), GCMParameterSpec(128, iv))
        }
        val key = cipher.doFinal(Base64.decode(json.getString("key"), Base64.DEFAULT)).toString(Charsets.UTF_8)
        EditModelConfig(json.getString("endpoint"), key, json.getString("model"))
    }.getOrElse { EditModelConfig("", "", "") }

    private fun secret(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val builder = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(builder.build())
            generateKey()
        }
    }

    private companion object {
        const val ALIAS = "nous-cut-edit-model"
        const val CIPHER = "AES/GCM/NoPadding"
    }
}

internal object EditModelClient {
    suspend fun models(config: EditModelConfig): List<String> {
        val data = request(config, "/models").optJSONArray("data") ?: return emptyList()
        return (0 until data.length()).mapNotNull { index ->
            data.optJSONObject(index)?.optString("id")?.takeIf(String::isNotBlank)
        }.distinct()
    }

    suspend fun complete(config: EditModelConfig, messages: JSONArray): JSONObject {
        val body = JSONObject()
            .put("model", config.model)
            .put("messages", messages)
            .put("stream", false)
        val result = request(config, "/chat/completions", body)
        val content = result.optJSONArray("choices")?.optJSONObject(0)?.optJSONObject("message")
            ?.optString("content")?.trim().orEmpty()
        if (content.isEmpty()) throw ModelServiceError(R.string.model_empty_plan)
        return try {
            JSONObject(content.removePrefix("```json").removePrefix("```").removeSuffix("```").trim())
        } catch (_: Exception) {
            throw ModelServiceError(R.string.model_invalid_response)
        }
    }

    private suspend fun request(config: EditModelConfig, route: String, body: JSONObject? = null): JSONObject {
        val url = URI.create(config.baseUrl() + route).toURL()
        val key = config.apiKey.trim()
        if (key.isEmpty() || key.any(Char::isISOControl)) throw ModelInputError(R.string.model_invalid_key)
        return suspendCancellableCoroutine { continuation ->
            val connection = url.openConnection() as HttpsURLConnection
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 90_000
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("Authorization", "Bearer $key")
            continuation.invokeOnCancellation { connection.disconnect() }
            Dispatchers.IO.dispatch(continuation.context, Runnable {
                if (!continuation.isActive) return@Runnable
                try {
                    if (body != null) {
                        connection.requestMethod = "POST"
                        connection.doOutput = true
                        connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                        connection.outputStream.use { it.write(body.toString().toByteArray()) }
                    }
                    val code = connection.responseCode
                    if (code !in 200..299) {
                        throw when (code) {
                            401, 403 -> ModelServiceError(R.string.model_auth_failed)
                            404 -> ModelServiceError(R.string.model_not_found)
                            429 -> ModelServiceError(R.string.model_rate_limit)
                            else -> ModelServiceError(R.string.model_http_error, code)
                        }
                    }
                    val content = connection.inputStream.bufferedReader().use { reader ->
                        val buffer = CharArray(8192)
                        val result = StringBuilder()
                        while (true) {
                            val count = reader.read(buffer)
                            if (count < 0) break
                            if (result.length + count > 1_000_000) throw ModelServiceError(R.string.model_response_large)
                            result.append(buffer, 0, count)
                        }
                        result.toString()
                    }
                    continuation.resume(JSONObject(content))
                } catch (error: IOException) {
                    val failure = when (error) {
                        is ModelServiceError -> error
                        is java.net.SocketTimeoutException -> ModelServiceError(R.string.model_timeout)
                        is java.net.UnknownHostException -> ModelServiceError(R.string.model_network)
                        is javax.net.ssl.SSLException -> ModelServiceError(R.string.model_https)
                        else -> ModelServiceError(R.string.model_disconnected)
                    }
                    continuation.resumeWithException(failure)
                } catch (_: Exception) {
                    continuation.resumeWithException(ModelServiceError(R.string.model_unreadable))
                } finally {
                    connection.disconnect()
                }
            })
        }
    }
}

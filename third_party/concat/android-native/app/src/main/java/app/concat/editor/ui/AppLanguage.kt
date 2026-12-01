// SPDX-License-Identifier: AGPL-3.0-or-later

package app.concat.editor.ui

import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.os.LocaleList
import android.view.ContextThemeWrapper
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.concat.editor.R
import app.concat.editor.concat
import java.util.Locale
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

internal enum class AppLanguage(val tag: String, val title: String, val speechTag: String = tag) {
    SimplifiedChinese("zh-Hans", "简体中文", "zh-CN"),
    TraditionalChinese("zh-Hant", "繁體中文", "zh-TW"),
    English("en", "English"),
    Japanese("ja", "日本語", "ja-JP"),
    Korean("ko", "한국어", "ko-KR"),
    Spanish("es", "Español"),
    BrazilianPortuguese("pt-BR", "Português (Brasil)");

    val locale: Locale get() = Locale.forLanguageTag(tag)

    companion object {
        fun system(locales: LocaleList): AppLanguage {
            for (index in 0 until locales.size()) {
                val locale = locales[index]
                val language = when (locale.language) {
                    "zh" -> when {
                        locale.script == "Hant" -> TraditionalChinese
                        locale.script == "Hans" -> SimplifiedChinese
                        locale.country in setOf("TW", "HK", "MO") -> TraditionalChinese
                        else -> SimplifiedChinese
                    }
                    else -> entries.firstOrNull { it.locale.language == locale.language }
                }
                if (language != null) return language
            }
            return English
        }
    }
}

internal class AppLanguageStore(private val context: Context) {
    private val preferences = context.getSharedPreferences("nous-language", Context.MODE_PRIVATE)
    private val current = MutableStateFlow(AppLanguage.entries.firstOrNull { it.tag == preferences.getString("locale", null) })
    val override = current.asStateFlow()

    fun choose(language: AppLanguage?) {
        preferences.edit().putString("locale", language?.tag).apply()
        current.value = language
    }

    fun text(id: Int, vararg args: Any): String {
        val language = override.value ?: AppLanguage.system(context.resources.configuration.locales)
        return context.inLanguage(language).getString(id, *args)
    }
}

private fun Context.inLanguage(language: AppLanguage): Context =
    createConfigurationContext(Configuration(resources.configuration).apply { setLocale(language.locale) })

internal val LocalAppLanguage = compositionLocalOf { AppLanguage.English }

private val LocalAppResources = compositionLocalOf<Resources?> { null }

@Composable
internal fun localizedStringResource(id: Int, vararg args: Any): String {
    val resources = LocalAppResources.current ?: LocalContext.current.resources
    return if (args.isEmpty()) resources.getString(id) else resources.getString(id, *args)
}

@Composable
internal fun LocalizedApp(content: @Composable () -> Unit) {
    val context = LocalContext.current
    val system = LocalConfiguration.current
    val override by context.concat.languages.override.collectAsStateWithLifecycle()
    val language = override ?: AppLanguage.system(system.locales)
    val localized = remember(context, system, language) {
        ContextThemeWrapper(context, 0).apply {
            applyOverrideConfiguration(Configuration().apply { setLocale(language.locale) })
        }
    }
    CompositionLocalProvider(
        LocalAppLanguage provides language,
        LocalAppResources provides localized.resources,
        LocalContext provides localized,
        LocalConfiguration provides localized.resources.configuration,
        content = content,
    )
}

@Composable
internal fun LanguageDialog(onDismiss: () -> Unit) {
    val store = LocalContext.current.concat.languages
    val selected by store.override.collectAsStateWithLifecycle()
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(localizedStringResource(R.string.language)) },
        text = {
            Column(Modifier.selectableGroup()) {
                (listOf(null) + AppLanguage.entries).forEach { language ->
                    Row(
                        Modifier.fillMaxWidth().selectable(selected == language, role = Role.RadioButton) {
                            store.choose(language)
                            onDismiss()
                        },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(selected = selected == language, onClick = null)
                        Text(language?.title ?: localizedStringResource(R.string.follow_system))
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(localizedStringResource(R.string.close)) } },
    )
}

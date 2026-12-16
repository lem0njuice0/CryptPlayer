package com.cryptplayer.android.data

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import com.cryptplayer.android.model.AppLanguage
import com.cryptplayer.android.model.BrowserViewMode
import com.cryptplayer.android.model.FavoriteEntry
import com.cryptplayer.android.model.FileSortField
import com.cryptplayer.android.model.PlaybackProgress
import com.cryptplayer.android.model.RemoteFile
import org.json.JSONArray
import org.json.JSONObject

/**
 * Hardware-backed encrypted storage (Android Keystore AES-256-GCM) for
 * rclone.conf, favorites, playback resume positions, and security settings.
 */
class SecureStorage(context: Context) {

    private val prefs: SharedPreferences

    init {
        val masterKey = MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()

        prefs = EncryptedSharedPreferences.create(
            context,
            "cryptplayer_secure_vault",
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        )
    }

    // --- rclone.conf & Selected Remote ---

    fun saveRcloneConfig(content: String) {
        prefs.edit().putString(KEY_RCLONE_CONF, content).apply()
    }

    fun loadRcloneConfig(): String? = prefs.getString(KEY_RCLONE_CONF, null)

    fun saveSelectedRemote(remoteName: String) {
        prefs.edit().putString(KEY_SELECTED_REMOTE, remoteName).apply()
    }

    fun loadSelectedRemote(): String? = prefs.getString(KEY_SELECTED_REMOTE, null)

    // --- Security & Power Preferences ---

    var appLanguage: AppLanguage
        get() = AppLanguage.fromCode(prefs.getString(KEY_APP_LANGUAGE, AppLanguage.EN.code))
        set(value) = prefs.edit().putString(KEY_APP_LANGUAGE, value.code).apply()

    var appLockEnabled: Boolean
        get() = prefs.getBoolean(KEY_APP_LOCK, false)
        set(value) = prefs.edit().putBoolean(KEY_APP_LOCK, value).apply()

    /** Grace period in seconds before re-locking after background (0 = immediate, 60 = 1m, 300 = 5m). */
    var lockGracePeriodSeconds: Int
        get() = prefs.getInt(KEY_LOCK_GRACE_SEC, 0)
        set(value) = prefs.edit().putInt(KEY_LOCK_GRACE_SEC, value).apply()

    /** When true, hides real decrypted filenames on notification / lock screen. */
    var hideLockScreenMetadata: Boolean
        get() = prefs.getBoolean(KEY_HIDE_METADATA, true)
        set(value) = prefs.edit().putBoolean(KEY_HIDE_METADATA, value).apply()

    var autoStopServerInBackground: Boolean
        get() = prefs.getBoolean(KEY_AUTO_STOP_BG, true)
        set(value) = prefs.edit().putBoolean(KEY_AUTO_STOP_BG, value).apply()

    /** Smart data & power saver on metered/cellular networks (ON by default). */
    var cellularDataSaverEnabled: Boolean
        get() = prefs.getBoolean(KEY_DATA_SAVER, true)
        set(value) = prefs.edit().putBoolean(KEY_DATA_SAVER, value).apply()

    /** Advanced read-only protection: OFF by default to protect encrypted backups. */
    var allowFileMutations: Boolean
        get() = prefs.getBoolean(KEY_ALLOW_MUTATIONS, false)
        set(value) = prefs.edit().putBoolean(KEY_ALLOW_MUTATIONS, value).apply()

    var vaultDefaultTTLHours: Int
        get() = prefs.getInt(KEY_VAULT_TTL_HOURS, 168)
        set(value) = prefs.edit().putInt(KEY_VAULT_TTL_HOURS, value).apply()

    fun loadVaultIndexJson(): String? = prefs.getString(KEY_VAULT_INDEX, null)

    fun saveVaultIndexJson(json: String?) {
        val editor = prefs.edit()
        if (json == null) editor.remove(KEY_VAULT_INDEX) else editor.putString(KEY_VAULT_INDEX, json)
        editor.apply()
    }

    var sortField: FileSortField
        get() = runCatching {
            FileSortField.valueOf(prefs.getString(KEY_SORT_FIELD, FileSortField.NAME.name) ?: FileSortField.NAME.name)
        }.getOrDefault(FileSortField.NAME)
        set(value) = prefs.edit().putString(KEY_SORT_FIELD, value.name).apply()

    var sortAscending: Boolean
        get() = prefs.getBoolean(KEY_SORT_ASC, true)
        set(value) = prefs.edit().putBoolean(KEY_SORT_ASC, value).apply()

    var viewMode: BrowserViewMode
        get() = runCatching {
            BrowserViewMode.valueOf(prefs.getString(KEY_VIEW_MODE, BrowserViewMode.LIST.name) ?: BrowserViewMode.LIST.name)
        }.getOrDefault(BrowserViewMode.LIST)
        set(value) = prefs.edit().putString(KEY_VIEW_MODE, value.name).apply()

    // --- Favorites (Encrypted) ---

    fun loadFavorites(): List<FavoriteEntry> {
        val raw = prefs.getString(KEY_FAVORITES, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    add(
                        FavoriteEntry(
                            remoteName = o.optString("remoteName"),
                            path = o.optString("path"),
                            name = o.optString("name"),
                            isDir = o.optBoolean("isDir"),
                            size = o.optLong("size"),
                            mimeType = o.optString("mimeType"),
                            modTime = o.optString("modTime")
                        )
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    fun saveFavorites(list: List<FavoriteEntry>) {
        val arr = JSONArray()
        for (e in list) {
            arr.put(
                JSONObject().apply {
                    put("remoteName", e.remoteName)
                    put("path", e.path)
                    put("name", e.name)
                    put("isDir", e.isDir)
                    put("size", e.size)
                    put("mimeType", e.mimeType)
                    put("modTime", e.modTime)
                }
            )
        }
        prefs.edit().putString(KEY_FAVORITES, arr.toString()).apply()
    }

    // --- Playback Resume Positions (Encrypted, max 200 LRU) ---

    fun loadPlaybackPositions(): Map<String, PlaybackProgress> {
        val raw = prefs.getString(KEY_RESUME_POSITIONS, null) ?: return emptyMap()
        return runCatching {
            val obj = JSONObject(raw)
            buildMap {
                val keys = obj.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    val v = obj.getJSONObject(k)
                    put(
                        k,
                        PlaybackProgress(
                            positionMs = v.optLong("pos"),
                            durationMs = v.optLong("dur"),
                            updatedAt = v.optLong("at")
                        )
                    )
                }
            }
        }.getOrDefault(emptyMap())
    }

    fun savePlaybackPositions(map: Map<String, PlaybackProgress>) {
        val trimmed = if (map.size > 200) {
            map.entries.sortedByDescending { it.value.updatedAt }.take(200).associate { it.key to it.value }
        } else {
            map
        }
        val obj = JSONObject()
        for ((k, v) in trimmed) {
            obj.put(
                k,
                JSONObject().apply {
                    put("pos", v.positionMs)
                    put("dur", v.durationMs)
                    put("at", v.updatedAt)
                }
            )
        }
        prefs.edit().putString(KEY_RESUME_POSITIONS, obj.toString()).apply()
    }

    fun wipeAllConfigAndHistory() {
        prefs.edit()
            .remove(KEY_RCLONE_CONF)
            .remove(KEY_SELECTED_REMOTE)
            .remove(KEY_FAVORITES)
            .remove(KEY_RESUME_POSITIONS)
            .apply()
    }

    companion object {
        private const val KEY_RCLONE_CONF = "rclone_conf"
        private const val KEY_SELECTED_REMOTE = "selected_remote"
        private const val KEY_APP_LANGUAGE = "app_language"
        private const val KEY_APP_LOCK = "app_lock"
        private const val KEY_LOCK_GRACE_SEC = "lock_grace_sec"
        private const val KEY_HIDE_METADATA = "hide_lock_screen_metadata"
        private const val KEY_AUTO_STOP_BG = "auto_stop_bg"
        private const val KEY_DATA_SAVER = "cellular_data_saver"
        private const val KEY_ALLOW_MUTATIONS = "allow_mutations"
        private const val KEY_VAULT_TTL_HOURS = "vault_ttl_hours"
        private const val KEY_VAULT_INDEX = "vault_index_json"
        private const val KEY_SORT_FIELD = "sort_field"
        private const val KEY_SORT_ASC = "sort_asc"
        private const val KEY_VIEW_MODE = "view_mode"
        private const val KEY_FAVORITES = "favorites_json"
        private const val KEY_RESUME_POSITIONS = "resume_positions_json"

        fun sortFiles(files: List<RemoteFile>, field: FileSortField, ascending: Boolean): List<RemoteFile> {
            val comparator = Comparator<RemoteFile> { a, b ->
                if (a.isDir != b.isDir) return@Comparator if (a.isDir) -1 else 1
                val cmp = when (field) {
                    FileSortField.NAME -> a.name.compareTo(b.name, ignoreCase = true)
                    FileSortField.SIZE -> a.size.compareTo(b.size)
                    FileSortField.MOD_TIME -> a.modTime.compareTo(b.modTime)
                    FileSortField.KIND -> a.fileExtension.compareTo(b.fileExtension, ignoreCase = true)
                }
                val resolved = if (cmp != 0) cmp else a.name.compareTo(b.name, ignoreCase = true)
                if (ascending) resolved else -resolved
            }
            return files.sortedWith(comparator)
        }
    }
}

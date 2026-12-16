package com.cryptplayer.android.data

import android.content.Context
import androidx.security.crypto.EncryptedFile
import androidx.security.crypto.MasterKey
import com.cryptplayer.android.model.L10n
import com.cryptplayer.android.model.RemoteFile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

data class OfflineVaultEntry(
    val remoteName: String,
    val path: String,
    val name: String,
    val size: Long,
    val localFileName: String,
    val savedAtMs: Long,
    val expiresAtMs: Long?
) {
    val id: String get() = "$remoteName|$path"
    val isExpired: Boolean get() = expiresAtMs != null && System.currentTimeMillis() >= expiresAtMs
}

/**
 * Hardware-backed AES-256-GCM encrypted offline cache using AndroidX EncryptedFile
 * (4KB streaming encryption, zero plaintext on disk, automatic TTL expiration).
 */
class OfflineVault(private val context: Context, private val storage: SecureStorage) {

    private val vaultDir = File(context.filesDir, "cryptplayer_offline_vault")
    private val masterKey: MasterKey by lazy {
        MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
    }

    fun loadEntries(): List<OfflineVaultEntry> {
        val raw = storage.loadVaultIndexJson() ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    val exp = if (o.has("expiresAtMs") && !o.isNull("expiresAtMs")) o.getLong("expiresAtMs") else null
                    add(
                        OfflineVaultEntry(
                            remoteName = o.optString("remoteName"),
                            path = o.optString("path"),
                            name = o.optString("name"),
                            size = o.optLong("size"),
                            localFileName = o.optString("localFileName"),
                            savedAtMs = o.optLong("savedAtMs"),
                            expiresAtMs = exp
                        )
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    private fun saveEntries(list: List<OfflineVaultEntry>) {
        val arr = JSONArray()
        for (e in list) {
            arr.put(
                JSONObject().apply {
                    put("remoteName", e.remoteName)
                    put("path", e.path)
                    put("name", e.name)
                    put("size", e.size)
                    put("localFileName", e.localFileName)
                    put("savedAtMs", e.savedAtMs)
                    if (e.expiresAtMs != null) put("expiresAtMs", e.expiresAtMs) else put("expiresAtMs", JSONObject.NULL)
                }
            )
        }
        storage.saveVaultIndexJson(arr.toString())
    }

    suspend fun saveOffline(
        file: RemoteFile,
        remoteName: String,
        streamUrl: String,
        ttlHours: Int
    ): List<OfflineVaultEntry> = withContext(Dispatchers.IO) {
        if (file.size > MAX_FILE_BYTES) {
            throw IllegalStateException(L10n.t("File size exceeds the offline vault limit (200 MB).", "オフライン保存の上限（200MB）を超えています。"))
        }
        if (!vaultDir.exists()) vaultDir.mkdirs()

        val encName = "${UUID.randomUUID()}.enc"
        val destFile = File(vaultDir, encName)

        val conn = URL(streamUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = 15_000
        conn.readTimeout = 60_000
        conn.useCaches = false

        var totalBytes = 0L
        try {
            if (conn.responseCode !in 200..299) {
                throw IllegalStateException(L10n.t("Failed to fetch data for offline storage (HTTP ${conn.responseCode})", "オフライン保存のデータ取得に失敗しました (HTTP ${conn.responseCode})"))
            }
            val encryptedFile = EncryptedFile.Builder(
                context,
                destFile,
                masterKey,
                EncryptedFile.FileEncryptionScheme.AES256_GCM_HKDF_4KB
            ).build()

            val buf = ByteArray(64 * 1024)
            conn.inputStream.use { input ->
                encryptedFile.openFileOutput().use { output ->
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        totalBytes += n
                        if (totalBytes > MAX_FILE_BYTES) {
                            throw IllegalStateException(L10n.t("File size exceeds the offline vault limit (200 MB).", "オフライン保存の上限（200MB）を超えています。"))
                        }
                        output.write(buf, 0, n)
                    }
                }
            }
        } catch (e: Exception) {
            destFile.delete()
            throw e
        } finally {
            conn.disconnect()
        }

        val current = removeItem(remoteName, file.path).toMutableList()
        val now = System.currentTimeMillis()
        val exp = if (ttlHours > 0) now + ttlHours * 3_600_000L else null
        current.add(
            0,
            OfflineVaultEntry(
                remoteName = remoteName,
                path = file.path,
                name = file.name,
                size = totalBytes,
                localFileName = encName,
                savedAtMs = now,
                expiresAtMs = exp
            )
        )
        saveEntries(current)
        current
    }

    suspend fun decryptBytes(remoteName: String, path: String, maxBytes: Long): ByteArray? = withContext(Dispatchers.IO) {
        val entries = loadEntries()
        val key = "$remoteName|$path"
        val entry = entries.firstOrNull { it.id == key } ?: return@withContext null
        if (entry.isExpired) {
            removeItem(remoteName, path)
            return@withContext null
        }
        val file = File(vaultDir, entry.localFileName)
        if (!file.exists()) {
            removeItem(remoteName, path)
            return@withContext null
        }

        val encryptedFile = EncryptedFile.Builder(
            context,
            file,
            masterKey,
            EncryptedFile.FileEncryptionScheme.AES256_GCM_HKDF_4KB
        ).build()

        val out = ByteArrayOutputStream()
        val buf = ByteArray(64 * 1024)
        var total = 0L
        encryptedFile.openFileInput().use { input ->
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                total += n
                if (total > maxBytes) throw IllegalStateException(L10n.t("File size exceeds the preview limit.", "プレビュー上限サイズを超えています。"))
                out.write(buf, 0, n)
            }
        }
        out.toByteArray()
    }

    fun removeItem(remoteName: String, path: String): List<OfflineVaultEntry> {
        val key = "$remoteName|$path"
        val current = loadEntries()
        current.filter { it.id == key }.forEach { File(vaultDir, it.localFileName).delete() }
        val remaining = current.filterNot { it.id == key }
        saveEntries(remaining)
        return remaining
    }

    fun purgeExpired(): List<OfflineVaultEntry> {
        val current = loadEntries()
        val expired = current.filter { it.isExpired }
        if (expired.isEmpty()) return current
        expired.forEach { File(vaultDir, it.localFileName).delete() }
        val remaining = current.filterNot { it.isExpired }
        saveEntries(remaining)
        return remaining
    }

    fun wipeAll() {
        vaultDir.deleteRecursively()
        storage.saveVaultIndexJson(null)
    }

    companion object {
        private const val MAX_FILE_BYTES = 200L * 1024 * 1024
    }
}

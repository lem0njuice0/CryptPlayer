package com.cryptplayer.android.data

import com.cryptplayer.android.model.L10n
import com.cryptplayer.android.model.RcloneRemote
import com.cryptplayer.android.model.RemoteFile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import librclone.Engine
import librclone.Librclone
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.concurrent.ConcurrentHashMap

class RcloneRepository(private val storage: SecureStorage) {

    private val engine: Engine = Librclone.newEngine()
    private val serverMutex = Mutex()

    @Volatile
    var serverAddress: String = ""
        private set

    @Volatile
    var serverToken: String = ""
        private set

    @Volatile
    private var lastSyncedRevision: Long = 0L

    private data class DirCacheEntry(val files: List<RemoteFile>, val fetchedAtMs: Long)
    private val dirCache = ConcurrentHashMap<String, DirCacheEntry>()
    private val dirCacheTtlMs = 60_000L

    init {
        engine.bootEngine()
    }

    fun parseRemotes(rawContent: String): List<RcloneRemote> {
        val cleaned = rawContent.removePrefix("\uFEFF")
        val sections = mutableListOf<Pair<String, MutableMap<String, String>>>()
        var currentName: String? = null
        var currentMap = mutableMapOf<String, String>()

        for (rawLine in cleaned.lines()) {
            val line = rawLine.trim()
            if (line.isEmpty() || line.startsWith("#") || line.startsWith(";")) continue
            if (line.startsWith("[") && line.endsWith("]")) {
                currentName?.let { sections.add(it to currentMap) }
                val name = line.substring(1, line.length - 1).trim()
                currentName = name.ifEmpty { null }
                currentMap = mutableMapOf()
                continue
            }
            if (currentName != null) {
                val eq = line.indexOf('=')
                if (eq > 0) {
                    val key = line.substring(0, eq).trim().lowercase()
                    val value = line.substring(eq + 1).trim()
                    currentMap[key] = value
                }
            }
        }
        currentName?.let { sections.add(it to currentMap) }

        return sections.mapNotNull { (name, values) ->
            val type = values["type"]?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            RcloneRemote(name = name, type = type, targetRemote = values["remote"])
        }.sortedWith(compareByDescending<RcloneRemote> { it.isCrypt }.thenBy { it.name.lowercase() })
    }

    fun isConfigEncrypted(content: String): Boolean = engine.isConfigEncrypted(content)

    suspend fun decryptConfig(content: String, password: String): String = withContext(Dispatchers.IO) {
        val res = engine.decryptConfig(content, password)
            ?: throw IllegalStateException(L10n.t("Empty decryption response.", "復号応答が空でした。"))
        if (res.status < 200 || res.status >= 300 || res.errorMessage.isNotEmpty()) {
            throw IllegalStateException(res.errorMessage.ifEmpty { L10n.t("Decryption failed.", "復号に失敗しました。") })
        }
        res.output
    }

    fun setPrefetchChunks(count: Int) {
        engine.setPrefetchChunks(count.toLong())
    }

    suspend fun loadConfig(content: String, persist: Boolean): List<RcloneRemote> = withContext(Dispatchers.IO) {
        val remotes = parseRemotes(content)
        require(remotes.isNotEmpty()) { L10n.t("No valid remote section ([remote_name]) was found.", "有効なリモート設定（[remote_name]）が見つかりませんでした。") }
        engine.loadConfig(content)
        if (persist) {
            storage.saveRcloneConfig(content)
        }
        lastSyncedRevision = engine.configRevision()
        dirCache.clear()
        remotes
    }

    suspend fun startServer(remote: RcloneRemote): String = serverMutex.withLock {
        withContext(Dispatchers.IO) {
            engine.startServer(remote.remoteSpec, "127.0.0.1:0")
            val addr = engine.serverAddr()
            val token = engine.serverToken()
            require(addr.isNotEmpty() && token.isNotEmpty()) { L10n.t("Failed to start local server.", "ローカルサーバーの起動に失敗しました。") }
            serverAddress = addr
            serverToken = token
            syncRefreshedConfigIfNeeded()
            addr
        }
    }

    suspend fun ensureServerHealthy(remote: RcloneRemote): String = serverMutex.withLock {
        withContext(Dispatchers.IO) {
            if (isHealthyInternal()) {
                syncRefreshedConfigIfNeeded()
                return@withContext serverAddress
            }
            val exported = engine.exportConfig().trim()
            if (exported.isEmpty()) {
                val saved = storage.loadRcloneConfig()
                if (!saved.isNullOrBlank()) {
                    engine.loadConfig(saved)
                }
            }
            engine.startServer(remote.remoteSpec, "127.0.0.1:0")
            serverAddress = engine.serverAddr()
            serverToken = engine.serverToken()
            syncRefreshedConfigIfNeeded()
            serverAddress
        }
    }

    fun stopServer() {
        engine.stopServer()
        serverAddress = ""
        serverToken = ""
    }

    fun wipeAll() {
        stopServer()
        engine.wipeConfig()
        dirCache.clear()
        storage.wipeAllConfigAndHistory()
        lastSyncedRevision = 0L
    }

    fun invalidateDirectoryCache() {
        dirCache.clear()
    }

    fun streamUrl(file: RemoteFile): String? {
        val addr = serverAddress
        val token = serverToken
        if (addr.isEmpty() || token.isEmpty()) return null
        val normalized = file.path.removePrefix("/")
        val encoded = normalized.split("/").joinToString("/") { segment ->
            URLEncoder.encode(segment, "UTF-8").replace("+", "%20")
        }
        return "http://$addr/s/$token/$encoded"
    }

    suspend fun listDirectory(remote: RcloneRemote, path: String, forceRefresh: Boolean = false): List<RemoteFile> =
        withContext(Dispatchers.IO) {
            val cacheKey = "${remote.name}|$path"
            if (!forceRefresh) {
                val hit = dirCache[cacheKey]
                if (hit != null && System.currentTimeMillis() - hit.fetchedAtMs < dirCacheTtlMs) {
                    return@withContext hit.files
                }
            }

            val payload = JSONObject().apply {
                put("fs", remote.remoteSpec)
                put("remote", path)
                put(
                    "opt",
                    JSONObject().apply {
                        put("recurse", false)
                        put("noModTime", false)
                        put("showEncrypted", false)
                        put("noMimeType", false)
                    }
                )
            }
            val output = invokeRpc("operations/list", payload.toString())
            val files = parseFileList(output)
            if (dirCache.size >= 32) dirCache.clear()
            dirCache[cacheKey] = DirCacheEntry(files, System.currentTimeMillis())
            files
        }

    suspend fun searchRecursive(remote: RcloneRemote, query: String, basePath: String = ""): List<RemoteFile> =
        withContext(Dispatchers.IO) {
            val trimmed = query.trim()
            if (trimmed.isEmpty()) return@withContext emptyList()
            val payload = JSONObject().apply {
                put("fs", remote.remoteSpec)
                put("remote", basePath)
                put(
                    "opt",
                    JSONObject().apply {
                        put("recurse", true)
                        put("noModTime", false)
                        put("showEncrypted", false)
                        put("noMimeType", false)
                    }
                )
            }
            val output = invokeRpc("operations/list", payload.toString())
            parseFileList(output).filter { it.name.contains(trimmed, ignoreCase = true) }
        }

    suspend fun createDirectory(remote: RcloneRemote, path: String) = withContext(Dispatchers.IO) {
        val payload = JSONObject().apply {
            put("fs", remote.remoteSpec)
            put("remote", path.trim('/'))
        }
        invokeRpc("operations/mkdir", payload.toString())
        afterMutation()
    }

    suspend fun deleteItem(remote: RcloneRemote, file: RemoteFile) = withContext(Dispatchers.IO) {
        val method = if (file.isDir) "operations/purge" else "operations/deletefile"
        val payload = JSONObject().apply {
            put("fs", remote.remoteSpec)
            put("remote", file.path)
        }
        invokeRpc(method, payload.toString())
        afterMutation()
    }

    suspend fun renameOrMoveItem(remote: RcloneRemote, file: RemoteFile, newPath: String) =
        withContext(Dispatchers.IO) {
            val cleanDest = newPath.trim('/')
            if (cleanDest.isEmpty() || cleanDest == file.path) return@withContext
            if (file.isDir) {
                val payload = JSONObject().apply {
                    put("srcFs", "${remote.remoteSpec}${file.path}")
                    put("dstFs", "${remote.remoteSpec}$cleanDest")
                    put("deleteEmptySrcDirs", true)
                }
                invokeRpc("sync/move", payload.toString())
            } else {
                val payload = JSONObject().apply {
                    put("srcFs", remote.remoteSpec)
                    put("srcRemote", file.path)
                    put("dstFs", remote.remoteSpec)
                    put("dstRemote", cleanDest)
                }
                invokeRpc("operations/movefile", payload.toString())
            }
            afterMutation()
        }

    suspend fun uploadFile(remote: RcloneRemote, remotePath: String, localPath: String) =
        withContext(Dispatchers.IO) {
            engine.uploadFile(remote.remoteSpec, remotePath.trim('/'), localPath)
            afterMutation()
        }

    fun syncRefreshedConfigIfNeeded() {
        val rev = engine.configRevision()
        if (rev != lastSyncedRevision) {
            val exported = engine.exportConfig().trim()
            if (exported.isNotEmpty()) {
                storage.saveRcloneConfig(exported)
                lastSyncedRevision = rev
            }
        }
    }

    private fun afterMutation() {
        syncRefreshedConfigIfNeeded()
        dirCache.clear()
        engine.invalidateCache()
    }

    private fun invokeRpc(method: String, inputJson: String): String {
        val res = engine.invokeRPC(method, inputJson)
            ?: throw IllegalStateException(L10n.t("Empty RPC response.", "RPC 応答が空でした。"))
        if (res.status < 200 || res.status >= 300 || res.errorMessage.isNotEmpty()) {
            val msg = res.errorMessage.ifEmpty { "status ${res.status}" }
            throw IllegalStateException(L10n.t("rclone RPC error: $msg", "rclone RPC エラー: $msg"))
        }
        syncRefreshedConfigIfNeeded()
        return res.output
    }

    private fun parseFileList(outputJson: String): List<RemoteFile> {
        val root = JSONObject(outputJson)
        val arr = root.optJSONArray("list") ?: return emptyList()
        return buildList {
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                add(
                    RemoteFile(
                        path = o.optString("Path"),
                        name = o.optString("Name"),
                        size = o.optLong("Size"),
                        mimeType = o.optString("MimeType"),
                        modTime = o.optString("ModTime"),
                        isDir = o.optBoolean("IsDir")
                    )
                )
            }
        }
    }

    private fun isHealthyInternal(): Boolean {
        val addr = serverAddress
        val token = serverToken
        if (addr.isEmpty() || token.isEmpty()) return false
        return runCatching {
            val conn = URL("http://$addr/health/$token").openConnection() as HttpURLConnection
            conn.connectTimeout = 1500
            conn.readTimeout = 1500
            conn.useCaches = false
            try {
                conn.responseCode == 200
            } finally {
                conn.disconnect()
            }
        }.getOrDefault(false)
    }
}

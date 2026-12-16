package com.cryptplayer.android.viewmodel

import android.app.Application
import android.content.ComponentName
import android.content.Context
import android.net.ConnectivityManager
import android.net.Uri
import androidx.core.content.ContextCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.cryptplayer.android.data.OfflineVault
import com.cryptplayer.android.data.OfflineVaultEntry
import com.cryptplayer.android.data.RcloneRepository
import com.cryptplayer.android.data.SecureStorage
import com.cryptplayer.android.model.AppLanguage
import com.cryptplayer.android.model.BrowserViewMode
import com.cryptplayer.android.model.FavoriteEntry
import com.cryptplayer.android.model.FileSortField
import com.cryptplayer.android.model.L10n
import com.cryptplayer.android.model.MediaKind
import com.cryptplayer.android.model.PlaybackProgress
import com.cryptplayer.android.model.RcloneRemote
import com.cryptplayer.android.model.RemoteFile
import com.cryptplayer.android.service.AudioPlaybackService
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

enum class RepeatMode { OFF, ALL, ONE }

data class VideoSession(
    val remoteName: String,
    val playlist: List<RemoteFile>,
    val initialIndex: Int,
    val folderFiles: List<RemoteFile> = emptyList()
)

data class PreviewSession(
    val file: RemoteFile,
    val siblingImages: List<RemoteFile> = emptyList()
)

data class UiState(
    val hasConfig: Boolean = false,
    val remotes: List<RcloneRemote> = emptyList(),
    val selectedRemote: RcloneRemote? = null,
    val serverRunning: Boolean = false,
    val serverAddress: String = "",
    val currentPath: String = "",
    val files: List<RemoteFile> = emptyList(),
    val isLoading: Boolean = false,
    val operationBanner: String? = null,
    val errorMessage: String? = null,
    val searchQuery: String = "",
    val isRecursiveSearch: Boolean = false,
    val recursiveResults: List<RemoteFile> = emptyList(),
    val sortField: FileSortField = FileSortField.NAME,
    val sortAscending: Boolean = true,
    val viewMode: BrowserViewMode = BrowserViewMode.LIST,
    val favorites: List<FavoriteEntry> = emptyList(),
    val offlineEntries: List<OfflineVaultEntry> = emptyList(),
    val vaultDefaultTTLHours: Int = 168,
    val playbackPositions: Map<String, PlaybackProgress> = emptyMap(),
    val appLanguage: AppLanguage = AppLanguage.EN,
    val appLockEnabled: Boolean = false,
    val lockGracePeriodSeconds: Int = 0,
    val hideLockScreenMetadata: Boolean = true,
    val autoStopServerInBackground: Boolean = true,
    val cellularDataSaverEnabled: Boolean = true,
    val isOnMeteredNetwork: Boolean = false,
    val allowFileMutations: Boolean = false,
    // Audio player state
    val currentAudioTrack: RemoteFile? = null,
    val audioQueue: List<RemoteFile> = emptyList(),
    val audioIndex: Int = 0,
    val isAudioPlaying: Boolean = false,
    val audioPositionMs: Long = 0L,
    val audioDurationMs: Long = 0L,
    val audioRate: Float = 1.0f,
    val repeatMode: RepeatMode = RepeatMode.OFF,
    val isShuffle: Boolean = false,
    val showFullAudioSheet: Boolean = false,
    // Overlays
    val activeVideo: VideoSession? = null,
    val activePreview: PreviewSession? = null,
    val detailFile: RemoteFile? = null
)

class CryptPlayerViewModel(application: Application) : AndroidViewModel(application) {

    val storage = SecureStorage(application)
    val repo = RcloneRepository(storage)
    val offlineVault = OfflineVault(application, storage)

    private val _ui = MutableStateFlow(
        UiState(
            sortField = storage.sortField,
            sortAscending = storage.sortAscending,
            viewMode = storage.viewMode,
            favorites = storage.loadFavorites(),
            offlineEntries = offlineVault.purgeExpired(),
            vaultDefaultTTLHours = storage.vaultDefaultTTLHours,
            playbackPositions = storage.loadPlaybackPositions(),
            appLanguage = storage.appLanguage.also { L10n.current = it },
            appLockEnabled = storage.appLockEnabled,
            lockGracePeriodSeconds = storage.lockGracePeriodSeconds,
            hideLockScreenMetadata = storage.hideLockScreenMetadata,
            autoStopServerInBackground = storage.autoStopServerInBackground,
            cellularDataSaverEnabled = storage.cellularDataSaverEnabled,
            allowFileMutations = storage.allowFileMutations
        )
    )
    val ui: StateFlow<UiState> = _ui.asStateFlow()

    private var audioController: MediaController? = null
    private var controllerFuture: ListenableFuture<MediaController>? = null
    private val controllerMutex = Mutex()
    private var audioOriginalQueue: List<RemoteFile> = emptyList()
    private var activeAudioUrl: String? = null
    private var audioLoadJob: Job? = null
    private var audioTickerJob: Job? = null
    private var listDirJob: Job? = null
    private var searchJob: Job? = null
    private var lastSavedAudioPosMs: Long = 0L

    @Volatile
    var isAwaitingSystemPicker: Boolean = false

    init {
        purgeEphemeralCacheFiles()
        refreshNetworkState()
        bootstrap()
    }

    fun refreshNetworkState() {
        val cm = getApplication<Application>().getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val metered = cm?.isActiveNetworkMetered ?: false
        _ui.update { it.copy(isOnMeteredNetwork = metered) }
        val saveData = _ui.value.cellularDataSaverEnabled && metered
        repo.setPrefetchChunks(if (saveData) 1 else 2)
    }

    fun isConfigEncrypted(content: String): Boolean = repo.isConfigEncrypted(content)

    fun decryptAndImportConfig(
        encryptedContent: String,
        password: String,
        onSuccess: () -> Unit = {},
        onError: (String) -> Unit = {}
    ) {
        viewModelScope.launch {
            try {
                val plain = repo.decryptConfig(encryptedContent, password)
                val err = applyConfigInternal(plain, persist = true)
                if (err == null) onSuccess() else onError(err)
            } catch (e: Exception) {
                val msg = e.message ?: L10n.t("Decryption failed.", "復号に失敗しました。")
                _ui.update { it.copy(errorMessage = msg) }
                onError(msg)
            }
        }
    }

    fun purgeEphemeralCacheFiles() {
        val cacheDir = getApplication<Application>().cacheDir
        cacheDir.listFiles()?.forEach { file ->
            val name = file.name
            if ((name.startsWith("up_") && name.endsWith(".tmp")) ||
                (name.startsWith("edit_") && name.endsWith(".tmp")) ||
                (name.startsWith("pdf_") && name.endsWith(".pdf"))
            ) {
                file.delete()
            }
        }
    }

    private fun bootstrap() {
        viewModelScope.launch {
            val saved = withContext(Dispatchers.IO) { storage.loadRcloneConfig() }
            if (saved.isNullOrBlank()) {
                _ui.update { it.copy(hasConfig = false) }
                return@launch
            }
            applyConfigInternal(saved, persist = false)
        }
    }

    fun importConfig(content: String, onSuccess: () -> Unit = {}, onError: (String) -> Unit = {}) {
        val trimmed = content.trim()
        if (trimmed.isEmpty()) {
            onError(L10n.t("rclone.conf is empty.", "rclone.conf の内容が空です。"))
            return
        }
        viewModelScope.launch {
            val err = applyConfigInternal(trimmed, persist = true)
            if (err == null) onSuccess() else onError(err)
        }
    }

    private suspend fun applyConfigInternal(content: String, persist: Boolean): String? {
        return try {
            val remotes = repo.loadConfig(content, persist)
            val savedRemoteName = storage.loadSelectedRemote()
            val chosen = remotes.firstOrNull { it.name == savedRemoteName }
                ?: remotes.firstOrNull { it.isCrypt }
                ?: remotes.first()
            storage.saveSelectedRemote(chosen.name)

            val addr = repo.startServer(chosen)
            _ui.update {
                it.copy(
                    hasConfig = true,
                    remotes = remotes,
                    selectedRemote = chosen,
                    serverRunning = true,
                    serverAddress = addr,
                    currentPath = "",
                    errorMessage = null
                )
            }
            loadDirectory("", forceRefresh = true)
            null
        } catch (e: Exception) {
            val msg = e.message ?: L10n.t("Failed to load configuration.", "設定の読み込みに失敗しました。")
            _ui.update { it.copy(errorMessage = msg) }
            msg
        }
    }

    fun selectRemote(remote: RcloneRemote) {
        listDirJob?.cancel()
        searchJob?.cancel()
        viewModelScope.launch {
            storage.saveSelectedRemote(remote.name)
            _ui.update {
                it.copy(
                    selectedRemote = remote,
                    currentPath = "",
                    files = emptyList(),
                    searchQuery = "",
                    isRecursiveSearch = false,
                    recursiveResults = emptyList()
                )
            }
            try {
                val addr = repo.startServer(remote)
                _ui.update { it.copy(serverRunning = true, serverAddress = addr, errorMessage = null) }
                loadDirectory("", forceRefresh = true)
            } catch (e: Exception) {
                _ui.update { it.copy(serverRunning = false, errorMessage = e.message) }
            }
        }
    }

    fun restartServer() {
        val remote = _ui.value.selectedRemote ?: return
        viewModelScope.launch {
            try {
                repo.invalidateDirectoryCache()
                val addr = repo.startServer(remote)
                _ui.update { it.copy(serverRunning = true, serverAddress = addr, errorMessage = null) }
            } catch (e: Exception) {
                _ui.update { it.copy(serverRunning = false, errorMessage = e.message) }
            }
        }
    }

    fun clearConfigAndData() {
        listDirJob?.cancel()
        searchJob?.cancel()
        stopAudio()
        repo.wipeAll()
        offlineVault.wipeAll()
        purgeEphemeralCacheFiles()
        _ui.update {
            it.copy(
                hasConfig = false,
                remotes = emptyList(),
                selectedRemote = null,
                serverRunning = false,
                serverAddress = "",
                currentPath = "",
                files = emptyList(),
                favorites = emptyList(),
                offlineEntries = emptyList(),
                playbackPositions = emptyMap(),
                errorMessage = null
            )
        }
    }

    fun onEnterBackground() {
        repo.syncRefreshedConfigIfNeeded()
        if (isAwaitingSystemPicker) return
        purgeEphemeralCacheFiles()
        repo.invalidateDirectoryCache()
        val s = _ui.value
        if (s.autoStopServerInBackground && !s.isAudioPlaying && s.activeVideo == null) {
            repo.stopServer()
            _ui.update { it.copy(serverRunning = false, serverAddress = "") }
        }
    }

    fun onEnterForeground() {
        val remote = _ui.value.selectedRemote ?: return
        if (!_ui.value.hasConfig) return
        viewModelScope.launch {
            try {
                val addr = repo.ensureServerHealthy(remote)
                _ui.update { it.copy(serverRunning = true, serverAddress = addr) }
            } catch (_: Exception) {
                _ui.update { it.copy(serverRunning = false) }
            }
        }
    }

    // --- Navigation & Listing ---

    fun navigateTo(path: String) {
        searchJob?.cancel()
        _ui.update {
            it.copy(
                currentPath = path,
                searchQuery = "",
                isRecursiveSearch = false,
                recursiveResults = emptyList()
            )
        }
        loadDirectory(path, forceRefresh = false)
    }

    fun navigateUp(): Boolean {
        val cur = _ui.value.currentPath
        if (cur.isEmpty()) return false
        val parent = cur.substringBeforeLast('/', "")
        navigateTo(parent)
        return true
    }

    fun loadDirectory(path: String = _ui.value.currentPath, forceRefresh: Boolean = false) {
        val remote = _ui.value.selectedRemote ?: return
        listDirJob?.cancel()
        listDirJob = viewModelScope.launch {
            _ui.update { it.copy(isLoading = true, errorMessage = null) }
            try {
                val list = repo.listDirectory(remote, path, forceRefresh)
                if (_ui.value.currentPath == path && _ui.value.selectedRemote?.name == remote.name) {
                    _ui.update { it.copy(files = list, isLoading = false) }
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                if (_ui.value.currentPath == path) {
                    _ui.update { it.copy(isLoading = false, errorMessage = e.message) }
                }
            }
        }
    }

    fun updateSearchQuery(query: String) {
        if (query.isBlank()) searchJob?.cancel()
        _ui.update {
            it.copy(
                searchQuery = query,
                isLoading = if (query.isBlank()) false else it.isLoading,
                isRecursiveSearch = if (query.isBlank()) false else it.isRecursiveSearch,
                recursiveResults = if (query.isBlank()) emptyList() else it.recursiveResults
            )
        }
    }

    fun runRecursiveSearch() {
        val remote = _ui.value.selectedRemote ?: return
        val q = _ui.value.searchQuery.trim()
        val basePath = _ui.value.currentPath
        if (q.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            _ui.update { it.copy(isLoading = true, errorMessage = null) }
            try {
                val results = repo.searchRecursive(remote, q, basePath)
                if (_ui.value.currentPath == basePath && _ui.value.searchQuery.trim() == q) {
                    _ui.update { it.copy(isRecursiveSearch = true, recursiveResults = results, isLoading = false) }
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                _ui.update { it.copy(isLoading = false, errorMessage = e.message) }
            }
        }
    }

    fun disableRecursiveSearch() {
        searchJob?.cancel()
        _ui.update { it.copy(isLoading = false, isRecursiveSearch = false, recursiveResults = emptyList()) }
    }

    fun setSort(field: FileSortField) {
        val cur = _ui.value
        val asc = if (cur.sortField == field) !cur.sortAscending else true
        storage.sortField = field
        storage.sortAscending = asc
        _ui.update { it.copy(sortField = field, sortAscending = asc) }
    }

    fun toggleViewMode() {
        val next = if (_ui.value.viewMode == BrowserViewMode.LIST) BrowserViewMode.GRID else BrowserViewMode.LIST
        storage.viewMode = next
        _ui.update { it.copy(viewMode = next) }
    }

    // --- Preferences ---

    fun setAppLanguage(language: AppLanguage) {
        storage.appLanguage = language
        L10n.current = language
        _ui.update { it.copy(appLanguage = language) }
    }

    fun setAppLockEnabled(enabled: Boolean) {
        storage.appLockEnabled = enabled
        _ui.update { it.copy(appLockEnabled = enabled) }
    }

    fun setLockGracePeriodSeconds(seconds: Int) {
        storage.lockGracePeriodSeconds = seconds
        _ui.update { it.copy(lockGracePeriodSeconds = seconds) }
    }

    fun setHideLockScreenMetadata(enabled: Boolean) {
        storage.hideLockScreenMetadata = enabled
        _ui.update { it.copy(hideLockScreenMetadata = enabled) }
    }

    fun setAutoStopServerInBackground(enabled: Boolean) {
        storage.autoStopServerInBackground = enabled
        _ui.update { it.copy(autoStopServerInBackground = enabled) }
    }

    fun setCellularDataSaverEnabled(enabled: Boolean) {
        storage.cellularDataSaverEnabled = enabled
        _ui.update { it.copy(cellularDataSaverEnabled = enabled) }
        val saveData = enabled && _ui.value.isOnMeteredNetwork
        repo.setPrefetchChunks(if (saveData) 1 else 2)
    }

    fun setAllowFileMutations(enabled: Boolean) {
        storage.allowFileMutations = enabled
        _ui.update { it.copy(allowFileMutations = enabled) }
    }

    fun setVaultDefaultTTLHours(hours: Int) {
        storage.vaultDefaultTTLHours = hours
        _ui.update { it.copy(vaultDefaultTTLHours = hours) }
    }

    fun saveToOfflineVault(file: RemoteFile) {
        val remote = _ui.value.selectedRemote ?: return
        if (file.isDir) return
        viewModelScope.launch {
            _ui.update { it.copy(operationBanner = L10n.t("Encrypting & saving with AES-256-GCM...", "AES-256-GCM で暗号化保存中...")) }
            try {
                repo.ensureServerHealthy(remote)
                val url = repo.streamUrl(file) ?: throw IllegalStateException(L10n.t("Failed to build stream URL.", "URL生成失敗"))
                val updated = offlineVault.saveOffline(file, remote.name, url, _ui.value.vaultDefaultTTLHours)
                _ui.update { it.copy(offlineEntries = updated) }
            } catch (e: Exception) {
                _ui.update { it.copy(errorMessage = e.message) }
            } finally {
                _ui.update { it.copy(operationBanner = null) }
            }
        }
    }

    fun removeFromOfflineVault(file: RemoteFile) {
        val remote = _ui.value.selectedRemote ?: return
        val updated = offlineVault.removeItem(remote.name, file.path)
        _ui.update { it.copy(offlineEntries = updated) }
    }

    fun wipeOfflineVault() {
        offlineVault.wipeAll()
        _ui.update { it.copy(offlineEntries = emptyList()) }
    }

    // --- Favorites & Resume ---

    fun toggleFavorite(file: RemoteFile) {
        val remoteName = _ui.value.selectedRemote?.name ?: return
        val key = "$remoteName|${file.path}"
        val updated = _ui.value.favorites.toMutableList()
        val idx = updated.indexOfFirst { it.id == key }
        if (idx >= 0) {
            updated.removeAt(idx)
        } else {
            updated.add(
                0,
                FavoriteEntry(remoteName, file.path, file.name, file.isDir, file.size, file.mimeType, file.modTime)
            )
        }
        storage.saveFavorites(updated)
        _ui.update { it.copy(favorites = updated) }
    }

    fun savePlaybackProgress(remoteName: String, path: String, positionMs: Long, durationMs: Long) {
        if (durationMs <= 5_000L) return
        val key = "$remoteName|$path"
        val map = _ui.value.playbackPositions.toMutableMap()
        if (positionMs >= (durationMs * 0.95).toLong() || (durationMs - positionMs) <= 5_000L) {
            if (map.remove(key) != null) {
                storage.savePlaybackPositions(map)
                _ui.update { it.copy(playbackPositions = map) }
            }
            return
        }
        if (positionMs < 3_000L) return
        map[key] = PlaybackProgress(positionMs, durationMs, System.currentTimeMillis())
        storage.savePlaybackPositions(map)
        _ui.update { it.copy(playbackPositions = map) }
    }

    fun clearPlaybackProgress(remoteName: String, path: String) {
        val key = "$remoteName|$path"
        val map = _ui.value.playbackPositions.toMutableMap()
        if (map.remove(key) != null) {
            storage.savePlaybackPositions(map)
            _ui.update { it.copy(playbackPositions = map) }
        }
    }

    // --- File Management (Advanced) ---

    fun createFolder(name: String) {
        if (!_ui.value.allowFileMutations) return
        val remote = _ui.value.selectedRemote ?: return
        val clean = name.trim().trim('/')
        if (clean.isEmpty()) return
        val cur = _ui.value.currentPath
        val fullPath = if (cur.isEmpty()) clean else "$cur/$clean"
        viewModelScope.launch {
            _ui.update { it.copy(operationBanner = L10n.t("Creating folder...", "フォルダを作成中...")) }
            try {
                repo.createDirectory(remote, fullPath)
                loadDirectory(cur, forceRefresh = true)
            } catch (e: Exception) {
                _ui.update { it.copy(errorMessage = e.message) }
            } finally {
                _ui.update { it.copy(operationBanner = null) }
            }
        }
    }

    fun renameOrMove(file: RemoteFile, newPath: String) {
        if (!_ui.value.allowFileMutations) return
        val remote = _ui.value.selectedRemote ?: return
        val clean = newPath.trim().trim('/')
        if (clean.isEmpty() || clean == file.path) return
        viewModelScope.launch {
            _ui.update { it.copy(operationBanner = L10n.t("Moving / renaming...", "移動・名前変更中...")) }
            try {
                repo.renameOrMoveItem(remote, file, clean)
                syncFavoritesAndResumeOnMove(remote.name, file.path, clean, file.isDir)
                loadDirectory(_ui.value.currentPath, forceRefresh = true)
            } catch (e: Exception) {
                _ui.update { it.copy(errorMessage = e.message) }
            } finally {
                _ui.update { it.copy(operationBanner = null) }
            }
        }
    }

    fun deleteItem(file: RemoteFile) {
        if (!_ui.value.allowFileMutations) return
        val remote = _ui.value.selectedRemote ?: return
        viewModelScope.launch {
            _ui.update { it.copy(operationBanner = L10n.t("Deleting...", "削除中...")) }
            try {
                repo.deleteItem(remote, file)
                syncFavoritesAndResumeOnDelete(remote.name, file.path, file.isDir)
                loadDirectory(_ui.value.currentPath, forceRefresh = true)
            } catch (e: Exception) {
                _ui.update { it.copy(errorMessage = e.message) }
            } finally {
                _ui.update { it.copy(operationBanner = null) }
            }
        }
    }

    fun uploadUris(uris: List<Uri>) {
        if (!_ui.value.allowFileMutations || uris.isEmpty()) return
        val remote = _ui.value.selectedRemote ?: return
        val curPath = _ui.value.currentPath
        val resolver = getApplication<Application>().contentResolver
        val cacheDir = getApplication<Application>().cacheDir

        viewModelScope.launch {
            try {
                for ((idx, uri) in uris.withIndex()) {
                    _ui.update { it.copy(operationBanner = L10n.t("Encrypting & uploading (${idx + 1}/${uris.size})...", "暗号化アップロード中 (${idx + 1}/${uris.size})...")) }
                    val fileName = resolveFileName(uri) ?: "upload_${System.currentTimeMillis()}"
                    val tempFile = File(cacheDir, "up_${UUID.randomUUID()}.tmp")
                    try {
                        withContext(Dispatchers.IO) {
                            resolver.openInputStream(uri)?.use { input ->
                                tempFile.outputStream().use { output -> input.copyTo(output) }
                            } ?: throw IllegalStateException(L10n.t("Failed to read file.", "ファイルを読み込めませんでした。"))
                        }
                        val remotePath = if (curPath.isEmpty()) fileName else "$curPath/$fileName"
                        repo.uploadFile(remote, remotePath, tempFile.absolutePath)
                    } finally {
                        tempFile.delete()
                    }
                }
                loadDirectory(curPath, forceRefresh = true)
            } catch (e: Exception) {
                _ui.update { it.copy(errorMessage = L10n.t("Upload failed: ${e.message}", "アップロード失敗: ${e.message}")) }
            } finally {
                _ui.update { it.copy(operationBanner = null) }
            }
        }
    }

    suspend fun saveEditedText(file: RemoteFile, newContent: String) {
        if (!_ui.value.allowFileMutations) throw IllegalStateException(L10n.t("File modifications are disabled.", "ファイル変更は無効です。"))
        val remote = _ui.value.selectedRemote ?: throw IllegalStateException(L10n.t("No remote selected.", "リモート未選択"))
        val tempFile = File(getApplication<Application>().cacheDir, "edit_${UUID.randomUUID()}.tmp")
        try {
            withContext(Dispatchers.IO) {
                tempFile.writeText(newContent, Charsets.UTF_8)
            }
            repo.uploadFile(remote, file.path, tempFile.absolutePath)
            loadDirectory(_ui.value.currentPath, forceRefresh = true)
        } finally {
            tempFile.delete()
        }
    }

    private fun resolveFileName(uri: Uri): String? {
        val resolver = getApplication<Application>().contentResolver
        resolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) return c.getString(0)
        }
        return uri.lastPathSegment?.substringAfterLast('/')
    }

    private fun syncFavoritesAndResumeOnDelete(remoteName: String, path: String, isDir: Boolean) {
        val prefix = "$path/"
        val newFavs = _ui.value.favorites.filterNot {
            it.remoteName == remoteName && (it.path == path || (isDir && it.path.startsWith(prefix)))
        }
        val exactKey = "$remoteName|$path"
        val dirKeyPrefix = "$remoteName|$path/"
        val newPos = _ui.value.playbackPositions.filterKeys {
            it != exactKey && !(isDir && it.startsWith(dirKeyPrefix))
        }
        storage.saveFavorites(newFavs)
        storage.savePlaybackPositions(newPos)
        _ui.update { it.copy(favorites = newFavs, playbackPositions = newPos) }
    }

    private fun syncFavoritesAndResumeOnMove(remoteName: String, oldPath: String, newPath: String, isDir: Boolean) {
        val oldPrefix = "$oldPath/"
        val newFavs = _ui.value.favorites.map { e ->
            if (e.remoteName != remoteName) e
            else if (e.path == oldPath) e.copy(path = newPath, name = newPath.substringAfterLast('/'))
            else if (isDir && e.path.startsWith(oldPrefix)) e.copy(path = "$newPath/${e.path.removePrefix(oldPrefix)}")
            else e
        }
        val exactOld = "$remoteName|$oldPath"
        val oldDirKey = "$remoteName|$oldPath/"
        val newPos = buildMap {
            for ((k, v) in _ui.value.playbackPositions) {
                when {
                    k == exactOld -> put("$remoteName|$newPath", v)
                    isDir && k.startsWith(oldDirKey) -> put("$remoteName|$newPath/${k.removePrefix(oldDirKey)}", v)
                    else -> put(k, v)
                }
            }
        }
        storage.saveFavorites(newFavs)
        storage.savePlaybackPositions(newPos)
        _ui.update { it.copy(favorites = newFavs, playbackPositions = newPos) }
    }

    // --- File Open / Overlays ---

    fun openFile(file: RemoteFile, contextList: List<RemoteFile>) {
        val remote = _ui.value.selectedRemote ?: return
        when (file.mediaKind) {
            MediaKind.FOLDER -> navigateTo(file.path)
            MediaKind.VIDEO -> {
                if (_ui.value.isAudioPlaying) pauseAudio()
                val videos = contextList.filter { it.mediaKind == MediaKind.VIDEO }
                val idx = videos.indexOfFirst { it.path == file.path }.coerceAtLeast(0)
                _ui.update {
                    it.copy(
                        activeVideo = VideoSession(
                            remoteName = remote.name,
                            playlist = videos.ifEmpty { listOf(file) },
                            initialIndex = idx,
                            folderFiles = contextList
                        )
                    )
                }
            }
            MediaKind.AUDIO -> playAudio(file, contextList)
            MediaKind.IMAGE -> {
                val imgs = contextList.filter { it.mediaKind == MediaKind.IMAGE }
                _ui.update { it.copy(activePreview = PreviewSession(file, imgs.ifEmpty { listOf(file) })) }
            }
            MediaKind.PDF, MediaKind.TEXT, MediaKind.OTHER -> {
                _ui.update { it.copy(activePreview = PreviewSession(file)) }
            }
        }
    }

    fun closeVideo() = _ui.update { it.copy(activeVideo = null) }
    fun closePreview() = _ui.update { it.copy(activePreview = null) }
    fun showDetail(file: RemoteFile?) = _ui.update { it.copy(detailFile = file) }
    fun showFullAudioSheet(show: Boolean) = _ui.update { it.copy(showFullAudioSheet = show) }
    fun clearError() = _ui.update { it.copy(errorMessage = null) }

    // --- Media3 MediaSessionService Audio Playback ---

    private suspend fun ensureAudioController(): MediaController = controllerMutex.withLock {
        audioController?.let { return@withLock it }
        val app = getApplication<Application>()
        val token = SessionToken(app, ComponentName(app, AudioPlaybackService::class.java))
        val future = MediaController.Builder(app, token).buildAsync()
        controllerFuture = future

        val controller = suspendCancellableCoroutine<MediaController> { cont ->
            future.addListener(
                {
                    try {
                        cont.resume(future.get())
                    } catch (e: Exception) {
                        cont.resumeWithException(e)
                    }
                },
                ContextCompat.getMainExecutor(app)
            )
        }

        controller.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (playbackState == Player.STATE_ENDED) {
                    val cur = _ui.value.currentAudioTrack
                    val remoteName = _ui.value.selectedRemote?.name
                    if (cur != null && remoteName != null) {
                        clearPlaybackProgress(remoteName, cur.path)
                    }
                    nextAudioTrack(userInitiated = false)
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                _ui.update { it.copy(isAudioPlaying = isPlaying) }
            }
        })
        audioController = controller
        controller
    }

    fun playAudio(track: RemoteFile, contextList: List<RemoteFile>) {
        persistAudioProgress()
        val audioList = contextList.filter { it.mediaKind == MediaKind.AUDIO }
        val base = if (audioList.any { it.path == track.path }) audioList else listOf(track)
        audioOriginalQueue = base

        val (queue, index) = if (_ui.value.isShuffle) {
            val shuffled = listOf(track) + base.filter { it.path != track.path }.shuffled()
            shuffled to 0
        } else {
            base to base.indexOfFirst { it.path == track.path }.coerceAtLeast(0)
        }
        _ui.update { it.copy(audioQueue = queue, audioIndex = index) }
        loadAudioTrack(resumeOverrideMs = null)
    }

    private fun loadAudioTrack(resumeOverrideMs: Long?) {
        val state = _ui.value
        val remote = state.selectedRemote ?: return
        val track = state.audioQueue.getOrNull(state.audioIndex) ?: return

        audioLoadJob?.cancel()
        audioLoadJob = viewModelScope.launch {
            try {
                repo.ensureServerHealthy(remote)
                val url = repo.streamUrl(track) ?: return@launch
                val p = ensureAudioController()
                activeAudioUrl = url
                lastSavedAudioPosMs = 0L

                val displayTitle = if (_ui.value.hideLockScreenMetadata) L10n.t("Audio Playing", "オーディオ再生中") else track.name
                val mediaItem = MediaItem.Builder()
                    .setUri(url)
                    .setMediaMetadata(
                        MediaMetadata.Builder()
                            .setTitle(displayTitle)
                            .setArtist("CryptPlayer")
                            .build()
                    )
                    .build()

                p.setMediaItem(mediaItem)
                p.playbackParameters = PlaybackParameters(_ui.value.audioRate)
                p.prepare()

                val resumeMs = resumeOverrideMs
                    ?: _ui.value.playbackPositions["${remote.name}|${track.path}"]?.positionMs
                if (resumeMs != null && resumeMs >= 3_000L) {
                    p.seekTo(resumeMs)
                    lastSavedAudioPosMs = resumeMs
                }
                p.playWhenReady = true
                _ui.update {
                    it.copy(
                        currentAudioTrack = track,
                        audioPositionMs = resumeMs ?: 0L,
                        audioDurationMs = 0L,
                        isAudioPlaying = true
                    )
                }
                startAudioTicker()
            } catch (e: Exception) {
                _ui.update { it.copy(errorMessage = e.message, isAudioPlaying = false) }
            }
        }
    }

    private fun startAudioTicker() {
        audioTickerJob?.cancel()
        audioTickerJob = viewModelScope.launch {
            while (isActive) {
                val p = audioController
                if (p != null) {
                    val pos = p.currentPosition.coerceAtLeast(0L)
                    val dur = p.duration.coerceAtLeast(0L)
                    _ui.update { it.copy(audioPositionMs = pos, audioDurationMs = dur) }
                    if (kotlin.math.abs(pos - lastSavedAudioPosMs) >= 10_000L) {
                        persistAudioProgress()
                        lastSavedAudioPosMs = pos
                    }
                }
                delay(1000L)
            }
        }
    }

    fun toggleAudioPlayPause() {
        val p = audioController ?: return
        if (p.isPlaying) {
            p.pause()
            persistAudioProgress()
            return
        }
        val track = _ui.value.currentAudioTrack
        if (track != null) {
            val latestUrl = repo.streamUrl(track)
            if (latestUrl == null || latestUrl != activeAudioUrl) {
                loadAudioTrack(resumeOverrideMs = _ui.value.audioPositionMs)
                return
            }
        }
        p.playbackParameters = PlaybackParameters(_ui.value.audioRate)
        p.play()
    }

    fun pauseAudio() {
        audioController?.pause()
        persistAudioProgress()
    }

    fun seekAudio(positionMs: Long) {
        val p = audioController ?: return
        val dur = p.duration.coerceAtLeast(0L)
        val clamped = if (dur > 0L) positionMs.coerceIn(0L, dur) else positionMs.coerceAtLeast(0L)
        p.seekTo(clamped)
        _ui.update { it.copy(audioPositionMs = clamped) }
    }

    fun skipAudio(deltaMs: Long) = seekAudio(_ui.value.audioPositionMs + deltaMs)

    fun setAudioRate(rate: Float) {
        audioController?.playbackParameters = PlaybackParameters(rate)
        _ui.update { it.copy(audioRate = rate) }
    }

    fun cycleRepeatMode() {
        val next = when (_ui.value.repeatMode) {
            RepeatMode.OFF -> RepeatMode.ALL
            RepeatMode.ALL -> RepeatMode.ONE
            RepeatMode.ONE -> RepeatMode.OFF
        }
        _ui.update { it.copy(repeatMode = next) }
    }

    fun toggleShuffle() {
        val next = !_ui.value.isShuffle
        val current = _ui.value.currentAudioTrack
        if (current == null) {
            _ui.update { it.copy(isShuffle = next) }
            return
        }
        val (newQueue, newIdx) = if (next) {
            (listOf(current) + audioOriginalQueue.filter { it.path != current.path }.shuffled()) to 0
        } else {
            audioOriginalQueue to audioOriginalQueue.indexOfFirst { it.path == current.path }.coerceAtLeast(0)
        }
        _ui.update { it.copy(isShuffle = next, audioQueue = newQueue, audioIndex = newIdx) }
    }

    fun nextAudioTrack(userInitiated: Boolean = true) {
        val s = _ui.value
        if (s.audioQueue.isEmpty()) return
        persistAudioProgress()
        if (!userInitiated && s.repeatMode == RepeatMode.ONE) {
            seekAudio(0L)
            audioController?.play()
            return
        }
        val nextIdx = when {
            s.audioIndex + 1 < s.audioQueue.size -> s.audioIndex + 1
            s.repeatMode == RepeatMode.ALL -> 0
            else -> {
                stopAudio()
                return
            }
        }
        _ui.update { it.copy(audioIndex = nextIdx) }
        loadAudioTrack(resumeOverrideMs = null)
    }

    fun previousAudioTrack() {
        val s = _ui.value
        if (s.audioQueue.isEmpty()) return
        if (s.audioPositionMs > 3_000L) {
            seekAudio(0L)
            return
        }
        persistAudioProgress()
        val prevIdx = when {
            s.audioIndex > 0 -> s.audioIndex - 1
            s.repeatMode == RepeatMode.ALL -> s.audioQueue.lastIndex
            else -> {
                seekAudio(0L)
                return
            }
        }
        _ui.update { it.copy(audioIndex = prevIdx) }
        loadAudioTrack(resumeOverrideMs = null)
    }

    fun stopAudio() {
        persistAudioProgress()
        audioLoadJob?.cancel()
        audioTickerJob?.cancel()
        audioController?.stop()
        audioController?.clearMediaItems()
        activeAudioUrl = null
        _ui.update {
            it.copy(
                currentAudioTrack = null,
                audioQueue = emptyList(),
                audioIndex = 0,
                isAudioPlaying = false,
                audioPositionMs = 0L,
                audioDurationMs = 0L,
                showFullAudioSheet = false
            )
        }
    }

    private fun persistAudioProgress() {
        val track = _ui.value.currentAudioTrack ?: return
        val remoteName = _ui.value.selectedRemote?.name ?: return
        val p = audioController ?: return
        val pos = p.currentPosition
        val dur = p.duration
        if (dur > 5_000L) {
            savePlaybackProgress(remoteName, track.path, pos, dur)
        }
    }

    override fun onCleared() {
        super.onCleared()
        listDirJob?.cancel()
        searchJob?.cancel()
        audioTickerJob?.cancel()
        audioLoadJob?.cancel()
        controllerFuture?.let { MediaController.releaseFuture(it) }
        controllerFuture = null
        audioController = null
    }
}

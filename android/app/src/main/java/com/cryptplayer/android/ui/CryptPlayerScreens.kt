package com.cryptplayer.android.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.biometric.BiometricManager
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.ImageLoader
import coil.compose.SubcomposeAsyncImage
import coil.request.CachePolicy
import coil.request.ImageRequest
import com.cryptplayer.android.data.SecureStorage
import com.cryptplayer.android.model.AppLanguage
import com.cryptplayer.android.model.BrowserViewMode
import com.cryptplayer.android.model.FileSortField
import com.cryptplayer.android.model.LocalAppLanguage
import com.cryptplayer.android.model.MediaKind
import com.cryptplayer.android.model.RemoteFile
import com.cryptplayer.android.viewmodel.CryptPlayerViewModel
import com.cryptplayer.android.viewmodel.RepeatMode
import com.cryptplayer.android.viewmodel.UiState

private enum class AppTab(val icon: ImageVector) {
    FILES(Icons.Default.Folder),
    FAVORITES(Icons.Default.Star),
    SETTINGS(Icons.Default.Settings);

    fun label(lang: AppLanguage): String = when (this) {
        FILES -> lang.t("Files", "ファイル")
        FAVORITES -> lang.t("Favorites", "お気に入り")
        SETTINGS -> lang.t("Settings", "設定")
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CryptPlayerAppScreen(
    vm: CryptPlayerViewModel,
    memoryImageLoader: ImageLoader
) {
    val ui by vm.ui.collectAsState()
    val lang = LocalAppLanguage.current
    var selectedTab by remember { mutableStateOf(AppTab.FILES) }

    LaunchedEffect(ui.hasConfig) {
        if (!ui.hasConfig) selectedTab = AppTab.SETTINGS
    }

    Box(modifier = Modifier.fillMaxSize()) {
        Scaffold(
            bottomBar = {
                Column {
                    if (ui.currentAudioTrack != null) {
                        MiniAudioBar(ui = ui, vm = vm)
                    }
                    NavigationBar {
                        AppTab.entries.forEach { tab ->
                            val tabLabel = tab.label(lang)
                            NavigationBarItem(
                                selected = selectedTab == tab,
                                onClick = { selectedTab = tab },
                                icon = { Icon(tab.icon, contentDescription = tabLabel) },
                                label = { Text(tabLabel) }
                            )
                        }
                    }
                }
            }
        ) { padding ->
            Box(modifier = Modifier.fillMaxSize().padding(padding)) {
                when (selectedTab) {
                    AppTab.FILES -> FileBrowserScreen(ui = ui, vm = vm, imageLoader = memoryImageLoader)
                    AppTab.FAVORITES -> FavoritesScreen(ui = ui, vm = vm, onOpenFolder = {
                        vm.navigateTo(it)
                        selectedTab = AppTab.FILES
                    })
                    AppTab.SETTINGS -> SettingsScreen(ui = ui, vm = vm)
                }

                if (ui.operationBanner != null) {
                    Surface(
                        modifier = Modifier.align(Alignment.TopCenter).padding(top = 12.dp),
                        shape = RoundedCornerShape(24.dp),
                        tonalElevation = 6.dp
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                            Text(ui.operationBanner ?: "", style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }
            }
        }

        // Full-screen Video Overlay
        ui.activeVideo?.let { session ->
            VideoPlayerOverlay(session = session, vm = vm, onClose = { vm.closeVideo() })
        }

        // Full-screen Preview Overlay
        ui.activePreview?.let { session ->
            FilePreviewOverlay(
                session = session,
                vm = vm,
                memoryImageLoader = memoryImageLoader,
                onClose = { vm.closePreview() }
            )
        }

        // Full Audio Player Modal Sheet
        if (ui.showFullAudioSheet && ui.currentAudioTrack != null) {
            ModalBottomSheet(onDismissRequest = { vm.showFullAudioSheet(false) }) {
                FullAudioPlayerContent(ui = ui, vm = vm)
            }
        }

        // File Detail Dialog
        ui.detailFile?.let { file ->
            FileDetailDialog(file = file, ui = ui, vm = vm, onDismiss = { vm.showDetail(null) })
        }

        // Global Error Dialog
        ui.errorMessage?.let { msg ->
            AlertDialog(
                onDismissRequest = { vm.clearError() },
                confirmButton = { TextButton(onClick = { vm.clearError() }) { Text("OK") } },
                title = { Text(lang.t("Error", "エラー")) },
                text = { Text(msg) }
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun FileBrowserScreen(
    ui: UiState,
    vm: CryptPlayerViewModel,
    imageLoader: ImageLoader
) {
    val context = LocalContext.current
    val lang = LocalAppLanguage.current
    var showSortMenu by remember { mutableStateOf(false) }
    var showAddMenu by remember { mutableStateOf(false) }
    var showNewFolderDialog by remember { mutableStateOf(false) }
    var newFolderName by remember { mutableStateOf("") }

    var contextTarget by remember { mutableStateOf<RemoteFile?>(null) }
    var renameTarget by remember { mutableStateOf<RemoteFile?>(null) }
    var renameText by remember { mutableStateOf("") }
    var moveTarget by remember { mutableStateOf<RemoteFile?>(null) }
    var moveDest by remember { mutableStateOf("") }
    var deleteTarget by remember { mutableStateOf<RemoteFile?>(null) }

    val uploadLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        vm.isAwaitingSystemPicker = false
        if (uris.isNotEmpty()) vm.uploadUris(uris)
    }

    val remoteName = ui.selectedRemote?.name ?: ""
    val displayedFiles = remember(
        ui.files, ui.searchQuery, ui.isRecursiveSearch, ui.recursiveResults, ui.sortField, ui.sortAscending
    ) {
        val q = ui.searchQuery.trim()
        val raw = when {
            ui.isRecursiveSearch && q.isNotEmpty() -> ui.recursiveResults
            q.isNotEmpty() -> ui.files.filter { it.name.contains(q, ignoreCase = true) }
            else -> ui.files
        }
        SecureStorage.sortFiles(raw, ui.sortField, ui.sortAscending)
    }

    Column(modifier = Modifier.fillMaxSize()) {
        TopAppBar(
            title = {
                Text(
                    if (ui.currentPath.isEmpty()) ui.selectedRemote?.name ?: "CryptPlayer"
                    else ui.currentPath.substringAfterLast('/'),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            },
            navigationIcon = {
                if (ui.currentPath.isNotEmpty()) {
                    IconButton(onClick = { vm.navigateUp() }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = lang.t("Back", "戻る"))
                    }
                }
            },
            actions = {
                if (ui.hasConfig) {
                    IconButton(onClick = { vm.loadDirectory(forceRefresh = true) }) {
                        Icon(Icons.Default.Refresh, contentDescription = lang.t("Refresh", "更新"))
                    }
                    if (ui.allowFileMutations) {
                        Box {
                            IconButton(onClick = { showAddMenu = true }) {
                                Icon(Icons.Default.Add, contentDescription = lang.t("Add", "追加"))
                            }
                            DropdownMenu(expanded = showAddMenu, onDismissRequest = { showAddMenu = false }) {
                                DropdownMenuItem(
                                    text = { Text(lang.t("Upload Files", "ファイルをアップロード")) },
                                    leadingIcon = { Icon(Icons.Default.UploadFile, null) },
                                    onClick = {
                                        showAddMenu = false
                                        vm.isAwaitingSystemPicker = true
                                        uploadLauncher.launch(arrayOf("*/*"))
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text(lang.t("New Folder", "新規フォルダ作成")) },
                                    leadingIcon = { Icon(Icons.Default.CreateNewFolder, null) },
                                    onClick = {
                                        showAddMenu = false
                                        newFolderName = ""
                                        showNewFolderDialog = true
                                    }
                                )
                            }
                        }
                    }
                    Box {
                        IconButton(onClick = { showSortMenu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = lang.t("Menu", "メニュー"))
                        }
                        DropdownMenu(expanded = showSortMenu, onDismissRequest = { showSortMenu = false }) {
                            DropdownMenuItem(
                                text = { Text(if (ui.viewMode == BrowserViewMode.LIST) lang.t("Switch to Grid View", "グリッド表示に切替") else lang.t("Switch to List View", "リスト表示に切替")) },
                                leadingIcon = {
                                    Icon(
                                        if (ui.viewMode == BrowserViewMode.LIST) Icons.Default.GridView else Icons.Default.ViewList,
                                        null
                                    )
                                },
                                onClick = {
                                    vm.toggleViewMode()
                                    showSortMenu = false
                                }
                            )
                            HorizontalDivider()
                            FileSortField.entries.forEach { field ->
                                val selected = ui.sortField == field
                                val fieldLabel = field.label(lang)
                                DropdownMenuItem(
                                    text = {
                                        Text(
                                            if (selected) "$fieldLabel (${if (ui.sortAscending) "↑" else "↓"})"
                                            else fieldLabel
                                        )
                                    },
                                    onClick = {
                                        vm.setSort(field)
                                        showSortMenu = false
                                    }
                                )
                            }
                        }
                    }
                }
            }
        )

        if (!ui.hasConfig) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    lang.t("Please import your rclone.conf from the Settings tab.", "「設定」タブから rclone.conf をインポートしてください。"),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(24.dp)
                )
            }
            return
        }

        // Search bar + Recursive toggle
        OutlinedTextField(
            value = ui.searchQuery,
            onValueChange = { vm.updateSearchQuery(it) },
            placeholder = { Text(lang.t("Search by filename", "ファイル名で検索")) },
            singleLine = true,
            leadingIcon = { Icon(Icons.Default.Search, null) },
            trailingIcon = {
                if (ui.searchQuery.isNotEmpty()) {
                    IconButton(onClick = { vm.updateSearchQuery("") }) {
                        Icon(Icons.Default.Clear, contentDescription = lang.t("Clear", "クリア"))
                    }
                }
            },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)
        )

        if (ui.searchQuery.isNotBlank()) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    if (ui.isRecursiveSearch) lang.t("Searching across subfolders", "サブフォルダ横断検索中") else lang.t("Current folder only", "現在のフォルダ内のみ"),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                TextButton(onClick = {
                    if (ui.isRecursiveSearch) vm.disableRecursiveSearch() else vm.runRecursiveSearch()
                }) {
                    Text(if (ui.isRecursiveSearch) lang.t("This folder only", "このフォルダのみ") else lang.t("Include subfolders", "サブフォルダも検索"))
                }
            }
        }

        val continueList = remember(ui.playbackPositions, remoteName, ui.currentPath, ui.searchQuery) {
            if (ui.currentPath.isNotEmpty() || ui.searchQuery.isNotBlank() || remoteName.isEmpty()) {
                emptyList()
            } else {
                val prefix = "$remoteName|"
                ui.playbackPositions.entries
                    .filter { it.key.startsWith(prefix) }
                    .sortedByDescending { it.value.updatedAt }
                    .take(8)
                    .map { (k, progress) ->
                        val path = k.removePrefix(prefix)
                        val name = path.substringAfterLast('/')
                        RemoteFile(path, name, 0L, "", "", false) to progress
                    }
            }
        }

        if (continueList.isNotEmpty()) {
            Column(modifier = Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 4.dp)) {
                Text(
                    lang.t("Continue Watching / Listening", "続きから再生"),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                )
                LazyRow(
                    contentPadding = PaddingValues(horizontal = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    items(continueList, key = { it.first.path }) { (file, progress) ->
                        ElevatedCard(
                            modifier = Modifier
                                .width(176.dp)
                                .combinedClickable(
                                    onClick = { vm.openFile(file, listOf(file)) },
                                    onLongClick = { vm.clearPlaybackProgress(remoteName, file.path) }
                                )
                        ) {
                            Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Icon(
                                        mediaIcon(file.mediaKind),
                                        contentDescription = null,
                                        tint = mediaTint(file.mediaKind),
                                        modifier = Modifier.size(16.dp)
                                    )
                                    Text(file.name, style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                                LinearProgressIndicator(progress = { progress.fraction }, modifier = Modifier.fillMaxWidth())
                                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                    Text(formatMs(progress.positionMs), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    Text(formatMs(progress.durationMs), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                        }
                    }
                }
            }
        }

        when {
            ui.isLoading && displayedFiles.isEmpty() -> {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator()
                }
            }
            displayedFiles.isEmpty() -> {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(lang.t("No files here", "ファイルがありません"), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            ui.viewMode == BrowserViewMode.LIST -> {
                LazyColumn(modifier = Modifier.fillMaxSize()) {
                    items(displayedFiles, key = { it.path }) { file ->
                        val isFav = ui.favorites.any { it.id == "$remoteName|${file.path}" }
                        val isOffline = !file.isDir && ui.offlineEntries.any { it.id == "$remoteName|${file.path}" && !it.isExpired }
                        val progress = ui.playbackPositions["$remoteName|${file.path}"]?.fraction
                        FileRowItem(
                            file = file,
                            isFavorite = isFav,
                            isOfflineSaved = isOffline,
                            resumeFraction = progress,
                            onClick = { vm.openFile(file, displayedFiles) },
                            onLongClick = { contextTarget = file }
                        )
                        HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }
            }
            else -> {
                LazyVerticalGrid(
                    columns = GridCells.Adaptive(minSize = 112.dp),
                    contentPadding = PaddingValues(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.fillMaxSize()
                ) {
                    items(displayedFiles, key = { it.path }) { file ->
                        val isFav = ui.favorites.any { it.id == "$remoteName|${file.path}" }
                        val progress = ui.playbackPositions["$remoteName|${file.path}"]?.fraction
                        val allowThumb = !(ui.cellularDataSaverEnabled && ui.isOnMeteredNetwork)
                        val url = remember(ui.serverAddress, file.path, allowThumb) {
                            if (allowThumb && file.mediaKind == MediaKind.IMAGE && file.size <= 12L * 1024 * 1024 && ui.serverAddress.isNotEmpty()) {
                                vm.repo.streamUrl(file)
                            } else null
                        }

                        ElevatedCard(
                            modifier = Modifier
                                .fillMaxWidth()
                                .combinedClickable(
                                    onClick = { vm.openFile(file, displayedFiles) },
                                    onLongClick = { contextTarget = file }
                                )
                        ) {
                            Column(modifier = Modifier.padding(8.dp)) {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(96.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(mediaTint(file.mediaKind).copy(alpha = 0.16f)),
                                    contentAlignment = Alignment.Center
                                ) {
                                    if (url != null) {
                                        SubcomposeAsyncImage(
                                            model = ImageRequest.Builder(context)
                                                .data(url)
                                                .size(280)
                                                .diskCachePolicy(CachePolicy.DISABLED)
                                                .memoryCachePolicy(CachePolicy.ENABLED)
                                                .build(),
                                            imageLoader = imageLoader,
                                            contentDescription = file.name,
                                            contentScale = ContentScale.Crop,
                                            modifier = Modifier.fillMaxSize()
                                        )
                                    } else {
                                        Icon(
                                            mediaIcon(file.mediaKind),
                                            contentDescription = null,
                                            tint = mediaTint(file.mediaKind),
                                            modifier = Modifier.size(36.dp)
                                        )
                                    }
                                    if (isFav) {
                                        Icon(
                                            Icons.Default.Star,
                                            contentDescription = null,
                                            tint = Color(0xFFFFC107),
                                            modifier = Modifier.align(Alignment.TopEnd).padding(4.dp).size(16.dp)
                                        )
                                    }
                                }
                                Spacer(Modifier.height(6.dp))
                                Text(file.name, style = MaterialTheme.typography.labelMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                Text(file.formattedSize, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                if (progress != null && progress > 0.01f) {
                                    Spacer(Modifier.height(4.dp))
                                    LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Long-press action sheet
    contextTarget?.let { target ->
        val isFav = ui.favorites.any { it.id == "$remoteName|${target.path}" }
        AlertDialog(
            onDismissRequest = { contextTarget = null },
            confirmButton = { TextButton(onClick = { contextTarget = null }) { Text(lang.t("Close", "閉じる")) } },
            title = { Text(target.name, maxLines = 2, overflow = TextOverflow.Ellipsis) },
            text = {
                Column {
                    ListItem(
                        headlineContent = { Text(lang.t("Details", "詳細情報")) },
                        leadingContent = { Icon(Icons.Default.Info, null) },
                        modifier = Modifier.clickable {
                            contextTarget = null
                            vm.showDetail(target)
                        }
                    )
                    ListItem(
                        headlineContent = { Text(if (isFav) lang.t("Remove from Favorites", "お気に入りから削除") else lang.t("Add to Favorites", "お気に入りに追加")) },
                        leadingContent = { Icon(if (isFav) Icons.Default.StarOutline else Icons.Default.Star, null) },
                        modifier = Modifier.clickable {
                            vm.toggleFavorite(target)
                            contextTarget = null
                        }
                    )
                    if (!target.isDir) {
                        val isOffline = ui.offlineEntries.any { it.id == "$remoteName|${target.path}" && !it.isExpired }
                        ListItem(
                            headlineContent = { Text(if (isOffline) lang.t("Remove Offline Copy", "オフライン保存を削除") else lang.t("Save Offline (AES Encrypted)", "オフライン保存（AES暗号化）")) },
                            leadingContent = { Icon(if (isOffline) Icons.Default.DeleteOutline else Icons.Default.DownloadForOffline, null) },
                            modifier = Modifier.clickable {
                                if (isOffline) vm.removeFromOfflineVault(target) else vm.saveToOfflineVault(target)
                                contextTarget = null
                            }
                        )
                    }
                    if (ui.allowFileMutations) {
                        ListItem(
                            headlineContent = { Text(lang.t("Rename", "名前を変更")) },
                            leadingContent = { Icon(Icons.Default.Edit, null) },
                            modifier = Modifier.clickable {
                                renameText = target.name
                                renameTarget = target
                                contextTarget = null
                            }
                        )
                        ListItem(
                            headlineContent = { Text(lang.t("Move...", "移動...")) },
                            leadingContent = { Icon(Icons.Default.DriveFileMove, null) },
                            modifier = Modifier.clickable {
                                moveDest = target.path.substringBeforeLast('/', "")
                                moveTarget = target
                                contextTarget = null
                            }
                        )
                        ListItem(
                            headlineContent = { Text(lang.t("Delete", "削除"), color = MaterialTheme.colorScheme.error) },
                            leadingContent = { Icon(Icons.Default.Delete, null, tint = MaterialTheme.colorScheme.error) },
                            modifier = Modifier.clickable {
                                deleteTarget = target
                                contextTarget = null
                            }
                        )
                    }
                }
            }
        )
    }

    if (showNewFolderDialog) {
        AlertDialog(
            onDismissRequest = { showNewFolderDialog = false },
            confirmButton = {
                TextButton(onClick = {
                    vm.createFolder(newFolderName)
                    showNewFolderDialog = false
                }) { Text(lang.t("Create", "作成")) }
            },
            dismissButton = { TextButton(onClick = { showNewFolderDialog = false }) { Text(lang.t("Cancel", "キャンセル")) } },
            title = { Text(lang.t("New Folder", "新規フォルダ作成")) },
            text = {
                OutlinedTextField(
                    value = newFolderName,
                    onValueChange = { newFolderName = it },
                    label = { Text(lang.t("Folder name", "フォルダ名")) },
                    singleLine = true
                )
            }
        )
    }

    renameTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { renameTarget = null },
            confirmButton = {
                TextButton(onClick = {
                    val parent = target.path.substringBeforeLast('/', "")
                    val clean = renameText.trim().trim('/')
                    if (clean.isNotEmpty()) {
                        val dest = if (parent.isEmpty()) clean else "$parent/$clean"
                        vm.renameOrMove(target, dest)
                    }
                    renameTarget = null
                }) { Text(lang.t("Rename", "変更")) }
            },
            dismissButton = { TextButton(onClick = { renameTarget = null }) { Text(lang.t("Cancel", "キャンセル")) } },
            title = { Text(lang.t("Rename", "名前の変更")) },
            text = {
                OutlinedTextField(value = renameText, onValueChange = { renameText = it }, singleLine = true)
            }
        )
    }

    moveTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { moveTarget = null },
            confirmButton = {
                TextButton(onClick = {
                    val cleanDir = moveDest.trim().trim('/')
                    val dest = if (cleanDir.isEmpty()) target.name else "$cleanDir/${target.name}"
                    vm.renameOrMove(target, dest)
                    moveTarget = null
                }) { Text(lang.t("Move", "移動")) }
            },
            dismissButton = { TextButton(onClick = { moveTarget = null }) { Text(lang.t("Cancel", "キャンセル")) } },
            title = { Text(lang.t("Destination Folder Path", "移動先フォルダパス")) },
            text = {
                OutlinedTextField(
                    value = moveDest,
                    onValueChange = { moveDest = it },
                    placeholder = { Text(lang.t("e.g. Archive/2026 (blank for root)", "例: Archive/2026（空欄でルート）")) },
                    singleLine = true
                )
            }
        )
    }

    deleteTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { deleteTarget = null },
            confirmButton = {
                TextButton(onClick = {
                    vm.deleteItem(target)
                    deleteTarget = null
                }) { Text(lang.t("Delete", "削除"), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { deleteTarget = null }) { Text(lang.t("Cancel", "キャンセル")) } },
            title = { Text(lang.t("Delete \"${target.name}\"?", "「${target.name}」を削除しますか？")) },
            text = {
                Text(
                    if (target.isDir) lang.t("All files inside this folder will also be permanently deleted.", "フォルダ内のすべてのファイルも完全に削除されます。")
                    else lang.t("The encrypted file on the remote will be permanently deleted.", "リモート上の暗号化ファイルが完全に削除されます。")
                )
            }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FavoritesScreen(
    ui: UiState,
    vm: CryptPlayerViewModel,
    onOpenFolder: (String) -> Unit
) {
    val lang = LocalAppLanguage.current
    val remoteName = ui.selectedRemote?.name ?: ""
    val favs = ui.favorites.filter { it.remoteName == remoteName }

    Column(modifier = Modifier.fillMaxSize()) {
        TopAppBar(title = { Text(lang.t("Favorites", "お気に入り")) })
        if (favs.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    lang.t("Long-press any file or folder to add it to Favorites (encrypted in Keystore).", "ファイルやフォルダを長押ししてお気に入りに追加できます（Keystore 暗号化保存）"),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(24.dp)
                )
            }
        } else {
            val remoteFiles = favs.map { it.toRemoteFile() }
            LazyColumn(modifier = Modifier.fillMaxSize()) {
                items(favs, key = { it.id }) { entry ->
                    val file = entry.toRemoteFile()
                    val progress = ui.playbackPositions[entry.id]?.fraction
                    FileRowItem(
                        file = file,
                        isFavorite = true,
                        resumeFraction = progress,
                        onClick = {
                            if (file.isDir) onOpenFolder(file.path) else vm.openFile(file, remoteFiles)
                        },
                        onLongClick = { vm.toggleFavorite(file) }
                    )
                    HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsScreen(ui: UiState, vm: CryptPlayerViewModel) {
    val context = LocalContext.current
    val focusManager = LocalFocusManager.current
    val lang = LocalAppLanguage.current
    var configInput by remember { mutableStateOf("") }
    var statusMessage by remember { mutableStateOf<String?>(null) }
    var showMutationConfirm by remember { mutableStateOf(false) }
    var showClearConfirm by remember { mutableStateOf(false) }
    var pendingEncryptedConf by remember { mutableStateOf<String?>(null) }
    var pendingClearInput by remember { mutableStateOf(false) }
    var decryptPassword by remember { mutableStateOf("") }
    var showGraceMenu by remember { mutableStateOf(false) }
    var showVaultTTLMenu by remember { mutableStateOf(false) }

    fun handleConfigSubmission(raw: String, clearInput: Boolean) {
        if (vm.isConfigEncrypted(raw)) {
            pendingEncryptedConf = raw
            pendingClearInput = clearInput
            decryptPassword = ""
            return
        }
        vm.importConfig(
            content = raw,
            onSuccess = {
                if (clearInput) configInput = ""
                statusMessage = lang.t("Encrypted rclone.conf in Keystore and started the local decryption server.", "rclone.conf を暗号化保存し、ローカル復号サーバーを起動しました。")
            },
            onError = { statusMessage = lang.t("Import failed: $it", "インポート失敗: $it") }
        )
    }

    val filePicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        vm.isAwaitingSystemPicker = false
        if (uri == null) return@rememberLauncherForActivityResult
        runCatching {
            context.contentResolver.openInputStream(uri)?.use { it.readBytes().toString(Charsets.UTF_8) }
                ?: throw IllegalStateException(lang.t("Failed to read file.", "ファイルを読み込めませんでした。"))
        }.onSuccess { content ->
            handleConfigSubmission(content, clearInput = false)
        }.onFailure {
            statusMessage = lang.t("Read failed: ${it.message}", "読み込み失敗: ${it.message}")
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
    ) {
        TopAppBar(title = { Text(lang.t("Settings", "設定")) })

        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            // Engine Status Card
            ElevatedCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(lang.t("Embedded Engine", "組み込みエンジン状態"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    Text(
                        if (ui.serverRunning) lang.t("Running (${ui.serverAddress})", "稼働中 (${ui.serverAddress})") else lang.t("Stopped", "停止中"),
                        fontFamily = FontFamily.Monospace,
                        style = MaterialTheme.typography.bodySmall
                    )
                    ui.selectedRemote?.let {
                        Text(lang.t("Active Remote: ${it.name}: (${it.displayBadge})", "接続先: ${it.name}: (${it.displayBadge})"), style = MaterialTheme.typography.bodyMedium)
                    }
                    if (ui.hasConfig) {
                        OutlinedButton(onClick = { vm.restartServer() }, modifier = Modifier.fillMaxWidth()) {
                            Text(lang.t("Restart Local Server", "ローカルサーバーを再起動"))
                        }
                    }
                }
            }

            // Remotes Card
            if (ui.remotes.isNotEmpty()) {
                ElevatedCard(modifier = Modifier.fillMaxWidth()) {
                    Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(lang.t("Detected Remotes", "検出されたリモート"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                        ui.remotes.forEach { remote ->
                            val selected = ui.selectedRemote?.name == remote.name
                            ListItem(
                                headlineContent = { Text("${remote.name} (${remote.displayBadge})") },
                                supportingContent = remote.targetRemote?.let { { Text("→ $it") } },
                                trailingContent = {
                                    if (selected) Icon(Icons.Default.CheckCircle, null, tint = MaterialTheme.colorScheme.primary)
                                },
                                modifier = Modifier.clickable { vm.selectRemote(remote) }
                            )
                        }
                    }
                }
            }

            // Language Card
            ElevatedCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(lang.t("Language / 言語", "言語 / Language"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        AppLanguage.entries.forEach { option ->
                            FilterChip(
                                selected = ui.appLanguage == option,
                                onClick = { vm.setAppLanguage(option) },
                                label = { Text(option.displayName) },
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }
                }
            }

            // Privacy & Power Card
            ElevatedCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(lang.t("Privacy & Power", "プライバシー・省電力"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    SettingSwitchRow(
                        title = lang.t("Biometric / Device Lock", "生体認証 / 端末ロック"),
                        subtitle = lang.t("Require fingerprint, face unlock, or passcode when returning to the app", "アプリ復帰時に指紋・顔認証またはパスコードを要求"),
                        checked = ui.appLockEnabled,
                        onCheckedChange = { enable ->
                            if (!enable) {
                                vm.setAppLockEnabled(false)
                            } else {
                                val authenticators = BiometricManager.Authenticators.BIOMETRIC_WEAK or
                                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
                                val canAuth = BiometricManager.from(context).canAuthenticate(authenticators)
                                if (canAuth == BiometricManager.BIOMETRIC_SUCCESS) {
                                    vm.setAppLockEnabled(true)
                                } else {
                                    statusMessage = lang.t("Biometric or screen lock is not set up on this device.", "この端末では生体認証または画面ロックが設定されていないため有効化できません。")
                                }
                            }
                        }
                    )
                    if (ui.appLockEnabled) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(lang.t("Lock Grace Period", "ロックまでの待機時間"), style = MaterialTheme.typography.bodyMedium)
                            Box {
                                val label = when (ui.lockGracePeriodSeconds) {
                                    60 -> lang.t("1 minute", "1分後")
                                    300 -> lang.t("5 minutes", "5分後")
                                    else -> lang.t("Immediate", "即時")
                                }
                                TextButton(onClick = { showGraceMenu = true }) { Text(label) }
                                DropdownMenu(expanded = showGraceMenu, onDismissRequest = { showGraceMenu = false }) {
                                    DropdownMenuItem(text = { Text(lang.t("Immediate", "即時")) }, onClick = { vm.setLockGracePeriodSeconds(0); showGraceMenu = false })
                                    DropdownMenuItem(text = { Text(lang.t("1 minute", "1分後")) }, onClick = { vm.setLockGracePeriodSeconds(60); showGraceMenu = false })
                                    DropdownMenuItem(text = { Text(lang.t("5 minutes", "5分後")) }, onClick = { vm.setLockGracePeriodSeconds(300); showGraceMenu = false })
                                }
                            }
                        }
                    }
                    HorizontalDivider()
                    SettingSwitchRow(
                        title = lang.t("Hide Lock Screen Metadata", "通知・ロック画面のファイル名を隠す"),
                        subtitle = lang.t("Prevent decrypted filenames from appearing in notifications and Lock Screen", "通知バーやロック画面に復号ファイル名を表示しない"),
                        checked = ui.hideLockScreenMetadata,
                        onCheckedChange = { vm.setHideLockScreenMetadata(it) }
                    )
                    HorizontalDivider()
                    SettingSwitchRow(
                        title = lang.t("Auto-Stop Server in Background", "バックグラウンド時にサーバー自動停止"),
                        subtitle = lang.t("Stop the local server when idle in background to save RAM and battery", "再生中でない場合は復号サーバーを停止しメモリ・電力を節約"),
                        checked = ui.autoStopServerInBackground,
                        onCheckedChange = { vm.setAutoStopServerInBackground(it) }
                    )
                    HorizontalDivider()
                    SettingSwitchRow(
                        title = lang.t("Smart Cellular Data & Power Saver", "スマート省通信・省電力モード"),
                        subtitle = lang.t("Skip auto thumbnails and reduce prefetch on metered networks", "モバイル回線時はサムネイル自動取得をオフにし、先読みを縮小して通信量と電力を節約"),
                        checked = ui.cellularDataSaverEnabled,
                        onCheckedChange = { vm.setCellularDataSaverEnabled(it) }
                    )
                    HorizontalDivider()
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(lang.t("Offline Vault Expiration", "オフライン Vault 有効期限"), style = MaterialTheme.typography.bodyMedium)
                        Box {
                            val ttlLabel = when (ui.vaultDefaultTTLHours) {
                                24 -> lang.t("24 hours", "24時間")
                                168 -> lang.t("7 days", "7日間")
                                else -> lang.t("Never", "無期限")
                            }
                            TextButton(onClick = { showVaultTTLMenu = true }) { Text(ttlLabel) }
                            DropdownMenu(expanded = showVaultTTLMenu, onDismissRequest = { showVaultTTLMenu = false }) {
                                DropdownMenuItem(text = { Text(lang.t("24 hours", "24時間")) }, onClick = { vm.setVaultDefaultTTLHours(24); showVaultTTLMenu = false })
                                DropdownMenuItem(text = { Text(lang.t("7 days", "7日間")) }, onClick = { vm.setVaultDefaultTTLHours(168); showVaultTTLMenu = false })
                                DropdownMenuItem(text = { Text(lang.t("Never", "無期限")) }, onClick = { vm.setVaultDefaultTTLHours(0); showVaultTTLMenu = false })
                            }
                        }
                    }
                }
            }

            // Advanced Read-Only Protection Card
            ElevatedCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(lang.t("Advanced (Backup Protection)", "高度な機能（バックアップ保護）"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    SettingSwitchRow(
                        title = lang.t("Allow File Modifications & Deletion", "ファイルの変更・編集・削除を許可"),
                        subtitle = lang.t("Recommended OFF (read-only). Enable to allow upload, create, edit, move, and delete.", "通常はオフ（読み取り専用）を推奨。オンにするとアップロード・作成・編集・移動・削除が使えます。"),
                        checked = ui.allowFileMutations,
                        onCheckedChange = { enable ->
                            if (enable) showMutationConfirm = true else vm.setAllowFileMutations(false)
                        }
                    )
                }
            }

            // rclone.conf Import Card
            ElevatedCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(lang.t("Import rclone.conf", "rclone.conf インポート"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                        TextButton(onClick = { focusManager.clearFocus() }) {
                            Text(lang.t("Hide Keyboard", "キーボードを閉じる"))
                        }
                    }
                    Text(
                        lang.t("Encrypted in Android Keystore (AES-256-GCM) and never sent to any external server.", "Android Keystore (AES-256-GCM) に暗号化保存され、外部サーバーには一切送信されません。"),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    OutlinedButton(
                        onClick = {
                            focusManager.clearFocus()
                            vm.isAwaitingSystemPicker = true
                            filePicker.launch(arrayOf("*/*"))
                        },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Icon(Icons.Default.UploadFile, null)
                        Spacer(Modifier.width(8.dp))
                        Text(lang.t("Import from File (rclone.conf)", "ファイルから読み込む (rclone.conf 等)"))
                    }
                    OutlinedTextField(
                        value = configInput,
                        onValueChange = { configInput = it },
                        placeholder = { Text("[gdrive]\ntype = drive\n...\n[gdrive-crypt]\ntype = crypt") },
                        textStyle = LocalTextStyle.current.copy(fontFamily = FontFamily.Monospace),
                        modifier = Modifier.fillMaxWidth().heightIn(min = 140.dp, max = 220.dp)
                    )
                    Button(
                        onClick = {
                            focusManager.clearFocus()
                            handleConfigSubmission(configInput, clearInput = true)
                        },
                        enabled = configInput.isNotBlank(),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(lang.t("Save Encrypted & Connect", "暗号化保存して接続"))
                    }
                }
            }

            if (ui.offlineEntries.isNotEmpty()) {
                OutlinedButton(
                    onClick = {
                        vm.wipeOfflineVault()
                        statusMessage = lang.t("All encrypted Offline Vault data has been deleted.", "暗号化オフライン Vault のデータをすべて削除しました。")
                    },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(lang.t("Clear Offline Vault (${ui.offlineEntries.size} items)", "オフライン Vault を空にする (${ui.offlineEntries.size}件)"))
                }
            }

            if (ui.hasConfig) {
                OutlinedButton(
                    onClick = { showClearConfirm = true },
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(lang.t("Delete rclone.conf & History", "rclone.conf と履歴を完全削除"))
                }
            }
        }
    }

    if (showMutationConfirm) {
        AlertDialog(
            onDismissRequest = { showMutationConfirm = false },
            confirmButton = {
                TextButton(onClick = {
                    vm.setAllowFileMutations(true)
                    showMutationConfirm = false
                }) { Text(lang.t("Enable", "有効にする"), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { showMutationConfirm = false }) { Text(lang.t("Cancel", "キャンセル")) } },
            title = { Text(lang.t("Enable File Modifications?", "高度な機能を有効にしますか？")) },
            text = { Text(lang.t("You will be able to upload, edit, move, and delete encrypted files on your remote. Be careful with backup remotes.", "リモート上の暗号化ファイルに対してアップロード・編集・移動・削除が行えるようになります。バックアップ先の誤操作にご注意ください。")) }
        )
    }

    if (showClearConfirm) {
        AlertDialog(
            onDismissRequest = { showClearConfirm = false },
            confirmButton = {
                TextButton(onClick = {
                    vm.clearConfigAndData()
                    configInput = ""
                    showClearConfirm = false
                }) { Text(lang.t("Delete All", "完全削除"), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { showClearConfirm = false }) { Text(lang.t("Cancel", "キャンセル")) } },
            title = { Text(lang.t("Delete Configuration & History?", "設定と履歴を削除しますか？")) },
            text = { Text(lang.t("This permanently wipes saved rclone.conf, favorites, and playback history from this device.", "保存済みの rclone.conf・お気に入り・再生履歴を端末から完全消去します。")) }
        )
    }

    pendingEncryptedConf?.let { enc ->
        AlertDialog(
            onDismissRequest = { pendingEncryptedConf = null; decryptPassword = "" },
            confirmButton = {
                TextButton(onClick = {
                    val pass = decryptPassword
                    val shouldClear = pendingClearInput
                    pendingEncryptedConf = null
                    decryptPassword = ""
                    vm.decryptAndImportConfig(
                        encryptedContent = enc,
                        password = pass,
                        onSuccess = {
                            if (shouldClear) configInput = ""
                            statusMessage = lang.t("Decrypted rclone.conf in memory and saved it encrypted in Keystore.", "暗号化 rclone.conf をメモリ上で復号し、Keystore に暗号化保存しました。")
                        },
                        onError = { statusMessage = lang.t("Decryption / import failed: $it", "復号・インポート失敗: $it") }
                    )
                }) { Text(lang.t("Decrypt & Connect", "復号して接続")) }
            },
            dismissButton = {
                TextButton(onClick = { pendingEncryptedConf = null; decryptPassword = "" }) { Text(lang.t("Cancel", "キャンセル")) }
            },
            title = { Text(lang.t("Encrypted rclone.conf", "暗号化された rclone.conf")) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(lang.t("Enter your rclone config password (RCLONE_CONFIG_PASS) to decrypt in memory only.", "rclone の設定パスワード (RCLONE_CONFIG_PASS) を入力するとメモリ上のみで復号します。"), style = MaterialTheme.typography.bodySmall)
                    OutlinedTextField(
                        value = decryptPassword,
                        onValueChange = { decryptPassword = it },
                        label = { Text(lang.t("Password", "復号パスワード")) },
                        visualTransformation = PasswordVisualTransformation(),
                        singleLine = true
                    )
                }
            }
        )
    }

    statusMessage?.let { msg ->
        AlertDialog(
            onDismissRequest = { statusMessage = null },
            confirmButton = { TextButton(onClick = { statusMessage = null }) { Text("OK") } },
            title = { Text(lang.t("Notice", "通知")) },
            text = { Text(msg) }
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FileRowItem(
    file: RemoteFile,
    isFavorite: Boolean,
    isOfflineSaved: Boolean = false,
    resumeFraction: Float?,
    onClick: () -> Unit,
    onLongClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .combinedClickable(onClick = onClick, onLongClick = onLongClick)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(42.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(mediaTint(file.mediaKind).copy(alpha = 0.16f)),
            contentAlignment = Alignment.Center
        ) {
            Icon(mediaIcon(file.mediaKind), contentDescription = null, tint = mediaTint(file.mediaKind))
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    file.name,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                if (isFavorite) {
                    Spacer(Modifier.width(4.dp))
                    Icon(Icons.Default.Star, null, tint = Color(0xFFFFC107), modifier = Modifier.size(14.dp))
                }
                if (isOfflineSaved) {
                    Spacer(Modifier.width(4.dp))
                    Icon(Icons.Default.DownloadDone, null, tint = Color(0xFF4CAF50), modifier = Modifier.size(14.dp))
                }
            }
            Text(
                buildString {
                    append(file.formattedSize)
                    if (file.formattedModTime.isNotEmpty()) append(" • ${file.formattedModTime}")
                },
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            if (resumeFraction != null && resumeFraction > 0.01f) {
                Spacer(Modifier.height(4.dp))
                LinearProgressIndicator(progress = { resumeFraction }, modifier = Modifier.width(140.dp))
            }
        }
        if (file.isDir) {
            Icon(Icons.Default.ChevronRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun MiniAudioBar(ui: UiState, vm: CryptPlayerViewModel) {
    val track = ui.currentAudioTrack ?: return
    val lang = LocalAppLanguage.current
    Surface(
        tonalElevation = 4.dp,
        modifier = Modifier
            .fillMaxWidth()
            .clickable { vm.showFullAudioSheet(true) }
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(Icons.Default.MusicNote, null, tint = Color(0xFFE91E63))
            Spacer(Modifier.width(10.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(track.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelLarge)
                val progress = if (ui.audioDurationMs > 0L) ui.audioPositionMs.toFloat() / ui.audioDurationMs.toFloat() else 0f
                LinearProgressIndicator(progress = { progress.coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
            }
            IconButton(onClick = { vm.toggleAudioPlayPause() }) {
                Icon(if (ui.isAudioPlaying) Icons.Default.Pause else Icons.Default.PlayArrow, contentDescription = lang.t("Play/Pause", "再生/一時停止"))
            }
            IconButton(onClick = { vm.nextAudioTrack(true) }) {
                Icon(Icons.Default.SkipNext, contentDescription = lang.t("Next", "次へ"))
            }
            IconButton(onClick = { vm.stopAudio() }) {
                Icon(Icons.Default.Close, contentDescription = lang.t("Stop", "停止"))
            }
        }
    }
}

@Composable
private fun FullAudioPlayerContent(ui: UiState, vm: CryptPlayerViewModel) {
    val track = ui.currentAudioTrack ?: return
    val lang = LocalAppLanguage.current
    var showRates by remember { mutableStateOf(false) }

    Column(
        modifier = Modifier.fillMaxWidth().padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Icon(Icons.Default.MusicNote, null, tint = Color(0xFFE91E63), modifier = Modifier.size(64.dp))
        Text(track.name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(lang.t("Track ${ui.audioIndex + 1} / ${ui.audioQueue.size}", "トラック ${ui.audioIndex + 1} / ${ui.audioQueue.size}"), style = MaterialTheme.typography.labelSmall)

        val dur = ui.audioDurationMs.coerceAtLeast(1L)
        Slider(
            value = ui.audioPositionMs.toFloat().coerceIn(0f, dur.toFloat()),
            onValueChange = { vm.seekAudio(it.toLong()) },
            valueRange = 0f..dur.toFloat()
        )
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(formatMs(ui.audioPositionMs), style = MaterialTheme.typography.labelSmall)
            Text(formatMs(ui.audioDurationMs), style = MaterialTheme.typography.labelSmall)
        }

        Row(
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = { vm.previousAudioTrack() }) { Icon(Icons.Default.SkipPrevious, null) }
            IconButton(onClick = { vm.skipAudio(-15_000L) }) { Icon(Icons.Default.Replay10, null) }
            FilledIconButton(onClick = { vm.toggleAudioPlayPause() }, modifier = Modifier.size(56.dp)) {
                Icon(if (ui.isAudioPlaying) Icons.Default.Pause else Icons.Default.PlayArrow, null)
            }
            IconButton(onClick = { vm.skipAudio(15_000L) }) { Icon(Icons.Default.Forward10, null) }
            IconButton(onClick = { vm.nextAudioTrack(true) }) { Icon(Icons.Default.SkipNext, null) }
        }

        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            IconButton(onClick = { vm.toggleShuffle() }) {
                Icon(
                    Icons.Default.Shuffle,
                    null,
                    tint = if (ui.isShuffle) Color(0xFFE91E63) else LocalContentColor.current
                )
            }
            Box {
                TextButton(onClick = { showRates = true }) { Text("${ui.audioRate}x") }
                DropdownMenu(expanded = showRates, onDismissRequest = { showRates = false }) {
                    listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f).forEach { r ->
                        DropdownMenuItem(text = { Text("${r}x") }, onClick = {
                            vm.setAudioRate(r)
                            showRates = false
                        })
                    }
                }
            }
            IconButton(onClick = { vm.cycleRepeatMode() }) {
                Icon(
                    if (ui.repeatMode == RepeatMode.ONE) Icons.Default.RepeatOne else Icons.Default.Repeat,
                    null,
                    tint = if (ui.repeatMode != RepeatMode.OFF) Color(0xFFE91E63) else LocalContentColor.current
                )
            }
        }
        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun FileDetailDialog(
    file: RemoteFile,
    ui: UiState,
    vm: CryptPlayerViewModel,
    onDismiss: () -> Unit
) {
    val lang = LocalAppLanguage.current
    val remoteName = ui.selectedRemote?.name ?: ""
    val progress = ui.playbackPositions["$remoteName|${file.path}"]
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = { TextButton(onClick = onDismiss) { Text(lang.t("Close", "閉じる")) } },
        title = { Text(lang.t("Details", "詳細情報")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("${lang.t("Name", "名前")}: ${file.name}", style = MaterialTheme.typography.bodySmall)
                Text("${lang.t("Path", "パス")}: /${file.path}", style = MaterialTheme.typography.bodySmall)
                Text("${lang.t("Remote", "リモート")}: $remoteName:", style = MaterialTheme.typography.bodySmall)
                if (!file.isDir) Text("${lang.t("Size", "サイズ")}: ${file.formattedSize} (${file.size} bytes)", style = MaterialTheme.typography.bodySmall)
                if (file.mimeType.isNotEmpty()) Text("MIME: ${file.mimeType}", style = MaterialTheme.typography.bodySmall)
                if (file.formattedModTime.isNotEmpty()) Text("${lang.t("Date Modified", "更新日時")}: ${file.formattedModTime}", style = MaterialTheme.typography.bodySmall)
                if (progress != null) {
                    Spacer(Modifier.height(4.dp))
                    Text("${lang.t("Playback Position", "再生位置")}: ${formatMs(progress.positionMs)} / ${formatMs(progress.durationMs)}", style = MaterialTheme.typography.bodySmall)
                    TextButton(onClick = { vm.clearPlaybackProgress(remoteName, file.path) }) {
                        Text(lang.t("Reset Playback Position", "再生位置をリセット"), color = MaterialTheme.colorScheme.error)
                    }
                }
            }
        }
    )
}

@Composable
private fun SettingSwitchRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

private fun mediaIcon(kind: MediaKind): ImageVector = when (kind) {
    MediaKind.FOLDER -> Icons.Default.Folder
    MediaKind.VIDEO -> Icons.Default.Movie
    MediaKind.AUDIO -> Icons.Default.MusicNote
    MediaKind.IMAGE -> Icons.Default.Image
    MediaKind.PDF -> Icons.Default.PictureAsPdf
    MediaKind.TEXT -> Icons.Default.Description
    MediaKind.OTHER -> Icons.Default.InsertDriveFile
}

private fun mediaTint(kind: MediaKind): Color = when (kind) {
    MediaKind.FOLDER -> Color(0xFF42A5F5)
    MediaKind.VIDEO -> Color(0xFFAB47BC)
    MediaKind.AUDIO -> Color(0xFFEC407A)
    MediaKind.IMAGE -> Color(0xFFFFA726)
    MediaKind.PDF -> Color(0xFFEF5350)
    MediaKind.TEXT -> Color(0xFF26A69A)
    MediaKind.OTHER -> Color(0xFF9E9E9E)
}

private fun formatMs(ms: Long): String {
    val totalSec = (ms / 1000L).coerceAtLeast(0L)
    val mins = totalSec / 60L
    val secs = totalSec % 60L
    return "%d:%02d".format(mins, secs)
}

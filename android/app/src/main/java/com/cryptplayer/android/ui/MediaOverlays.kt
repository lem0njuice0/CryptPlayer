package com.cryptplayer.android.ui

import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.view.View
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.ImageLoader
import coil.compose.SubcomposeAsyncImage
import coil.request.CachePolicy
import coil.request.ImageRequest
import com.cryptplayer.android.model.L10n
import com.cryptplayer.android.model.LocalAppLanguage
import com.cryptplayer.android.model.MediaKind
import com.cryptplayer.android.viewmodel.CryptPlayerViewModel
import com.cryptplayer.android.viewmodel.PreviewSession
import com.cryptplayer.android.viewmodel.VideoSession
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

@OptIn(UnstableApi::class)
@Composable
fun VideoPlayerOverlay(
    session: VideoSession,
    vm: CryptPlayerViewModel,
    onClose: () -> Unit
) {
    val context = LocalContext.current
    val lang = LocalAppLanguage.current
    val ui by vm.ui.collectAsState()
    var currentIndex by remember { mutableIntStateOf(session.initialIndex) }
    var playbackRate by remember { mutableFloatStateOf(1.0f) }
    var autoPlayNext by remember { mutableStateOf(true) }
    var showRateMenu by remember { mutableStateOf(false) }
    var controlsVisible by remember { mutableStateOf(true) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    val currentFile = session.playlist.getOrNull(currentIndex) ?: session.playlist.first()

    val exoPlayer = remember {
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(15_000, 45_000, 2_000, 4_000)
            .build()
        ExoPlayer.Builder(context)
            .setLoadControl(loadControl)
            .setHandleAudioBecomingNoisy(true)
            .build()
    }

    val autoPlayNextRef = rememberUpdatedState(autoPlayNext)
    val currentIndexRef = rememberUpdatedState(currentIndex)
    val lifecycleOwner = LocalLifecycleOwner.current

    BackHandler(onBack = onClose)

    // Pause video and persist resume position when moving to background.
    DisposableEffect(lifecycleOwner, exoPlayer) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                exoPlayer.pause()
                val file = session.playlist.getOrNull(currentIndexRef.value)
                if (file != null && exoPlayer.duration > 5_000L) {
                    vm.savePlaybackProgress(session.remoteName, file.path, exoPlayer.currentPosition, exoPlayer.duration)
                }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
        }
    }

    DisposableEffect(exoPlayer) {
        val listener = object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (playbackState == Player.STATE_ENDED) {
                    val finished = session.playlist.getOrNull(currentIndexRef.value)
                    if (finished != null) {
                        vm.clearPlaybackProgress(session.remoteName, finished.path)
                    }
                    if (autoPlayNextRef.value && currentIndexRef.value + 1 < session.playlist.size) {
                        currentIndex = currentIndexRef.value + 1
                    }
                }
            }
        }
        exoPlayer.addListener(listener)
        onDispose {
            val file = session.playlist.getOrNull(currentIndexRef.value)
            if (file != null && exoPlayer.duration > 5_000L) {
                vm.savePlaybackProgress(session.remoteName, file.path, exoPlayer.currentPosition, exoPlayer.duration)
            }
            exoPlayer.removeListener(listener)
            exoPlayer.release()
        }
    }

    LaunchedEffect(currentIndex) {
        errorMsg = null
        val remote = ui.selectedRemote ?: return@LaunchedEffect
        try {
            vm.repo.ensureServerHealthy(remote)
            val url = vm.repo.streamUrl(currentFile) ?: throw IllegalStateException(L10n.t("Failed to build stream URL.", "URL生成失敗"))
            val itemBuilder = MediaItem.Builder().setUri(url)

            // Auto-attach matching external .srt / .vtt subtitles from the same folder
            val baseName = currentFile.name.substringBeforeLast('.').lowercase()
            val videoDir = currentFile.path.substringBeforeLast('/', "")
            val subtitles = session.folderFiles.filter { f ->
                !f.isDir &&
                    (f.fileExtension == "srt" || f.fileExtension == "vtt") &&
                    f.path.substringBeforeLast('/', "") == videoDir &&
                    (f.name.substringBeforeLast('.').lowercase() == baseName ||
                        f.name.substringBeforeLast('.').lowercase().startsWith("$baseName."))
            }.mapNotNull { subFile ->
                val subUrl = vm.repo.streamUrl(subFile) ?: return@mapNotNull null
                val mime = if (subFile.fileExtension == "vtt") MimeTypes.TEXT_VTT else MimeTypes.APPLICATION_SUBRIP
                MediaItem.SubtitleConfiguration.Builder(Uri.parse(subUrl))
                    .setMimeType(mime)
                    .setLabel(subFile.name)
                    .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                    .build()
            }
            if (subtitles.isNotEmpty()) {
                itemBuilder.setSubtitleConfigurations(subtitles)
            }

            exoPlayer.setMediaItem(itemBuilder.build())
            exoPlayer.playbackParameters = PlaybackParameters(playbackRate)
            exoPlayer.prepare()
            val saved = ui.playbackPositions["${session.remoteName}|${currentFile.path}"]?.positionMs
            if (saved != null && saved >= 3_000L) {
                exoPlayer.seekTo(saved)
            }
            exoPlayer.playWhenReady = true
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            errorMsg = e.message
        }
    }

    // Periodic encrypted resume save every 10 seconds
    LaunchedEffect(currentIndex) {
        while (isActive) {
            delay(10_000L)
            if (exoPlayer.duration > 5_000L) {
                vm.savePlaybackProgress(session.remoteName, currentFile.path, exoPlayer.currentPosition, exoPlayer.duration)
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .systemBarsPadding()
    ) {
        if (errorMsg != null) {
            Column(
                modifier = Modifier.align(Alignment.Center).padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(errorMsg ?: "", color = Color.White)
                Spacer(Modifier.height(12.dp))
                Button(onClick = onClose) { Text(lang.t("Close", "閉じる")) }
            }
        } else {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        player = exoPlayer
                        useController = true
                        keepScreenOn = true
                        setControllerVisibilityListener(
                            PlayerView.ControllerVisibilityListener { visibility ->
                                controlsVisible = (visibility == View.VISIBLE)
                            }
                        )
                    }
                },
                modifier = Modifier.fillMaxSize()
            )
        }

        // Top bar synchronized with ExoPlayer's native controller fade-in / fade-out
        AnimatedVisibility(
            visible = controlsVisible || errorMsg != null,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.TopCenter)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(Color.Black.copy(alpha = 0.55f))
                    .padding(horizontal = 8.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                IconButton(onClick = onClose) {
                    Icon(Icons.Default.Close, contentDescription = lang.t("Close", "閉じる"), tint = Color.White)
                }

                Column(modifier = Modifier.weight(1f).padding(start = 4.dp)) {
                    Text(
                        currentFile.name,
                        color = Color.White,
                        style = MaterialTheme.typography.labelLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    if (session.playlist.size > 1) {
                        Text(
                            "${currentIndex + 1} / ${session.playlist.size}",
                            color = Color.White.copy(alpha = 0.7f),
                            style = MaterialTheme.typography.labelSmall
                        )
                    }
                }

                if (session.playlist.size > 1) {
                    IconButton(
                        onClick = {
                            if (currentIndex > 0) {
                                if (exoPlayer.duration > 5_000L) {
                                    vm.savePlaybackProgress(session.remoteName, currentFile.path, exoPlayer.currentPosition, exoPlayer.duration)
                                }
                                currentIndex--
                            }
                        },
                        enabled = currentIndex > 0
                    ) {
                        Icon(Icons.Default.SkipPrevious, contentDescription = lang.t("Previous video", "前の動画"), tint = Color.White)
                    }
                    IconButton(
                        onClick = {
                            if (currentIndex + 1 < session.playlist.size) {
                                if (exoPlayer.duration > 5_000L) {
                                    vm.savePlaybackProgress(session.remoteName, currentFile.path, exoPlayer.currentPosition, exoPlayer.duration)
                                }
                                currentIndex++
                            }
                        },
                        enabled = currentIndex + 1 < session.playlist.size
                    ) {
                        Icon(Icons.Default.SkipNext, contentDescription = lang.t("Next video", "次の動画"), tint = Color.White)
                    }
                }

                Box {
                    TextButton(onClick = { showRateMenu = true }) {
                        Text("${playbackRate}x", color = Color.White)
                    }
                    DropdownMenu(expanded = showRateMenu, onDismissRequest = { showRateMenu = false }) {
                        listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f).forEach { r ->
                            DropdownMenuItem(
                                text = { Text("${r}x") },
                                onClick = {
                                    playbackRate = r
                                    exoPlayer.playbackParameters = PlaybackParameters(r)
                                    showRateMenu = false
                                }
                            )
                        }
                        if (session.playlist.size > 1) {
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text(if (autoPlayNext) lang.t("Auto-play Next: ON", "連続再生: ON") else lang.t("Auto-play Next: OFF", "連続再生: OFF")) },
                                onClick = {
                                    autoPlayNext = !autoPlayNext
                                    showRateMenu = false
                                }
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilePreviewOverlay(
    session: PreviewSession,
    vm: CryptPlayerViewModel,
    memoryImageLoader: ImageLoader,
    onClose: () -> Unit
) {
    val ui by vm.ui.collectAsState()
    val lang = LocalAppLanguage.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val file = session.file

    var textContent by remember { mutableStateOf<String?>(null) }
    var isEditingText by remember { mutableStateOf(false) }
    var isSavingText by remember { mutableStateOf(false) }
    var pdfHolder by remember { mutableStateOf<PdfDocumentHolder?>(null) }
    var isLoading by remember { mutableStateOf(file.mediaKind != MediaKind.IMAGE) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    var saveMessage by remember { mutableStateOf<String?>(null) }

    BackHandler(onBack = onClose)

    DisposableEffect(Unit) {
        onDispose {
            pdfHolder?.closeAndDelete()
            pdfHolder = null
        }
    }

    val gallery = if (file.mediaKind == MediaKind.IMAGE) session.siblingImages.ifEmpty { listOf(file) } else emptyList()
    val initialIdx = gallery.indexOfFirst { it.path == file.path }.coerceAtLeast(0)
    val pagerState = rememberPagerState(initialPage = initialIdx, pageCount = { gallery.size })

    val activeFile = if (file.mediaKind == MediaKind.IMAGE && gallery.isNotEmpty()) {
        gallery[pagerState.currentPage]
    } else file

    LaunchedEffect(file.path) {
        if (file.mediaKind == MediaKind.IMAGE) return@LaunchedEffect
        isLoading = true
        errorMsg = null
        val remote = ui.selectedRemote ?: return@LaunchedEffect
        try {
            when (file.mediaKind) {
                MediaKind.TEXT -> {
                    val offlineBytes = vm.offlineVault.decryptBytes(remote.name, file.path, 5L * 1024 * 1024)
                    val bytes = if (offlineBytes != null) {
                        offlineBytes
                    } else {
                        if (file.size > 5L * 1024 * 1024) throw IllegalStateException(L10n.t("Text file exceeds the 5 MB limit.", "テキスト上限（5MB）を超えています。"))
                        vm.repo.ensureServerHealthy(remote)
                        val url = vm.repo.streamUrl(file) ?: throw IllegalStateException(L10n.t("Failed to build stream URL.", "URL生成失敗"))
                        fetchBytes(url, 5L * 1024 * 1024)
                    }
                    textContent = bytes.toString(Charsets.UTF_8)
                }
                MediaKind.PDF -> {
                    val offlineBytes = vm.offlineVault.decryptBytes(remote.name, file.path, 80L * 1024 * 1024)
                    val bytes = if (offlineBytes != null) {
                        offlineBytes
                    } else {
                        if (file.size > 80L * 1024 * 1024) throw IllegalStateException(L10n.t("PDF exceeds the 80 MB limit.", "PDF上限（80MB）を超えています。"))
                        vm.repo.ensureServerHealthy(remote)
                        val url = vm.repo.streamUrl(file) ?: throw IllegalStateException(L10n.t("Failed to build stream URL.", "URL生成失敗"))
                        fetchBytes(url, 80L * 1024 * 1024)
                    }
                    pdfHolder?.closeAndDelete()
                    pdfHolder = openPdfDocument(context.cacheDir, bytes)
                }
                else -> {
                    errorMsg = L10n.t("In-app preview is not supported for this file type.", "このファイル形式はアプリ内プレビューに未対応です。")
                }
            }
        } catch (e: Exception) {
            errorMsg = e.message
        } finally {
            isLoading = false
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(activeFile.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (gallery.size > 1) {
                            Text("${pagerState.currentPage + 1} / ${gallery.size}", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                },
                navigationIcon = {
                    IconButton(onClick = onClose) {
                        Icon(Icons.Default.Close, contentDescription = lang.t("Close", "閉じる"))
                    }
                },
                actions = {
                    val isFav = ui.favorites.any { it.id == "${ui.selectedRemote?.name}|${activeFile.path}" }
                    IconButton(onClick = { vm.toggleFavorite(activeFile) }) {
                        Icon(
                            if (isFav) Icons.Default.Star else Icons.Default.StarOutline,
                            contentDescription = lang.t("Favorite", "お気に入り"),
                            tint = if (isFav) Color(0xFFFFC107) else LocalContentColor.current
                        )
                    }
                    if (ui.allowFileMutations && file.mediaKind == MediaKind.TEXT && textContent != null) {
                        if (isEditingText) {
                            TextButton(
                                enabled = !isSavingText,
                                onClick = {
                                    scope.launch {
                                        isSavingText = true
                                        try {
                                            vm.saveEditedText(file, textContent ?: "")
                                            isEditingText = false
                                            saveMessage = lang.t("Changes were encrypted and saved.", "変更を暗号化して保存しました。")
                                        } catch (e: Exception) {
                                            errorMsg = e.message
                                        } finally {
                                            isSavingText = false
                                        }
                                    }
                                }
                            ) {
                                Text(if (isSavingText) lang.t("Saving...", "保存中...") else lang.t("Save", "保存"))
                            }
                        } else {
                            TextButton(onClick = { isEditingText = true }) { Text(lang.t("Edit", "編集")) }
                        }
                    }
                }
            )
        }
    ) { padding ->
        Box(modifier = Modifier.fillMaxSize().padding(padding)) {
            when {
                file.mediaKind == MediaKind.IMAGE -> {
                    HorizontalPager(state = pagerState, modifier = Modifier.fillMaxSize()) { page ->
                        val imgFile = gallery[page]
                        val url = vm.repo.streamUrl(imgFile)
                        var scale by remember(imgFile.path) { mutableFloatStateOf(1f) }
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .background(Color.Black)
                                .pointerInput(imgFile.path) {
                                    detectTapGestures(
                                        onDoubleTap = {
                                            scale = if (scale > 1.05f) 1f else 2.5f
                                        }
                                    )
                                }
                                .pointerInput(imgFile.path) {
                                    // Consume only multi-touch pinch gestures so single-finger
                                    // horizontal swipes pass straight through to HorizontalPager.
                                    awaitEachGesture {
                                        awaitFirstDown(requireUnconsumed = false)
                                        do {
                                            val event = awaitPointerEvent()
                                            if (event.changes.size >= 2) {
                                                val zoom = event.calculateZoom()
                                                if (zoom != 1f) {
                                                    scale = (scale * zoom).coerceIn(1f, 5f)
                                                    event.changes.forEach { it.consume() }
                                                }
                                            }
                                        } while (event.changes.any { it.pressed })
                                    }
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            if (url != null) {
                                SubcomposeAsyncImage(
                                    model = ImageRequest.Builder(context)
                                        .data(url)
                                        .diskCachePolicy(CachePolicy.DISABLED)
                                        .memoryCachePolicy(CachePolicy.ENABLED)
                                        .crossfade(true)
                                        .build(),
                                    imageLoader = memoryImageLoader,
                                    contentDescription = imgFile.name,
                                    contentScale = ContentScale.Fit,
                                    loading = { CircularProgressIndicator() },
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .graphicsLayer(scaleX = scale, scaleY = scale)
                                )
                            }
                        }
                    }
                }
                isLoading -> CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
                errorMsg != null -> Text(
                    errorMsg ?: "",
                    modifier = Modifier.align(Alignment.Center).padding(24.dp),
                    color = MaterialTheme.colorScheme.error
                )
                file.mediaKind == MediaKind.TEXT -> {
                    if (isEditingText) {
                        OutlinedTextField(
                            value = textContent ?: "",
                            onValueChange = { textContent = it },
                            modifier = Modifier.fillMaxSize().padding(12.dp),
                            textStyle = LocalTextStyle.current.copy(fontFamily = FontFamily.Monospace)
                        )
                    } else {
                        Text(
                            text = textContent ?: "",
                            fontFamily = FontFamily.Monospace,
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier
                                .fillMaxSize()
                                .verticalScroll(rememberScrollState())
                                .padding(16.dp)
                        )
                    }
                }
                file.mediaKind == MediaKind.PDF -> {
                    val holder = pdfHolder
                    if (holder != null) {
                        LazyColumn(
                            modifier = Modifier.fillMaxSize().background(Color(0xFF1A1A1A)),
                            contentPadding = PaddingValues(12.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            items(holder.pageCount, key = { it }) { pageIdx ->
                                PdfPageRow(holder = holder, pageIndex = pageIdx)
                            }
                        }
                    }
                }
            }
        }
    }

    if (saveMessage != null) {
        AlertDialog(
            onDismissRequest = { saveMessage = null },
            confirmButton = { TextButton(onClick = { saveMessage = null }) { Text("OK") } },
            title = { Text(lang.t("Done", "完了")) },
            text = { Text(saveMessage ?: "") }
        )
    }
}

private class PdfDocumentHolder(
    private val tempFile: File,
    private val pfd: ParcelFileDescriptor,
    private val renderer: PdfRenderer
) {
    val pageCount: Int = renderer.pageCount
    private val mutex = Mutex()
    @Volatile private var closed = false

    suspend fun renderPage(index: Int, targetWidth: Int = 960): Bitmap? = mutex.withLock {
        if (closed || index !in 0 until pageCount) return null
        withContext(Dispatchers.IO) {
            if (closed) return@withContext null
            renderer.openPage(index).use { page ->
                val scale = (targetWidth.toFloat() / page.width.coerceAtLeast(1)).coerceIn(0.5f, 2.0f)
                val w = (page.width * scale).toInt().coerceAtLeast(1)
                val h = (page.height * scale).toInt().coerceAtLeast(1)
                val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                bmp
            }
        }
    }

    fun closeAndDelete() {
        if (closed) return
        closed = true
        runCatching { renderer.close() }
        runCatching { pfd.close() }
        runCatching { tempFile.delete() }
    }
}

@Composable
private fun PdfPageRow(holder: PdfDocumentHolder, pageIndex: Int) {
    var bitmap by remember(pageIndex) { mutableStateOf<Bitmap?>(null) }

    LaunchedEffect(holder, pageIndex) {
        bitmap = holder.renderPage(pageIndex)
    }

    DisposableEffect(pageIndex) {
        onDispose {
            bitmap?.recycle()
            bitmap = null
        }
    }

    val bmp = bitmap
    if (bmp != null && !bmp.isRecycled) {
        Image(
            bitmap = bmp.asImageBitmap(),
            contentDescription = "Page ${pageIndex + 1}",
            contentScale = ContentScale.FillWidth,
            modifier = Modifier.fillMaxWidth().background(Color.White)
        )
    } else {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(360.dp)
                .background(Color.White.copy(alpha = 0.08f)),
            contentAlignment = Alignment.Center
        ) {
            CircularProgressIndicator(modifier = Modifier.size(28.dp))
        }
    }
}

private suspend fun fetchBytes(urlString: String, maxBytes: Long): ByteArray = withContext(Dispatchers.IO) {
    val conn = URL(urlString).openConnection() as HttpURLConnection
    conn.connectTimeout = 15_000
    conn.readTimeout = 30_000
    conn.useCaches = false
    try {
        if (conn.responseCode !in 200..299) {
            throw IllegalStateException(L10n.t("Failed to load (HTTP ${conn.responseCode})", "読み込みに失敗しました (HTTP ${conn.responseCode})"))
        }
        val contentLength = conn.contentLengthLong
        if (contentLength > maxBytes) {
            throw IllegalStateException(L10n.t("File size exceeds the preview limit.", "プレビュー上限サイズを超えています。"))
        }
        val out = ByteArrayOutputStream()
        val buf = ByteArray(64 * 1024)
        var total = 0L
        conn.inputStream.use { input ->
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                total += n
                if (total > maxBytes) {
                    throw IllegalStateException(L10n.t("File size exceeds the preview limit.", "プレビュー上限サイズを超えています。"))
                }
                out.write(buf, 0, n)
            }
        }
        out.toByteArray()
    } finally {
        conn.disconnect()
    }
}

private suspend fun openPdfDocument(cacheDir: File, bytes: ByteArray): PdfDocumentHolder = withContext(Dispatchers.IO) {
    val tmp = File(cacheDir, "pdf_${UUID.randomUUID()}.pdf")
    try {
        tmp.writeBytes(bytes)
        val pfd = ParcelFileDescriptor.open(tmp, ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = PdfRenderer(pfd)
        PdfDocumentHolder(tmp, pfd, renderer)
    } catch (e: Exception) {
        tmp.delete()
        throw e
    }
}

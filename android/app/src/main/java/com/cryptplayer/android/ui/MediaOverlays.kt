package com.cryptplayer.android.ui

import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTransformGestures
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
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.ImageLoader
import coil.compose.SubcomposeAsyncImage
import coil.request.CachePolicy
import coil.request.ImageRequest
import com.cryptplayer.android.model.MediaKind
import com.cryptplayer.android.viewmodel.CryptPlayerViewModel
import com.cryptplayer.android.viewmodel.PreviewSession
import com.cryptplayer.android.viewmodel.VideoSession
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

@Composable
fun VideoPlayerOverlay(
    session: VideoSession,
    vm: CryptPlayerViewModel,
    onClose: () -> Unit
) {
    val context = LocalContext.current
    val ui by vm.ui.collectAsState()
    var currentIndex by remember { mutableIntStateOf(session.initialIndex) }
    var playbackRate by remember { mutableFloatStateOf(1.0f) }
    var autoPlayNext by remember { mutableStateOf(true) }
    var showRateMenu by remember { mutableStateOf(false) }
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
            val url = vm.repo.streamUrl(currentFile) ?: throw IllegalStateException("URL生成失敗")
            exoPlayer.setMediaItem(MediaItem.fromUri(url))
            exoPlayer.playbackParameters = PlaybackParameters(playbackRate)
            exoPlayer.prepare()
            val saved = ui.playbackPositions["${session.remoteName}|${currentFile.path}"]?.positionMs
            if (saved != null && saved >= 3_000L) {
                exoPlayer.seekTo(saved)
            }
            exoPlayer.playWhenReady = true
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
                Button(onClick = onClose) { Text("閉じる") }
            }
        } else {
            AndroidView(
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        player = exoPlayer
                        useController = true
                        keepScreenOn = true
                    }
                },
                modifier = Modifier.fillMaxSize()
            )
        }

        // Top compact overlay controls
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .align(Alignment.TopCenter)
                .background(Color.Black.copy(alpha = 0.55f))
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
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
                    onClick = { if (currentIndex > 0) currentIndex-- },
                    enabled = currentIndex > 0
                ) {
                    Icon(Icons.Default.SkipPrevious, contentDescription = "前の動画", tint = Color.White)
                }
                IconButton(
                    onClick = { if (currentIndex + 1 < session.playlist.size) currentIndex++ },
                    enabled = currentIndex + 1 < session.playlist.size
                ) {
                    Icon(Icons.Default.SkipNext, contentDescription = "次の動画", tint = Color.White)
                }
            }

            IconButton(onClick = { exoPlayer.seekTo((exoPlayer.currentPosition - 10_000L).coerceAtLeast(0L)) }) {
                Icon(Icons.Default.Replay10, contentDescription = "-10秒", tint = Color.White)
            }
            IconButton(onClick = { exoPlayer.seekTo(exoPlayer.currentPosition + 10_000L) }) {
                Icon(Icons.Default.Forward10, contentDescription = "+10秒", tint = Color.White)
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
                            text = { Text(if (autoPlayNext) "連続再生: ON" else "連続再生: OFF") },
                            onClick = {
                                autoPlayNext = !autoPlayNext
                                showRateMenu = false
                            }
                        )
                    }
                }
            }

            IconButton(onClick = onClose) {
                Icon(Icons.Default.Close, contentDescription = "閉じる", tint = Color.White)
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
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val file = session.file

    var textContent by remember { mutableStateOf<String?>(null) }
    var isEditingText by remember { mutableStateOf(false) }
    var isSavingText by remember { mutableStateOf(false) }
    var pdfPages by remember { mutableStateOf<List<Bitmap>>(emptyList()) }
    var isLoading by remember { mutableStateOf(file.mediaKind != MediaKind.IMAGE) }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    var saveMessage by remember { mutableStateOf<String?>(null) }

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
            vm.repo.ensureServerHealthy(remote)
            val url = vm.repo.streamUrl(file) ?: throw IllegalStateException("URL生成失敗")
            when (file.mediaKind) {
                MediaKind.TEXT -> {
                    if (file.size > 5L * 1024 * 1024) throw IllegalStateException("テキスト上限（5MB）を超えています。")
                    val bytes = fetchBytes(url, 5L * 1024 * 1024)
                    textContent = bytes.toString(Charsets.UTF_8)
                }
                MediaKind.PDF -> {
                    if (file.size > 80L * 1024 * 1024) throw IllegalStateException("PDF上限（80MB）を超えています。")
                    val bytes = fetchBytes(url, 80L * 1024 * 1024)
                    pdfPages = renderPdfPages(context.cacheDir, bytes)
                }
                else -> {
                    errorMsg = "このファイル形式はアプリ内プレビューに未対応です。"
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
                        Icon(Icons.Default.Close, contentDescription = "閉じる")
                    }
                },
                actions = {
                    val isFav = ui.favorites.any { it.id == "${ui.selectedRemote?.name}|${activeFile.path}" }
                    IconButton(onClick = { vm.toggleFavorite(activeFile) }) {
                        Icon(
                            if (isFav) Icons.Default.Star else Icons.Default.StarOutline,
                            contentDescription = "お気に入り",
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
                                            saveMessage = "変更を暗号化して保存しました。"
                                        } catch (e: Exception) {
                                            errorMsg = e.message
                                        } finally {
                                            isSavingText = false
                                        }
                                    }
                                }
                            ) {
                                Text(if (isSavingText) "保存中..." else "保存")
                            }
                        } else {
                            TextButton(onClick = { isEditingText = true }) { Text("編集") }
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
                                .pointerInput(Unit) {
                                    detectTransformGestures { _, _, zoom, _ ->
                                        scale = (scale * zoom).coerceIn(1f, 5f)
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
                    LazyColumn(
                        modifier = Modifier.fillMaxSize().background(Color(0xFF1A1A1A)),
                        contentPadding = PaddingValues(12.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        items(pdfPages.size) { i ->
                            Image(
                                bitmap = pdfPages[i].asImageBitmap(),
                                contentDescription = "Page ${i + 1}",
                                contentScale = ContentScale.FillWidth,
                                modifier = Modifier.fillMaxWidth().background(Color.White)
                            )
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
            title = { Text("完了") },
            text = { Text(saveMessage ?: "") }
        )
    }
}

private suspend fun fetchBytes(urlString: String, maxBytes: Long): ByteArray = withContext(Dispatchers.IO) {
    val conn = URL(urlString).openConnection() as HttpURLConnection
    conn.connectTimeout = 15_000
    conn.readTimeout = 30_000
    conn.useCaches = false
    try {
        if (conn.responseCode !in 200..299) throw IllegalStateException("読み込みに失敗しました (HTTP ${conn.responseCode})")
        val bytes = conn.inputStream.readBytes()
        if (bytes.size.toLong() > maxBytes) throw IllegalStateException("プレビュー上限サイズを超えています。")
        bytes
    } finally {
        conn.disconnect()
    }
}

private suspend fun renderPdfPages(cacheDir: File, bytes: ByteArray): List<Bitmap> = withContext(Dispatchers.IO) {
    val tmp = File(cacheDir, "pdf_${UUID.randomUUID()}.pdf")
    try {
        tmp.writeBytes(bytes)
        val pfd = ParcelFileDescriptor.open(tmp, ParcelFileDescriptor.MODE_READ_ONLY)
        pfd.use {
            val renderer = PdfRenderer(it)
            renderer.use { r ->
                val maxPages = minOf(r.pageCount, 40)
                buildList {
                    for (i in 0 until maxPages) {
                        r.openPage(i).use { page ->
                            val scale = (1080f / page.width.coerceAtLeast(1)).coerceIn(0.5f, 2.0f)
                            val w = (page.width * scale).toInt().coerceAtLeast(1)
                            val h = (page.height * scale).toInt().coerceAtLeast(1)
                            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                            page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                            add(bmp)
                        }
                    }
                }
            }
        }
    } finally {
        tmp.delete()
    }
}

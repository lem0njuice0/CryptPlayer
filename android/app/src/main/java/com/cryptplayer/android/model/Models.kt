package com.cryptplayer.android.model

import java.text.DecimalFormat
import kotlin.math.log10
import kotlin.math.pow

enum class MediaKind {
    FOLDER, VIDEO, AUDIO, IMAGE, PDF, TEXT, OTHER
}

enum class FileSortField {
    NAME,
    SIZE,
    MOD_TIME,
    KIND;

    fun label(lang: AppLanguage = L10n.current): String = when (this) {
        NAME -> lang.t("Name", "名前")
        SIZE -> lang.t("Size", "サイズ")
        MOD_TIME -> lang.t("Date Modified", "更新日時")
        KIND -> lang.t("Kind", "種類")
    }
}

enum class BrowserViewMode {
    LIST, GRID
}

data class RcloneRemote(
    val name: String,
    val type: String,
    val targetRemote: String? = null
) {
    val isCrypt: Boolean get() = type.equals("crypt", ignoreCase = true)
    val remoteSpec: String get() = "$name:"
    val displayBadge: String
        get() = when (type.lowercase()) {
            "crypt" -> "CRYPT"
            "drive" -> "GDRIVE"
            "onedrive" -> "ONEDRIVE"
            "dropbox" -> "DROPBOX"
            "s3" -> "S3"
            "webdav" -> "WEBDAV"
            "smb" -> "SMB"
            "sftp" -> "SFTP"
            "pcloud" -> "PCLOUD"
            "box" -> "BOX"
            "mega" -> "MEGA"
            "b2" -> "B2"
            "union" -> "UNION"
            "combine" -> "COMBINE"
            "chunker" -> "CHUNKER"
            "compress" -> "COMPRESS"
            "alias" -> "ALIAS"
            else -> type.uppercase()
        }
}

data class RemoteFile(
    val path: String,
    val name: String,
    val size: Long,
    val mimeType: String,
    val modTime: String,
    val isDir: Boolean
) {
    val fileExtension: String
        get() = name.substringAfterLast('.', "").lowercase()

    val mediaKind: MediaKind
        get() {
            if (isDir) return MediaKind.FOLDER
            val ext = fileExtension
            val mime = mimeType.lowercase()
            return when {
                ext in VIDEO_EXTS || mime.startsWith("video/") -> MediaKind.VIDEO
                ext in AUDIO_EXTS || mime.startsWith("audio/") -> MediaKind.AUDIO
                ext in IMAGE_EXTS || mime.startsWith("image/") -> MediaKind.IMAGE
                ext == "pdf" || mime == "application/pdf" -> MediaKind.PDF
                ext in TEXT_EXTS || mime.startsWith("text/") -> MediaKind.TEXT
                else -> MediaKind.OTHER
            }
        }

    val formattedSize: String
        get() {
            if (isDir) return L10n.t("Folder", "フォルダ")
            if (size <= 0L) return "0 B"
            val units = arrayOf("B", "KB", "MB", "GB", "TB")
            val digitGroups = (log10(size.toDouble()) / log10(1024.0)).toInt().coerceIn(0, units.lastIndex)
            return "${DecimalFormat("#,##0.#").format(size / 1024.0.pow(digitGroups.toDouble()))} ${units[digitGroups]}"
        }

    val formattedModTime: String
        get() = if (modTime.length >= 16) modTime.substring(0, 16).replace("T", " ") else modTime

    companion object {
        private val VIDEO_EXTS = setOf("mp4", "mov", "m4v", "mkv", "webm", "avi", "ts", "m2ts", "flv", "wmv")
        private val AUDIO_EXTS = setOf("mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "alac", "aiff", "wma")
        private val IMAGE_EXTS = setOf("jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp")
        private val TEXT_EXTS = setOf(
            "txt", "md", "markdown", "json", "xml", "csv", "log",
            "yaml", "yml", "ini", "conf", "kt", "swift", "go", "py", "js", "html", "css"
        )
    }
}

data class FavoriteEntry(
    val remoteName: String,
    val path: String,
    val name: String,
    val isDir: Boolean,
    val size: Long,
    val mimeType: String,
    val modTime: String
) {
    val id: String get() = "$remoteName|$path"
    fun toRemoteFile(): RemoteFile = RemoteFile(path, name, size, mimeType, modTime, isDir)
}

data class PlaybackProgress(
    val positionMs: Long,
    val durationMs: Long,
    val updatedAt: Long
) {
    val fraction: Float
        get() = if (durationMs > 0L) (positionMs.toFloat() / durationMs.toFloat()).coerceIn(0f, 1f) else 0f
}

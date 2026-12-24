package io.alkem.messenger.platform

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.alkem.messenger.design.ClarityStrings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID

data class PickedLocalFile(
    val file: File,
    val filename: String,
    val mimeType: String,
    val sizeBytes: Long,
)

data class ResolvedAttachmentMetadata(
    val filename: String,
    val mimeType: String,
)

sealed class AvatarReadResult {
    data class Success(val bytes: ByteArray, val mimeType: String, val filename: String) : AvatarReadResult()
    data class Error(val message: String) : AvatarReadResult()
}

enum class ShareFileResult {
    Launched,
    FileMissing,
    Failed,
}

/**
 * Safe Android `ContentResolver` -> app-cache file staging, 20 MiB pre-read avatar guard
 * (ADR-0013), `MediaStore` save, and `FileProvider` sharing.
 */
object MediaFileHelper {
    const val MAX_AVATAR_BYTES: Long = 20L * 1024L * 1024L

    private val ALLOWED_AVATAR_MIMES = setOf("image/png", "image/jpeg", "image/webp")

    private val EXTENSION_TO_MIME = mapOf(
        "mov" to "video/quicktime",
        "qt" to "video/quicktime",
        "mp4" to "video/mp4",
        "m4v" to "video/mp4",
        "webm" to "video/webm",
        "mkv" to "video/x-matroska",
        "3gp" to "video/3gpp",
        "avi" to "video/x-msvideo",
        "heic" to "image/heic",
        "heif" to "image/heif",
        "jpg" to "image/jpeg",
        "jpeg" to "image/jpeg",
        "png" to "image/png",
        "webp" to "image/webp",
        "gif" to "image/gif",
        "m4a" to "audio/mp4",
        "mp3" to "audio/mpeg",
        "ogg" to "audio/ogg",
        "oga" to "audio/ogg",
        "wav" to "audio/wav",
        "pdf" to "application/pdf",
    )

    private val MIME_TO_EXTENSION = mapOf(
        "video/quicktime" to "mov",
        "video/mp4" to "mp4",
        "video/webm" to "webm",
        "video/x-matroska" to "mkv",
        "video/3gpp" to "3gp",
        "video/x-msvideo" to "avi",
        "image/heic" to "heic",
        "image/heif" to "heif",
        "image/jpeg" to "jpg",
        "image/png" to "png",
        "image/webp" to "webp",
        "image/gif" to "gif",
        "audio/mp4" to "m4a",
        "audio/mpeg" to "mp3",
        "audio/ogg" to "ogg",
        "audio/wav" to "wav",
        "application/pdf" to "pdf",
    )

    /**
     * Resolves an accurate filename (with extension) and MIME type for picked photos, videos
     * (including `.mov` `video/quicktime` and `.mp4`), and files — compensating for Android
     * Photo Picker / document providers that omit extensions or return `application/octet-stream`.
     */
    fun resolveAttachmentMetadata(
        displayName: String?,
        resolverMime: String?,
        fallbackPrefix: String = "attachment",
        randomToken: String = UUID.randomUUID().toString().take(8),
    ): ResolvedAttachmentMetadata {
        val cleanedName = displayName?.trim()?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
        val existingExt = cleanedName
            ?.substringAfterLast('.', missingDelimiterValue = "")
            ?.lowercase()
            ?.takeIf { it.isNotBlank() && it.length <= 10 && it.all(Char::isLetterOrDigit) }

        val rawMime = resolverMime
            ?.substringBefore(';')
            ?.trim()
            ?.lowercase()
            ?.takeIf { it.isNotBlank() && it != "application/octet-stream" && it != "*/*" }

        val concreteResolverMime = rawMime?.takeUnless { it.endsWith("/*") }
        val extMime = existingExt?.let { ext ->
            EXTENSION_TO_MIME[ext]
                ?: runCatching { MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) }.getOrNull()
                    ?.lowercase()
        }
        val resolvedMime = concreteResolverMime ?: extMime ?: rawMime ?: "application/octet-stream"

        val inferredExt = existingExt
            ?: MIME_TO_EXTENSION[resolvedMime]
            ?: runCatching { MimeTypeMap.getSingleton().getExtensionFromMimeType(resolvedMime) }.getOrNull()
                ?.lowercase()
                ?.takeIf { it.isNotBlank() }

        val baseName = cleanedName ?: "$fallbackPrefix-$randomToken"
        val finalName = if (existingExt != null || inferredExt == null) {
            baseName
        } else {
            "${baseName.trimEnd('.')}.$inferredExt"
        }
        return ResolvedAttachmentMetadata(filename = finalName, mimeType = resolvedMime)
    }

    suspend fun copyUriToCache(context: Context, uri: Uri): PickedLocalFile? = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val rawMime = resolver.getType(uri)
        val rawDisplayName = queryDisplayName(context, uri)
        val resolved = resolveAttachmentMetadata(displayName = rawDisplayName, resolverMime = rawMime)
        val safeName = resolved.filename.replace(Regex("[^A-Za-z0-9._-]"), "_")
        val cacheDir = File(context.cacheDir, "staged_uploads").apply { mkdirs() }
        val destFile = File(cacheDir, "${UUID.randomUUID()}-$safeName")
        try {
            resolver.openInputStream(uri)?.use { input ->
                FileOutputStream(destFile).use { output ->
                    input.copyTo(output)
                }
            } ?: return@withContext null
            PickedLocalFile(
                file = destFile,
                filename = resolved.filename,
                mimeType = resolved.mimeType,
                sizeBytes = destFile.length(),
            )
        } catch (_: Exception) {
            destFile.delete()
            null
        }
    }

    suspend fun readAvatarBytesGuarded(context: Context, uri: Uri): AvatarReadResult = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val mime = (resolver.getType(uri) ?: "").lowercase()
        if (mime !in ALLOWED_AVATAR_MIMES) {
            return@withContext AvatarReadResult.Error(ClarityStrings.profileAvatarTypeError)
        }
        val filename = queryDisplayName(context, uri) ?: "avatar.jpg"
        val declaredSize = querySizeBytes(context, uri)
        if (declaredSize != null && declaredSize > MAX_AVATAR_BYTES) {
            return@withContext AvatarReadResult.Error(ClarityStrings.profileAvatarTooLarge)
        }
        try {
            val bytes = resolver.openInputStream(uri)?.use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buf = ByteArray(16 * 1024)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    total += n
                    if (total > MAX_AVATAR_BYTES) {
                        return@withContext AvatarReadResult.Error(ClarityStrings.profileAvatarTooLarge)
                    }
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            } ?: return@withContext AvatarReadResult.Error(ClarityStrings.profileAvatarReadError)

            if (bytes.isEmpty()) {
                return@withContext AvatarReadResult.Error(ClarityStrings.profileAvatarEmptyError)
            }
            AvatarReadResult.Success(bytes = bytes, mimeType = mime, filename = filename)
        } catch (_: Exception) {
            AvatarReadResult.Error(ClarityStrings.profileAvatarReadError)
        }
    }

    suspend fun saveImageToGallery(
        context: Context,
        localFile: File,
        filename: String,
        mimeType: String,
    ): Boolean = saveMediaToGallery(context, localFile, filename, mimeType)

    suspend fun saveMediaToGallery(
        context: Context,
        localFile: File,
        filename: String,
        mimeType: String,
    ): Boolean = withContext(Dispatchers.IO) {
        if (!localFile.exists()) return@withContext false
        try {
            val resolved = resolveAttachmentMetadata(
                displayName = filename.ifBlank { null },
                resolverMime = mimeType.ifBlank { null },
                fallbackPrefix = "alkemio-media",
            )
            val isVideo = resolved.mimeType.startsWith("video/")
            val effectiveMime = if (resolved.mimeType == "application/octet-stream") {
                if (isVideo) "video/mp4" else "image/png"
            } else {
                resolved.mimeType
            }
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, resolved.filename)
                put(MediaStore.MediaColumns.MIME_TYPE, effectiveMime)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val dir = if (isVideo) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "$dir/Alkemio")
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
            }
            val collection = if (isVideo) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                } else {
                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                }
            } else {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                } else {
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                }
            }
            val uri = resolver.insert(collection, values) ?: return@withContext false
            try {
                val out = resolver.openOutputStream(uri)
                if (out == null) {
                    runCatching { resolver.delete(uri, null, null) }
                    return@withContext false
                }
                out.use { stream ->
                    FileInputStream(localFile).use { input ->
                        input.copyTo(stream)
                    }
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                    resolver.update(uri, done, null, null)
                }
                true
            } catch (_: Exception) {
                runCatching { resolver.delete(uri, null, null) }
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Returns a readable local file with an accurate video file extension (e.g. `.mov`, `.mp4`)
     * so Android's `VideoView` / `MediaPlayer` and external video players recognize the container
     * even when the Rust LRU media cache stored the file under a hash without an extension.
     *
     * Uses a deterministic stable filename, prunes stale `play-*` entries on entry, and writes
     * atomically via `.part` -> `renameTo` so concurrent readers never observe truncated files.
     */
    suspend fun preparePlayableVideoFile(
        context: Context,
        source: File,
        filename: String?,
        mimeType: String?,
    ): File? = withContext(Dispatchers.IO) {
        if (!source.exists() || source.length() <= 0L) return@withContext null
        val resolved = resolveAttachmentMetadata(
            displayName = filename,
            resolverMime = mimeType,
            fallbackPrefix = "video",
            randomToken = "cached",
        )
        val expectedExt = resolved.filename.substringAfterLast('.', missingDelimiterValue = "").lowercase()
        val currentExt = source.extension.lowercase()
        if (expectedExt.isNotBlank() && currentExt == expectedExt) {
            return@withContext source
        }
        runCatching {
            val exportDir = File(context.cacheDir, "shared_exports").apply { mkdirs() }
            val extSuffix = if (expectedExt.isNotBlank()) ".$expectedExt" else ""
            val digestInput = "${source.canonicalPath}:${source.length()}:${source.lastModified()}:$expectedExt"
            val stableHash = MessageDigest.getInstance("SHA-256")
                .digest(digestInput.toByteArray(Charsets.UTF_8))
                .take(8)
                .joinToString("") { "%02x".format(it) }
            val dest = File(exportDir, "play-$stableHash$extSuffix")

            // Prune stale play-* exports older than 1 hour (leaving current dest intact)
            val cutoffMs = System.currentTimeMillis() - 3_600_000L
            exportDir.listFiles()?.forEach { existing ->
                if (existing.name.startsWith("play-") &&
                    existing.name != dest.name &&
                    existing.lastModified() < cutoffMs
                ) {
                    existing.delete()
                }
            }

            if (dest.exists() && dest.length() == source.length()) {
                return@runCatching dest
            }
            val part = File(exportDir, "${dest.name}.${UUID.randomUUID().toString().take(8)}.part")
            try {
                FileInputStream(source).use { input ->
                    FileOutputStream(part).use { output ->
                        input.copyTo(output)
                    }
                }
                if (part.renameTo(dest)) {
                    dest
                } else {
                    dest.delete()
                    if (part.renameTo(dest)) {
                        dest
                    } else {
                        part.delete()
                        source
                    }
                }
            } catch (e: Exception) {
                part.delete()
                throw e
            }
        }.getOrDefault(source)
    }

    /**
     * Opens a local file in an external system viewer (e.g. Google Photos / VLC for unsupported
     * `.mov` codecs), gracefully falling back to [shareFile] if no `ACTION_VIEW` handler exists.
     */
    suspend fun openWithExternalViewer(
        context: Context,
        localFile: File,
        mimeType: String,
        preferredFilename: String? = null,
    ): ShareFileResult {
        val exists = withContext(Dispatchers.IO) { localFile.exists() }
        if (!exists) return ShareFileResult.FileMissing
        val resolved = resolveAttachmentMetadata(
            displayName = preferredFilename ?: localFile.name,
            resolverMime = mimeType,
        )
        val shareable = withContext(Dispatchers.IO) {
            runCatching { ensureInShareableCacheDir(context, localFile, resolved.filename) }.getOrNull()
        } ?: return ShareFileResult.Failed
        val viewed = withContext(Dispatchers.Main) {
            runCatching {
                val contentUri = FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    shareable,
                )
                val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(contentUri, resolved.mimeType)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                context.startActivity(viewIntent)
                true
            }.getOrDefault(false)
        }
        return if (viewed) {
            ShareFileResult.Launched
        } else {
            shareFile(context, shareable, resolved.mimeType, resolved.filename)
        }
    }

    /**
     * Stages the file into `shared_exports/` on [Dispatchers.IO] when needed, then launches the
     * Android share sheet on [Dispatchers.Main]. Distinguishes missing files from chooser errors
     * so callers only re-download when [ShareFileResult.FileMissing] is returned.
     */
    suspend fun shareFile(
        context: Context,
        localFile: File,
        mimeType: String,
        preferredFilename: String? = null,
    ): ShareFileResult {
        val exists = withContext(Dispatchers.IO) { localFile.exists() }
        if (!exists) return ShareFileResult.FileMissing
        val resolved = resolveAttachmentMetadata(
            displayName = preferredFilename ?: localFile.name,
            resolverMime = mimeType,
        )
        val shareable = withContext(Dispatchers.IO) {
            runCatching { ensureInShareableCacheDir(context, localFile, resolved.filename) }.getOrNull()
        } ?: return ShareFileResult.Failed
        return withContext(Dispatchers.Main) {
            runCatching {
                val contentUri = FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    shareable,
                )
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = resolved.mimeType.ifBlank { "*/*" }
                    putExtra(Intent.EXTRA_STREAM, contentUri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                context.startActivity(Intent.createChooser(intent, ClarityStrings.mediaShare))
                ShareFileResult.Launched
            }.getOrDefault(ShareFileResult.Failed)
        }
    }

    /**
     * Deletes a temporary staged upload or recorded voice-note file strictly when it lives
     * inside our `staged_uploads/` or `voice_notes/` cache subdirectories.
     */
    fun deleteTempUploadFileIfOwned(path: String) {
        if (path.isBlank()) return
        runCatching {
            val file = File(path).canonicalFile
            val parentName = file.parentFile?.name
            if (parentName == "staged_uploads" || parentName == "voice_notes") {
                file.delete()
            }
        }
    }

    private fun ensureInShareableCacheDir(
        context: Context,
        source: File,
        preferredFilename: String? = null,
    ): File {
        val canonicalSource = source.canonicalFile
        val allowedRoots = listOf(
            File(context.cacheDir, "staged_uploads"),
            File(context.cacheDir, "voice_notes"),
            File(context.cacheDir, "shared_exports"),
        ).map { it.canonicalPath + File.separator }
        val preferredExt = preferredFilename
            ?.substringAfterLast('.', missingDelimiterValue = "")
            ?.lowercase()
            ?.takeIf { it.isNotBlank() }
        if (allowedRoots.any { canonicalSource.path.startsWith(it) } &&
            (preferredExt == null || canonicalSource.extension.lowercase() == preferredExt)
        ) {
            return canonicalSource
        }
        val exportDir = File(context.cacheDir, "shared_exports").apply { mkdirs() }
        // Opportunistically prune stale shared exports older than 1 hour
        val cutoffMs = System.currentTimeMillis() - 3_600_000L
        exportDir.listFiles()?.forEach { existing ->
            if (existing.lastModified() < cutoffMs) existing.delete()
        }
        val rawName = preferredFilename?.takeIf { it.isNotBlank() } ?: source.name
        val safeName = rawName.replace(Regex("[^A-Za-z0-9._-]"), "_").ifBlank { "media" }
        val exported = File(exportDir, "${UUID.randomUUID().toString().take(8)}-$safeName")
        FileInputStream(source).use { input ->
            FileOutputStream(exported).use { output ->
                input.copyTo(output)
            }
        }
        return exported
    }

    fun formatFileSize(bytes: Long): String {
        return when {
            bytes < 1024L -> "$bytes B"
            bytes < 1024L * 1024L -> String.format("%.1f KB", bytes / 1024.0)
            else -> String.format("%.1f MB", bytes / (1024.0 * 1024.0))
        }
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? {
        val queried = runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull()?.takeIf { it.isNotBlank() }
        return queried ?: uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
    }

    private fun querySizeBytes(context: Context, uri: Uri): Long? {
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
            }
        }.getOrNull()
    }
}

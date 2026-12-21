package io.alkem.messenger.platform

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import io.alkem.messenger.design.ClarityStrings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.UUID

data class PickedLocalFile(
    val file: File,
    val filename: String,
    val mimeType: String,
    val sizeBytes: Long,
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

    suspend fun copyUriToCache(context: Context, uri: Uri): PickedLocalFile? = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val rawMime = resolver.getType(uri) ?: "application/octet-stream"
        val displayName = queryDisplayName(context, uri)
            ?: "attachment-${UUID.randomUUID().toString().take(8)}"
        val safeName = displayName.replace(Regex("[^A-Za-z0-9._-]"), "_")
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
                filename = displayName,
                mimeType = rawMime,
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
    ): Boolean = withContext(Dispatchers.IO) {
        if (!localFile.exists()) return@withContext false
        try {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename.ifBlank { "alkemio-image.png" })
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType.ifBlank { "image/png" })
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/Alkemio")
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
            }
            val collection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            } else {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            }
            val uri = resolver.insert(collection, values) ?: return@withContext false
            resolver.openOutputStream(uri)?.use { out ->
                FileInputStream(localFile).use { input ->
                    input.copyTo(out)
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                resolver.update(uri, done, null, null)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Stages the file into `shared_exports/` on [Dispatchers.IO] when needed, then launches the
     * Android share sheet on [Dispatchers.Main]. Distinguishes missing files from chooser errors
     * so callers only re-download when [ShareFileResult.FileMissing] is returned.
     */
    suspend fun shareFile(context: Context, localFile: File, mimeType: String): ShareFileResult {
        val exists = withContext(Dispatchers.IO) { localFile.exists() }
        if (!exists) return ShareFileResult.FileMissing
        val shareable = withContext(Dispatchers.IO) {
            runCatching { ensureInShareableCacheDir(context, localFile) }.getOrNull()
        } ?: return ShareFileResult.Failed
        return withContext(Dispatchers.Main) {
            runCatching {
                val contentUri = FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    shareable,
                )
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = mimeType.ifBlank { "*/*" }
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

    private fun ensureInShareableCacheDir(context: Context, source: File): File {
        val canonicalSource = source.canonicalFile
        val allowedRoots = listOf(
            File(context.cacheDir, "staged_uploads"),
            File(context.cacheDir, "voice_notes"),
            File(context.cacheDir, "shared_exports"),
        ).map { it.canonicalPath + File.separator }
        if (allowedRoots.any { canonicalSource.path.startsWith(it) }) {
            return canonicalSource
        }
        val exportDir = File(context.cacheDir, "shared_exports").apply { mkdirs() }
        // Opportunistically prune stale shared exports older than 1 hour
        val cutoffMs = System.currentTimeMillis() - 3_600_000L
        exportDir.listFiles()?.forEach { existing ->
            if (existing.lastModified() < cutoffMs) existing.delete()
        }
        val safeName = source.name.replace(Regex("[^A-Za-z0-9._-]"), "_").ifBlank { "media" }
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
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull()
    }

    private fun querySizeBytes(context: Context, uri: Uri): Long? {
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
            }
        }.getOrNull()
    }
}

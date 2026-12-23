package io.alkem.messenger.platform

import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

@RunWith(RobolectricTestRunner::class)
class MediaFileHelperTest {

    @Test
    fun resolveAttachmentMetadataInfersMovHeicMp4AndPreservesExtensions() {
        // .mov from document provider returning application/octet-stream -> video/quicktime
        val movOctet = MediaFileHelper.resolveAttachmentMetadata(
            displayName = "IMG_1024.MOV",
            resolverMime = "application/octet-stream",
        )
        assertEquals("IMG_1024.MOV", movOctet.filename)
        assertEquals("video/quicktime", movOctet.mimeType)

        // Extensionless Android Photo Picker display name with video/quicktime -> appends .mov
        val photoPickerMov = MediaFileHelper.resolveAttachmentMetadata(
            displayName = "1000000421",
            resolverMime = "video/quicktime; codecs=avc1",
        )
        assertEquals("1000000421.mov", photoPickerMov.filename)
        assertEquals("video/quicktime", photoPickerMov.mimeType)

        // Extensionless Photo Picker display name with image/heic -> appends .heic
        val photoPickerHeic = MediaFileHelper.resolveAttachmentMetadata(
            displayName = "1000000422",
            resolverMime = "image/heic",
        )
        assertEquals("1000000422.heic", photoPickerHeic.filename)
        assertEquals("image/heic", photoPickerHeic.mimeType)

        // Missing display name with video/mp4 -> synthesized name with .mp4 extension
        val unnamedMp4 = MediaFileHelper.resolveAttachmentMetadata(
            displayName = null,
            resolverMime = "video/mp4",
            randomToken = "abcd1234",
        )
        assertEquals("attachment-abcd1234.mp4", unnamedMp4.filename)
        assertEquals("video/mp4", unnamedMp4.mimeType)

        // Explicit .heic / .jpg / .png with null resolver MIME -> inferred accurately
        assertEquals(
            ResolvedAttachmentMetadata("photo.heic", "image/heic"),
            MediaFileHelper.resolveAttachmentMetadata("photo.heic", null),
        )
        assertEquals(
            ResolvedAttachmentMetadata("photo.jpg", "image/jpeg"),
            MediaFileHelper.resolveAttachmentMetadata("photo.jpg", ""),
        )
        assertEquals(
            ResolvedAttachmentMetadata("screen.png", "image/png"),
            MediaFileHelper.resolveAttachmentMetadata("screen.png", "*/*"),
        )
    }

    @Test
    fun preparePlayableVideoFilePreservesExtensionOrStagesWithMovExtension() = runTest {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val payload = byteArrayOf(0x00, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74)

        // 1. Source already has .mov extension -> returned directly (zero copy)
        val alreadyMov = File(context.cacheDir, "clip-direct.mov").apply { writeBytes(payload) }
        val directResult = MediaFileHelper.preparePlayableVideoFile(
            context = context,
            source = alreadyMov,
            filename = "clip-direct.mov",
            mimeType = "video/quicktime",
        )
        assertEquals(alreadyMov.absolutePath, directResult?.absolutePath)

        // 2. Hash-named cache file with no extension -> staged in shared_exports/ with .mov extension
        val hashed = File(context.cacheDir, "9f86d081884c7d659a2feaa0c55ad015").apply { writeBytes(payload) }
        val stagedFirst = MediaFileHelper.preparePlayableVideoFile(
            context = context,
            source = hashed,
            filename = "demo-clip.mov",
            mimeType = "video/quicktime",
        )
        assertNotNull(stagedFirst)
        assertTrue("Staged playable file must end with .mov", stagedFirst!!.name.endsWith(".mov"))
        assertArrayEquals(payload, stagedFirst.readBytes())

        // Repeat call reuses the same cached playable copy cleanly
        val stagedSecond = MediaFileHelper.preparePlayableVideoFile(
            context = context,
            source = hashed,
            filename = "demo-clip.mov",
            mimeType = "video/quicktime",
        )
        assertEquals(stagedFirst.absolutePath, stagedSecond?.absolutePath)
    }
}

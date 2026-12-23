package io.alkem.messenger.platform

import android.graphics.Bitmap
import androidx.test.core.app.ApplicationProvider
import io.alkem.messenger.ui.timeline.VideoPosterCache
import io.alkem.messenger.ui.timeline.scalePosterBitmap
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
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

        // Wildcard video/* and image/* must NEVER override concrete extension-inferred MIME types
        assertEquals(
            ResolvedAttachmentMetadata("clip.mov", "video/quicktime"),
            MediaFileHelper.resolveAttachmentMetadata("clip.mov", "video/*"),
        )
        assertEquals(
            ResolvedAttachmentMetadata("photo.heic", "image/heic"),
            MediaFileHelper.resolveAttachmentMetadata("photo.heic", "image/*"),
        )
        assertEquals(
            ResolvedAttachmentMetadata("attachment-12345678", "video/*"),
            MediaFileHelper.resolveAttachmentMetadata(null, "video/*", randomToken = "12345678"),
        )
    }

    @Test
    fun preparePlayableVideoFilePreservesExtensionOrStagesAtomicallyAndPrunesStale() = runTest {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val payload = byteArrayOf(0x00, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74)
        val exportDir = File(context.cacheDir, "shared_exports").apply { mkdirs() }
        val staleFile = File(exportDir, "play-stale0000.mov").apply {
            writeBytes(byteArrayOf(1, 2, 3))
            setLastModified(System.currentTimeMillis() - 7_200_000L)
        }

        // 1. Source already has .mov extension -> returned directly (zero copy)
        val alreadyMov = File(context.cacheDir, "clip-direct.mov").apply { writeBytes(payload) }
        val directResult = MediaFileHelper.preparePlayableVideoFile(
            context = context,
            source = alreadyMov,
            filename = "clip-direct.mov",
            mimeType = "video/quicktime",
        )
        assertEquals(alreadyMov.absolutePath, directResult?.absolutePath)

        // 2. Hash-named cache file with no extension -> atomically staged as deterministic play-<hash>.mov
        val hashed = File(context.cacheDir, "9f86d081884c7d659a2feaa0c55ad015").apply { writeBytes(payload) }
        val stagedFirst = MediaFileHelper.preparePlayableVideoFile(
            context = context,
            source = hashed,
            filename = "demo-clip.mov",
            mimeType = "video/*",
        )
        assertNotNull(stagedFirst)
        assertTrue("Staged playable file must match play-<hex>.mov", stagedFirst!!.name.matches(Regex("play-[0-9a-f]{16}\\.mov")))
        assertArrayEquals(payload, stagedFirst.readBytes())
        assertFalse("Stale play-* export older than 1 hour must be pruned", staleFile.exists())
        assertTrue(
            "No leftover .part files should remain after atomic rename",
            exportDir.listFiles().orEmpty().none { it.name.endsWith(".part") },
        )

        // Repeat call reuses the exact deterministic file cleanly
        val stagedSecond = MediaFileHelper.preparePlayableVideoFile(
            context = context,
            source = hashed,
            filename = "demo-clip.mov",
            mimeType = "video/quicktime",
        )
        assertEquals(stagedFirst.absolutePath, stagedSecond?.absolutePath)
    }

    @Test
    fun videoPosterScalingCapsLargeFramesAndCachesInBoundedLru() {
        VideoPosterCache.clear()
        val oversized = Bitmap.createBitmap(1920, 1080, Bitmap.Config.ARGB_8888)
        val scaled = scalePosterBitmap(oversized, maxDimPx = 512)
        assertTrue("Original oversized bitmap must be recycled after scaling", oversized.isRecycled)
        assertEquals(512, scaled.width)
        assertEquals(288, scaled.height)

        VideoPosterCache.put("/tmp/video-1.mov", scaled)
        assertSame(scaled, VideoPosterCache.get("/tmp/video-1.mov"))
        VideoPosterCache.clear()
    }
}

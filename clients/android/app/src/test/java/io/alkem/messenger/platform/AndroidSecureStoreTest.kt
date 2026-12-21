package io.alkem.messenger.platform

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uniffi.alkemio_ffi.FfiException
import java.io.File
import java.security.GeneralSecurityException
import java.security.SecureRandom
import java.security.UnrecoverableKeyException
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class AndroidSecureStoreTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private class SoftwareAesGcmCipher(
        var nextEncryptFailure: Throwable? = null,
    ) : SecureCipher {
        private var key: SecretKey = generateAes256Key()
        private val rng = SecureRandom()
        var rotationCount: Int = 0
            private set

        override fun encrypt(plaintext: ByteArray, aad: ByteArray): ByteArray {
            val failure = nextEncryptFailure
            if (failure != null) {
                nextEncryptFailure = null
                throw failure
            }
            val iv = ByteArray(12).also { rng.nextBytes(it) }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, iv))
            cipher.updateAAD(aad)
            val ct = cipher.doFinal(plaintext)
            return iv + ct
        }

        override fun decrypt(blob: ByteArray, aad: ByteArray): ByteArray {
            if (blob.size <= 12) throw AEADBadTagException("Short blob")
            val iv = blob.copyOfRange(0, 12)
            val ct = blob.copyOfRange(12, blob.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            cipher.updateAAD(aad)
            return cipher.doFinal(ct)
        }

        override fun rotateKey() {
            rotationCount += 1
            key = generateAes256Key()
        }

        private fun generateAes256Key(): SecretKey =
            KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    }

    @Test
    fun roundtripEncryptsAtRestAndPersistsAcrossInstances() {
        val storageFile = File(tempFolder.root, "secure/default.v1.dat")
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidSecureStore(storageFile, "android-keystore:io.alkem.messenger:default", cipher)

        assertEquals("android-keystore:io.alkem.messenger:default", store.writerScopeId())
        assertNull(store.get("amsg.auth.session.head"))

        store.set("amsg.auth.session.head", "slot-12345")
        store.set("amsg.auth.session.slot.12345", """{"refresh_token":"super-secret-token"}""")

        // Verify plaintext secret is never written unencrypted on disk
        val rawOnDisk = storageFile.readText()
        assertFalse(rawOnDisk.contains("super-secret-token"))
        assertFalse(rawOnDisk.contains("slot-12345"))

        // Re-open with a second instance sharing the same file & key
        val reopened = AndroidSecureStore(storageFile, "android-keystore:io.alkem.messenger:default", cipher)
        assertEquals("slot-12345", reopened.get("amsg.auth.session.head"))
        assertEquals(
            """{"refresh_token":"super-secret-token"}""",
            reopened.get("amsg.auth.session.slot.12345"),
        )

        reopened.delete("amsg.auth.session.head")
        assertNull(reopened.get("amsg.auth.session.head"))
        assertEquals(
            """{"refresh_token":"super-secret-token"}""",
            reopened.get("amsg.auth.session.slot.12345"),
        )
    }

    @Test
    fun gcmAadPreventsCrossKeyCiphertextSubstitution() {
        val storageFile = File(tempFolder.root, "secure/aad.v1.dat")
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidSecureStore(storageFile, "scope-aad", cipher)

        store.set("key-a", "secret-a")
        store.set("key-b", "secret-b")

        // Swap the encrypted blob of key-a onto key-b on disk
        val lines = storageFile.readLines().filter { it.isNotBlank() }
        val parts = lines.map { it.split(':', limit = 2) }
        val swapped = listOf(
            "${parts[0][0]}:${parts[1][1]}",
            "${parts[1][0]}:${parts[0][1]}",
        ).joinToString("\n")
        storageFile.writeText(swapped)

        // GCM AAD binds ciphertext to key name: swapped entries must NOT decrypt
        assertNull(store.get("key-a"))
        assertNull(store.get("key-b"))
    }

    @Test
    fun rotatesKeyOnlyOnPermanentInvalidationAndPreservesTokensOnTransientError() {
        val storageFile = File(tempFolder.root, "secure/rotation.v1.dat")
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidSecureStore(storageFile, "scope-rot", cipher)

        store.set("existing", "keep-me")

        // Transient non-invalidation error must throw FfiException.Storage without rotating/wiping!
        cipher.nextEncryptFailure = GeneralSecurityException("Transient keystore IPC hiccup")
        try {
            store.set("new-key", "val")
            fail("Expected FfiException.Storage on transient crypto failure")
        } catch (_: FfiException.Storage) {
            // Expected
        }
        assertEquals(0, cipher.rotationCount)
        assertEquals("keep-me", store.get("existing"))

        // Permanent key invalidation (UnrecoverableKeyException) rotates key and recovers cleanly
        cipher.nextEncryptFailure = UnrecoverableKeyException("Key permanently invalidated")
        store.set("token", "new-secret")
        assertEquals(1, cipher.rotationCount)
        assertEquals("new-secret", store.get("token"))
    }

    @Test
    fun corruptedFileOnDiskRecoversGracefully() {
        val storageFile = File(tempFolder.root, "secure/corrupt.v1.dat").apply {
            parentFile?.mkdirs()
            writeText("{not valid format!!!")
        }
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidSecureStore(storageFile, "scope-corrupt", cipher)

        assertNull(store.get("any-key"))
        store.set("fresh-key", "fresh-value")
        assertEquals("fresh-value", store.get("fresh-key"))
        assertTrue(storageFile.exists())
    }
}

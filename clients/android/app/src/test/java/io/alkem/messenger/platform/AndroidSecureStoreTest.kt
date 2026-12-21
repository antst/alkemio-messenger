package io.alkem.messenger.platform

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.GeneralSecurityException
import java.security.SecureRandom
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class AndroidSecureStoreTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private class SoftwareAesGcmCipher(
        var failNextEncryptAsInvalidated: Boolean = false,
    ) : SecureCipher {
        private var key: SecretKey = generateAes256Key()
        private val rng = SecureRandom()
        var rotationCount: Int = 0
            private set

        override fun encrypt(plaintext: ByteArray): ByteArray {
            if (failNextEncryptAsInvalidated) {
                failNextEncryptAsInvalidated = false
                throw GeneralSecurityException("Simulated KeyPermanentlyInvalidatedException")
            }
            val iv = ByteArray(12).also { rng.nextBytes(it) }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, iv))
            val ct = cipher.doFinal(plaintext)
            return iv + ct
        }

        override fun decrypt(blob: ByteArray): ByteArray {
            if (blob.size <= 12) throw AEADBadTagException("Short blob")
            val iv = blob.copyOfRange(0, 12)
            val ct = blob.copyOfRange(12, blob.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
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
        val storageFile = File(tempFolder.root, "secure/default.v1.json")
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
    fun keystoreRotationNeverCrashLoopsOnGetOrSet() {
        val storageFile = File(tempFolder.root, "secure/rotation.v1.json")
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidSecureStore(storageFile, "scope-rot", cipher)

        store.set("token", "old-secret")
        assertEquals("old-secret", store.get("token"))

        // Simulate OS Keystore key rotation -> old ciphertext cannot decrypt
        cipher.rotateKey()
        assertNull(store.get("token"))

        // Simulate key invalidation on write -> store rotates key and recovers cleanly
        cipher.failNextEncryptAsInvalidated = true
        store.set("token", "new-secret")
        assertEquals(2, cipher.rotationCount)
        assertEquals("new-secret", store.get("token"))
    }

    @Test
    fun corruptedFileOnDiskRecoversGracefully() {
        val storageFile = File(tempFolder.root, "secure/corrupt.v1.json").apply {
            parentFile?.mkdirs()
            writeText("{not valid json!!!")
        }
        val cipher = SoftwareAesGcmCipher()
        val store = AndroidSecureStore(storageFile, "scope-corrupt", cipher)

        assertNull(store.get("any-key"))
        store.set("fresh-key", "fresh-value")
        assertEquals("fresh-value", store.get("fresh-key"))
        assertTrue(storageFile.exists())
    }
}

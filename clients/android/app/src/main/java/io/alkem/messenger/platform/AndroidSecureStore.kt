package io.alkem.messenger.platform

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Log
import uniffi.alkemio_ffi.FfiException
import uniffi.alkemio_ffi.FfiSecureStore
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Abstraction over authenticated symmetric encryption so [AndroidSecureStore] uses
 * Android Keystore AES-256-GCM in production while remaining 100% unit-testable on the JVM.
 */
interface SecureCipher {
    @Throws(GeneralSecurityException::class)
    fun encrypt(plaintext: ByteArray): ByteArray

    @Throws(GeneralSecurityException::class)
    fun decrypt(blob: ByteArray): ByteArray

    /**
     * Deletes and regenerates the underlying secret key when Android Keystore invalidates
     * an existing alias (e.g., lock-screen/biometric reset or OS upgrade).
     */
    @Throws(GeneralSecurityException::class)
    fun rotateKey()
}

/**
 * Production AES-256-GCM cipher backed by `AndroidKeyStore`.
 *
 * Wire format: `12-byte GCM IV || ciphertext+128-bit auth tag`.
 */
class AndroidKeystoreCipher(
    private val keyAlias: String = DEFAULT_KEY_ALIAS,
) : SecureCipher {

    override fun encrypt(plaintext: ByteArray): ByteArray {
        val key = getOrCreateKey()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        require(iv != null && iv.size == GCM_IV_LENGTH_BYTES) {
            "Unexpected GCM IV length: ${iv?.size}"
        }
        val ciphertext = cipher.doFinal(plaintext)
        return ByteArray(GCM_IV_LENGTH_BYTES + ciphertext.size).apply {
            System.arraycopy(iv, 0, this, 0, GCM_IV_LENGTH_BYTES)
            System.arraycopy(ciphertext, 0, this, GCM_IV_LENGTH_BYTES, ciphertext.size)
        }
    }

    override fun decrypt(blob: ByteArray): ByteArray {
        if (blob.size <= GCM_IV_LENGTH_BYTES) {
            throw AEADBadTagException("Ciphertext blob too short")
        }
        val key = getExistingKey() ?: throw AEADBadTagException("Keystore alias missing")
        val iv = blob.copyOfRange(0, GCM_IV_LENGTH_BYTES)
        val ciphertext = blob.copyOfRange(GCM_IV_LENGTH_BYTES, blob.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_LENGTH_BITS, iv))
        return cipher.doFinal(ciphertext)
    }

    override fun rotateKey() {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        if (ks.containsAlias(keyAlias)) {
            ks.deleteEntry(keyAlias)
        }
        generateKey()
    }

    private fun getExistingKey(): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        if (!ks.containsAlias(keyAlias)) return null
        return ks.getKey(keyAlias, null) as? SecretKey
    }

    private fun getOrCreateKey(): SecretKey {
        return getExistingKey() ?: generateKey()
    }

    private fun generateKey(): SecretKey {
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    companion object {
        const val DEFAULT_KEY_ALIAS = "io.alkem.messenger.secure_store.v1"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_IV_LENGTH_BYTES = 12
        private const val GCM_TAG_LENGTH_BITS = 128
    }
}

/**
 * Android Keystore + atomic file-backed implementation of Rust [FfiSecureStore].
 *
 * Guarantees:
 * - Encrypted at rest with AES-256-GCM keys held in `AndroidKeyStore`.
 * - Atomic write (`temp file -> fsync -> atomic rename`) inside `noBackupFilesDir`.
 * - Graceful recovery on Keystore invalidation/rotation or corrupted entries (never
 *   enters an unrecoverable crash loop).
 * - Stable [writerScopeId] so Rust `TokenManager` enforces single-writer lease semantics.
 */
class AndroidSecureStore(
    private val storageFile: File,
    private val scopeId: String,
    private val cipher: SecureCipher,
) : FfiSecureStore {

    private val lock = Any()

    constructor(
        context: Context,
        namespace: String = "default",
        keyAlias: String = AndroidKeystoreCipher.DEFAULT_KEY_ALIAS,
    ) : this(
        storageFile = File(
            File(context.noBackupFilesDir, "alkemio_secure_store"),
            "$namespace.v1.json",
        ),
        scopeId = "android-keystore:${context.packageName}:$namespace",
        cipher = AndroidKeystoreCipher(keyAlias),
    )

    override fun get(key: String): String? = synchronized(lock) {
        val entries = loadMapLenient()
        val encoded = entries[key] ?: return null
        val blob = try {
            Base64.getDecoder().decode(encoded)
        } catch (e: IllegalArgumentException) {
            safeLogWarn("Corrupted base64 entry for key '$key'; treating as absent", e)
            return null
        }

        return try {
            val plaintext = cipher.decrypt(blob)
            String(plaintext, StandardCharsets.UTF_8)
        } catch (e: GeneralSecurityException) {
            // Keystore key rotated/invalidated or ciphertext corrupted: never crash-loop.
            safeLogWarn("Keystore decrypt failed for key '$key'; treating entry as absent", e)
            null
        } catch (e: RuntimeException) {
            // Some OEM Android Keystore providers throw ProviderException / IllegalStateException
            // on hardware key invalidation.
            safeLogWarn("Keystore provider error decrypting key '$key'; treating entry as absent", e)
            null
        }
    }

    override fun set(key: String, value: String) = synchronized(lock) {
        val plaintext = value.toByteArray(StandardCharsets.UTF_8)
        var entries = loadMapLenient()

        val encrypted = try {
            cipher.encrypt(plaintext)
        } catch (e: Exception) {
            if (!isRecoverableKeystoreError(e)) {
                throw FfiException.Storage("Failed to encrypt secure value: ${e.javaClass.simpleName}")
            }
            safeLogWarn("Keystore key invalidated during write; rotating key and resetting store", e)
            try {
                cipher.rotateKey()
                entries = mutableMapOf()
                cipher.encrypt(plaintext)
            } catch (retryErr: Exception) {
                throw FfiException.Storage("Failed to encrypt after key rotation: ${retryErr.javaClass.simpleName}")
            }
        }

        entries[key] = Base64.getEncoder().encodeToString(encrypted)
        persistMapAtomically(entries)
    }

    override fun delete(key: String) = synchronized(lock) {
        val entries = loadMapLenient()
        if (entries.remove(key) != null) {
            persistMapAtomically(entries)
        }
    }

    override fun writerScopeId(): String = scopeId

    private fun loadMapLenient(): MutableMap<String, String> {
        if (!storageFile.exists()) return mutableMapOf()
        return try {
            val lines = storageFile.readLines(StandardCharsets.UTF_8)
            val result = mutableMapOf<String, String>()
            val decoder = Base64.getDecoder()
            for (line in lines) {
                val trimmed = line.trim()
                if (trimmed.isEmpty()) continue
                val sep = trimmed.indexOf(':')
                if (sep <= 0 || sep >= trimmed.lastIndex) {
                    safeLogWarn("Malformed entry in ${storageFile.name}; recovering cleanly", IllegalArgumentException("bad line"))
                    return mutableMapOf()
                }
                val rawKey = String(decoder.decode(trimmed.substring(0, sep)), StandardCharsets.UTF_8)
                val encodedVal = trimmed.substring(sep + 1)
                result[rawKey] = encodedVal
            }
            result
        } catch (e: Exception) {
            safeLogWarn("Corrupted secure store file ${storageFile.name}; recovering cleanly", e)
            mutableMapOf()
        }
    }

    private fun persistMapAtomically(entries: Map<String, String>) {
        val parent = storageFile.parentFile
        if (parent != null && !parent.exists() && !parent.mkdirs()) {
            throw FfiException.Storage("Unable to create secure storage directory")
        }

        val encoder = Base64.getEncoder()
        val serialized = buildString {
            for ((k, v) in entries) {
                val encodedKey = encoder.encodeToString(k.toByteArray(StandardCharsets.UTF_8))
                append(encodedKey)
                append(':')
                append(v)
                append('\n')
            }
        }
        val payload = serialized.toByteArray(StandardCharsets.UTF_8)
        val tmpFile = File(parent, "${storageFile.name}.tmp.${System.nanoTime()}")

        try {
            FileOutputStream(tmpFile).use { fos ->
                fos.write(payload)
                fos.flush()
                fos.fd.sync()
            }
            if (!tmpFile.renameTo(storageFile)) {
                // Fallback when atomic rename fails on a non-POSIX filesystem
                FileOutputStream(storageFile).use { fos ->
                    fos.write(payload)
                    fos.flush()
                    fos.fd.sync()
                }
                tmpFile.delete()
            }
        } catch (e: IOException) {
            tmpFile.delete()
            throw FfiException.Storage("Failed to persist secure store: ${e.message ?: "I/O error"}")
        }
    }

    private fun isRecoverableKeystoreError(error: Throwable): Boolean {
        return error is KeyPermanentlyInvalidatedException ||
            error is GeneralSecurityException ||
            error.javaClass.name.contains("ProviderException") ||
            error is IllegalStateException
    }

    private fun safeLogWarn(message: String, error: Throwable) {
        try {
            Log.w(TAG, message, error)
        } catch (_: RuntimeException) {
            // Unit-test JVM environment where android.util.Log may not be mocked
        }
    }

    companion object {
        private const val TAG = "AndroidSecureStore"
    }
}

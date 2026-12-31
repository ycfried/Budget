package com.getstag.app.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Where the session is persisted. Mirrors the iOS `SessionStore`
 * protocol: the shipped iOS default is the Keychain, never plaintext
 * defaults — [KeystoreSessionStore] is the Android equivalent
 * (AES-256-GCM under an AndroidKeyStore key, ciphertext in private
 * SharedPreferences). Tokens are never logged.
 */
interface SessionStore {
    fun load(): AuthSession?
    fun save(session: AuthSession?)
}

/** Non-persisting store (remember-me off, tests). */
class InMemorySessionStore(initial: AuthSession? = null) : SessionStore {
    @Volatile
    private var session: AuthSession? = initial

    override fun load(): AuthSession? = session
    override fun save(session: AuthSession?) {
        this.session = session
    }
}

/**
 * Default store: session JSON encrypted with a non-exportable
 * AndroidKeyStore AES-GCM key; only `base64(iv):base64(ciphertext)`
 * touches disk. A decrypt failure (key invalidated, corrupt prefs)
 * reads as "no session" and clears the entry — the user signs in
 * again instead of the app crashing on launch.
 */
class KeystoreSessionStore(context: Context) : SessionStore {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override fun load(): AuthSession? {
        val stored = prefs.getString(KEY_SESSION, null) ?: return null
        return try {
            val (ivB64, cipherB64) = stored.split(":", limit = 2)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(
                Cipher.DECRYPT_MODE,
                secretKey(),
                GCMParameterSpec(GCM_TAG_BITS, Base64.decode(ivB64, Base64.NO_WRAP)),
            )
            val plain = cipher.doFinal(Base64.decode(cipherB64, Base64.NO_WRAP))
            AuthSession.fromJsonOrNull(JSONObject(String(plain, Charsets.UTF_8)))
        } catch (_: Exception) {
            prefs.edit().remove(KEY_SESSION).apply()
            null
        }
    }

    override fun save(session: AuthSession?) {
        if (session == null) {
            prefs.edit().remove(KEY_SESSION).apply()
            return
        }
        try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            val iv = cipher.iv
            val encrypted = cipher.doFinal(session.toJson().toString().toByteArray(Charsets.UTF_8))
            val stored = Base64.encodeToString(iv, Base64.NO_WRAP) + ":" +
                Base64.encodeToString(encrypted, Base64.NO_WRAP)
            prefs.edit().putString(KEY_SESSION, stored).apply()
        } catch (_: Exception) {
            // Never fall back to plaintext. The in-memory session in
            // SupabaseClient still works for this process; the user
            // simply signs in again next launch.
            prefs.edit().remove(KEY_SESSION).apply()
        }
    }

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    private companion object {
        const val PREFS_NAME = "stage.session"
        const val KEY_SESSION = "onbudget.supabase.session.v1"
        const val KEY_ALIAS = "stage.session.key"
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val GCM_TAG_BITS = 128
    }
}

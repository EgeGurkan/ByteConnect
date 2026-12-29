package com.carriez.flutter_hbb

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Passwords of saved computers. The key stays in the safe part of Android and cannot be copied from there. */
object RdpSecrets {
    private const val ALIAS = "rdp-passwords"
    private const val STORE = "AndroidKeyStore"
    private const val HOW = "AES/GCM/NoPadding"
    private const val IV = 12

    private fun saved(): SecretKey? = KeyStore.getInstance(STORE).apply { load(null) }.getKey(ALIAS, null) as? SecretKey

    private fun key(): SecretKey {
        saved()?.let { return it }
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).apply { init(spec) }.generateKey()
    }

    /** Null where Android has no such place. Then the password is typed each time. */
    fun seal(text: String): String? = turn {
        val c = Cipher.getInstance(HOW).apply { init(Cipher.ENCRYPT_MODE, key()) }
        Base64.encodeToString(c.iv + c.doFinal(text.toByteArray()), Base64.NO_WRAP)
    }

    fun unseal(text: String): String? = turn {
        val b = Base64.decode(text, Base64.NO_WRAP)
        val c = Cipher.getInstance(HOW)
        c.init(Cipher.DECRYPT_MODE, saved(), GCMParameterSpec(128, b, 0, IV))
        String(c.doFinal(b, IV, b.size - IV))
    }

    private fun turn(f: () -> String): String? =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) null else runCatching(f).getOrNull()
}

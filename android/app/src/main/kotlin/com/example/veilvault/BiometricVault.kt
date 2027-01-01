package com.example.veilvault

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricPrompt
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class BiometricVault(private val activity: FragmentActivity) {
    private val alias = "veilvault.biometric.v1"
    private val store get() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private var pending = false

    fun clear() {
        store.deleteEntry(alias)
    }

    private fun newKey(): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setUserAuthenticationRequired(true)
            .apply {
                if (android.os.Build.VERSION.SDK_INT >= 30) {
                    setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
                }
            }
            .build())
        return generator.generateKey()
    }

    fun prompt(password: String?, wrapped: String?, result: MethodChannel.Result) {
        if (pending) return result.error("BUSY", "Authentication in progress", null)
        pending = true
        fun fail() {
            pending = false
            result.error("AUTH", "Use your master password and re-enable biometrics in Settings.", null)
        }
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val data = if (password != null) {
                cipher.init(Cipher.ENCRYPT_MODE, newKey())
                password.toByteArray()
            } else {
                val bytes = Base64.decode(requireNotNull(wrapped), Base64.NO_WRAP)
                cipher.init(Cipher.DECRYPT_MODE, store.getKey(alias, null),
                    GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
                bytes.copyOfRange(12, bytes.size)
            }
            val callback = object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(auth: BiometricPrompt.AuthenticationResult) {
                    try {
                        val authorized = requireNotNull(auth.cryptoObject?.cipher)
                        val output = authorized.doFinal(data)
                        val value = if (password == null) String(output, Charsets.UTF_8)
                            else Base64.encodeToString(authorized.iv + output, Base64.NO_WRAP)
                        output.fill(0)
                        pending = false
                        result.success(value)
                    } catch (_: Exception) {
                        fail()
                    } finally {
                        data.fill(0)
                    }
                }

                override fun onAuthenticationError(code: Int, message: CharSequence) {
                    data.fill(0)
                    pending = false
                    when (code) {
                        BiometricPrompt.ERROR_USER_CANCELED,
                        BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                        BiometricPrompt.ERROR_CANCELED -> result.success(null)
                        else -> result.error("BIOMETRIC", message.toString(), null)
                    }
                }
            }
            val info = BiometricPrompt.PromptInfo.Builder()
                .setTitle(if (password == null) "Unlock VeilVault" else "Enable biometric unlock")
                .setAllowedAuthenticators(androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG)
                .setNegativeButtonText("Cancel")
                .build()
            BiometricPrompt(activity, callback).authenticate(info, BiometricPrompt.CryptoObject(cipher))
        } catch (_: Exception) {
            fail()
        }
    }
}

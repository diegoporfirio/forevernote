package com.forevernote

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Android Keystore + AndroidX BiometricPrompt storage for the cached vault
 * master key.
 *
 * Unlike flutter_secure_storage's framework BiometricPrompt (which uses
 * applicationContext, an uncancelable CancellationSignal, and an empty
 * negative-button listener), this channel binds directly to the host
 * FragmentActivity, cancels cleanly on onPause/onDestroy, and guarantees every
 * MethodChannel.Result completes exactly once.
 */
class BiometricVaultKeystore(private val activity: FragmentActivity) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefsName = "forevernote_biometric_vault_v2"
    private val keystoreProvider = "AndroidKeyStore"
    private val cipherTransformation = "AES/GCM/NoPadding"

    private var activePrompt: BiometricPrompt? = null
    private var activeCallback: ((String, String) -> Unit)? = null

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "writeKey" -> {
                val keyName = call.argument<String>("keyName")
                val value = call.argument<String>("value")
                val title = call.argument<String>("title") ?: "ForeverNote"
                val subtitle = call.argument<String>("subtitle") ?: ""
                val negativeButton = call.argument<String>("negativeButton") ?: "Cancel"
                if (keyName.isNullOrEmpty() || value.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "Missing keyName or value", null)
                    return
                }
                writeKey(keyName, value, title, subtitle, negativeButton, result)
            }
            "readKey" -> {
                val keyName = call.argument<String>("keyName")
                val title = call.argument<String>("title") ?: "ForeverNote"
                val subtitle = call.argument<String>("subtitle") ?: ""
                val negativeButton = call.argument<String>("negativeButton") ?: "Cancel"
                if (keyName.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "Missing keyName", null)
                    return
                }
                readKey(keyName, title, subtitle, negativeButton, result)
            }
            "hasKey" -> {
                val keyName = call.argument<String>("keyName")
                if (keyName.isNullOrEmpty()) {
                    result.success(false)
                    return
                }
                result.success(hasStoredKey(keyName))
            }
            "deleteKey" -> {
                val keyName = call.argument<String>("keyName")
                if (!keyName.isNullOrEmpty()) {
                    deleteStoredKey(keyName)
                }
                result.success(null)
            }
            "cancelPendingPrompt" -> {
                cancelActivePrompt()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    fun cancelActivePrompt() {
        mainHandler.post {
            val prompt = activePrompt
            val cancelCallback = activeCallback
            activePrompt = null
            activeCallback = null
            try {
                prompt?.cancelAuthentication()
            } catch (_: Throwable) {
                // Best effort cancellation when Activity is tearing down.
            }
            cancelCallback?.invoke(
                "BIOMETRIC_CANCELED",
                "Biometric authentication error [5]: Canceled",
            )
        }
    }

    private fun aliasFor(keyName: String): String = "forevernote.biometric.v2.$keyName"

    private fun prefs() = activity.getSharedPreferences(prefsName, Context.MODE_PRIVATE)

    private fun hasStoredKey(keyName: String): Boolean {
        return try {
            val preferences = prefs()
            val hasCiphertext = !preferences.getString("${keyName}_ct", null).isNullOrEmpty()
            val hasIv = !preferences.getString("${keyName}_iv", null).isNullOrEmpty()
            if (!hasCiphertext || !hasIv) {
                return false
            }
            val keyStore = KeyStore.getInstance(keystoreProvider).apply { load(null) }
            keyStore.containsAlias(aliasFor(keyName))
        } catch (_: Throwable) {
            false
        }
    }

    private fun deleteStoredKey(keyName: String) {
        try {
            prefs().edit()
                .remove("${keyName}_ct")
                .remove("${keyName}_iv")
                .apply()
        } catch (_: Throwable) {
            // Best effort.
        }
        try {
            val keyStore = KeyStore.getInstance(keystoreProvider).apply { load(null) }
            val alias = aliasFor(keyName)
            if (keyStore.containsAlias(alias)) {
                keyStore.deleteEntry(alias)
            }
        } catch (_: Throwable) {
            // Best effort.
        }
    }

    private fun checkBiometricStatusError(): String? {
        val manager = BiometricManager.from(activity)
        return when (manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)) {
            BiometricManager.BIOMETRIC_SUCCESS -> null
            BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE ->
                "Biometric authentication error [12]: No biometric hardware"
            BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED ->
                "Biometric authentication error [11]: No biometrics enrolled"
            BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE ->
                "BIOMETRIC_UNAVAILABLE: Biometric hardware temporarily unavailable"
            else ->
                "BIOMETRIC_UNAVAILABLE: Biometric authentication unavailable"
        }
    }

    private fun generateBiometricKey(alias: String): SecretKey {
        val keyStore = KeyStore.getInstance(keystoreProvider).apply { load(null) }
        if (keyStore.containsAlias(alias)) {
            keyStore.deleteEntry(alias)
        }
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, keystoreProvider)
        val builder = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setUserAuthenticationParameters(
                0,
                KeyProperties.AUTH_BIOMETRIC_STRONG,
            )
        } else {
            @Suppress("DEPRECATION")
            builder.setUserAuthenticationValidityDurationSeconds(-1)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setUnlockedDeviceRequired(true)
        }
        keyGenerator.init(builder.build())
        return keyGenerator.generateKey()
    }

    private fun writeKey(
        keyName: String,
        valueBase64: String,
        title: String,
        subtitle: String,
        negativeButton: String,
        result: MethodChannel.Result,
    ) {
        mainHandler.post {
            if (activity.isFinishing || activity.isDestroyed) {
                result.error("BIOMETRIC_CANCELED", "Biometric authentication error [5]: Canceled", null)
                return@post
            }
            val statusError = checkBiometricStatusError()
            if (statusError != null) {
                result.error("BIOMETRIC_ERROR", statusError, null)
                return@post
            }
            val plainBytes = try {
                Base64.decode(valueBase64, Base64.DEFAULT)
            } catch (e: Throwable) {
                result.error("INVALID_ARGS", "Invalid base64 key payload", null)
                return@post
            }
            val cipher = try {
                val key = generateBiometricKey(aliasFor(keyName))
                Cipher.getInstance(cipherTransformation).apply {
                    init(Cipher.ENCRYPT_MODE, key)
                }
            } catch (e: Throwable) {
                result.error("KEYSTORE_ERROR", e.message ?: "Unable to initialize biometric key", null)
                return@post
            }

            authenticate(
                cipher = cipher,
                title = title,
                subtitle = subtitle,
                negativeButton = negativeButton,
                result = result,
                onAuthenticated = { authedCipher ->
                    val encrypted = authedCipher.doFinal(plainBytes)
                    val iv = authedCipher.iv
                    val committed = prefs().edit()
                        .putString("${keyName}_ct", Base64.encodeToString(encrypted, Base64.NO_WRAP))
                        .putString("${keyName}_iv", Base64.encodeToString(iv, Base64.NO_WRAP))
                        .commit()
                    if (!committed) {
                        throw IllegalStateException("Failed to persist biometric ciphertext")
                    }
                    true
                },
            )
        }
    }

    private fun readKey(
        keyName: String,
        title: String,
        subtitle: String,
        negativeButton: String,
        result: MethodChannel.Result,
    ) {
        mainHandler.post {
            if (activity.isFinishing || activity.isDestroyed) {
                result.error("BIOMETRIC_CANCELED", "Biometric authentication error [5]: Canceled", null)
                return@post
            }
            val statusError = checkBiometricStatusError()
            if (statusError != null) {
                result.error("BIOMETRIC_ERROR", statusError, null)
                return@post
            }
            val preferences = prefs()
            val ctBase64 = preferences.getString("${keyName}_ct", null)
            val ivBase64 = preferences.getString("${keyName}_iv", null)
            if (ctBase64.isNullOrEmpty() || ivBase64.isNullOrEmpty()) {
                result.success(null)
                return@post
            }
            val ciphertext = try {
                Base64.decode(ctBase64, Base64.DEFAULT)
            } catch (_: Throwable) {
                result.success(null)
                return@post
            }
            val iv = try {
                Base64.decode(ivBase64, Base64.DEFAULT)
            } catch (_: Throwable) {
                result.success(null)
                return@post
            }
            val cipher = try {
                val keyStore = KeyStore.getInstance(keystoreProvider).apply { load(null) }
                val key = keyStore.getKey(aliasFor(keyName), null) as? SecretKey
                if (key == null) {
                    result.success(null)
                    return@post
                }
                Cipher.getInstance(cipherTransformation).apply {
                    init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
                }
            } catch (e: KeyPermanentlyInvalidatedException) {
                result.error("KEY_INVALIDATED", "Key permanently invalidated", null)
                return@post
            } catch (e: Throwable) {
                result.error("KEYSTORE_ERROR", e.message ?: "Unable to open biometric key", null)
                return@post
            }

            authenticate(
                cipher = cipher,
                title = title,
                subtitle = subtitle,
                negativeButton = negativeButton,
                result = result,
                onAuthenticated = { authedCipher ->
                    val decrypted = authedCipher.doFinal(ciphertext)
                    Base64.encodeToString(decrypted, Base64.NO_WRAP)
                },
            )
        }
    }

    private fun authenticate(
        cipher: Cipher,
        title: String,
        subtitle: String,
        negativeButton: String,
        result: MethodChannel.Result,
        onAuthenticated: (Cipher) -> Any?,
    ) {
        // Never overlap two prompts: cancel any stale pending prompt first.
        if (activePrompt != null || activeCallback != null) {
            val previousPrompt = activePrompt
            val previousCancel = activeCallback
            activePrompt = null
            activeCallback = null
            try {
                previousPrompt?.cancelAuthentication()
            } catch (_: Throwable) {
                // Best effort.
            }
            previousCancel?.invoke(
                "BIOMETRIC_CANCELED",
                "Biometric authentication error [5]: Canceled",
            )
        }

        val responded = AtomicBoolean(false)
        fun finishSuccess(value: Any?) {
            if (responded.compareAndSet(false, true)) {
                activePrompt = null
                activeCallback = null
                result.success(value)
            }
        }

        fun finishError(code: String, message: String) {
            if (responded.compareAndSet(false, true)) {
                activePrompt = null
                activeCallback = null
                result.error(code, message, null)
            }
        }

        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(authResult: BiometricPrompt.AuthenticationResult) {
                    val authedCipher = authResult.cryptoObject?.cipher
                    if (authedCipher == null) {
                        finishError("BIOMETRIC_ERROR", "Missing authenticated cipher")
                        return
                    }
                    try {
                        finishSuccess(onAuthenticated(authedCipher))
                    } catch (e: KeyPermanentlyInvalidatedException) {
                        finishError("KEY_INVALIDATED", "Key permanently invalidated")
                    } catch (e: Throwable) {
                        finishError("KEYSTORE_ERROR", e.message ?: "Biometric crypto failure")
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    finishError(
                        "BIOMETRIC_ERROR",
                        "Biometric authentication error [$errorCode]: $errString",
                    )
                }
            },
        )

        val promptInfo = BiometricPrompt.PromptInfo.Builder()
            .setTitle(title)
            .apply {
                if (subtitle.isNotEmpty()) {
                    setSubtitle(subtitle)
                }
            }
            .setNegativeButtonText(negativeButton)
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .build()

        activePrompt = prompt
        activeCallback = { code, message -> finishError(code, message) }
        try {
            prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(cipher))
        } catch (e: Throwable) {
            finishError("BIOMETRIC_ERROR", e.message ?: "Failed to show biometric prompt")
        }
    }
}

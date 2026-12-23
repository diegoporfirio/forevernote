package com.forevernote

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private val screenSecurityChannel = "forevernote/screen_security"
    private val shareChannelName = "forevernote/share_target"
    private val biometricKeystoreChannelName = "forevernote/biometric_keystore"
    private var shareChannel: MethodChannel? = null
    private var pendingSharedText: String? = null
    private var biometricVaultKeystore: BiometricVaultKeystore? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingSharedText = extractSharedText(intent)
        // Block screenshots and app-switcher thumbnails by default until Dart
        // applies the persisted privacy setting.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun onPause() {
        biometricVaultKeystore?.cancelActivePrompt()
        super.onPause()
    }

    override fun onDestroy() {
        biometricVaultKeystore?.cancelActivePrompt()
        biometricVaultKeystore = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val text = extractSharedText(intent)
        if (text != null) {
            val channel = shareChannel
            if (channel != null) {
                channel.invokeMethod("onSharedText", text)
            } else {
                pendingSharedText = text
            }
        }
    }

    private fun extractSharedText(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_SEND) return null
        if (intent.type != "text/plain") return null
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()
        return if (text.isNullOrEmpty()) null else text
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        shareChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            shareChannelName,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "getSharedText") {
                    val text = pendingSharedText
                    pendingSharedText = null
                    result.success(text)
                } else {
                    result.notImplemented()
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            screenSecurityChannel,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    if (enabled) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        val keystore = BiometricVaultKeystore(this).also { biometricVaultKeystore = it }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            biometricKeystoreChannelName,
        ).setMethodCallHandler { call, result ->
            keystore.handleMethodCall(call, result)
        }
    }
}

package com.example.sgpwmobile

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.PersistableBundle
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Copies passwords to the clipboard marked as sensitive, so Android 13 and
 * later do not show them in the clipboard preview, and clears them again.
 */
class ClipboardChannelHandler(private val context: Context) {
    private val channelName = "com.example.sgpwmobile/clipboard"

    // Whether a password copied by this app may still be on the clipboard,
    // and the timestamp Android gave that copy (read back, as the local
    // ClipData does not get one), so clearing leaves a newer copy alone.
    private var pending = false
    private var copiedAt: Long? = null

    fun setupChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "copySensitive" -> {
                            copySensitive(call.argument<String>("text") ?: "")
                            result.success(null)
                        }
                        "clearIfUnchanged" -> result.success(clearIfUnchanged())
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("CLIPBOARD_FAILED", e.javaClass.simpleName, null)
                }
            }
    }

    private fun manager() =
        context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    private fun copySensitive(text: String) {
        val clip = ClipData.newPlainText("Password", text)
        val extras = PersistableBundle()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            extras.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        } else {
            // The key Android 13 uses, honoured by some earlier keyboards.
            extras.putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
        clip.description.extras = extras
        val mgr = manager()
        mgr.setPrimaryClip(clip)
        pending = true
        copiedAt = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            mgr.primaryClipDescription?.timestamp
        } else {
            null
        }
    }

    /**
     * Clears the clipboard if it still holds the clip copied last, and
     * returns whether it did. In the foreground the clip's timestamp tells
     * whether something newer was copied. In the background Android 10 and
     * later hide the clipboard from apps; then it is cleared anyway, as
     * password managers do, which can also remove a newer copy made in
     * another app during the timeout.
     */
    private fun clearIfUnchanged(): Boolean {
        if (!pending) return false
        val mgr = manager()
        val current = mgr.primaryClipDescription
        val stillOurs = when {
            current == null -> true // hidden from us in the background
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && copiedAt != null ->
                current.timestamp == copiedAt
            else -> current.label == "Password"
        }
        pending = false
        copiedAt = null
        if (!stillOurs) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            mgr.clearPrimaryClip()
        } else {
            mgr.setPrimaryClip(ClipData.newPlainText("", ""))
        }
        return true
    }
}

package com.example.sgpwmobile

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * PBKDF2-HMAC-SHA256 (RFC 8018) on the platform's native HMAC.
 *
 * The Dart implementation is very slow on 32-bit phones, where SHA-256's
 * 32-bit words don't fit Dart's small integers. This one takes the password
 * as UTF-8 bytes from Dart, so its result is the same as the Dart version's
 * for every password.
 */
class KdfChannelHandler {
    companion object {
        private const val CHANNEL = "com.example.sgpwmobile/kdf"
        private const val MAX_ITERATIONS = 10_000_000
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun setupChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "pbkdf2Sha256") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val password = call.argument<ByteArray>("password")
                val salt = call.argument<ByteArray>("salt")
                val iterations = call.argument<Int>("iterations") ?: 0
                val length = call.argument<Int>("length") ?: 0
                if (password == null || salt == null || iterations < 1 ||
                    iterations > MAX_ITERATIONS || length < 1 || length > 1024
                ) {
                    result.error("INVALID", "Invalid PBKDF2 arguments", null)
                    return@setMethodCallHandler
                }
                // Slow on purpose: keep it off the main thread.
                executor.execute {
                    try {
                        val key = pbkdf2(password, salt, iterations, length)
                        password.fill(0)
                        mainHandler.post { result.success(key) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("FAILED", e.javaClass.simpleName, null) }
                    }
                }
            }
    }

    private fun pbkdf2(password: ByteArray, salt: ByteArray, iterations: Int, length: Int): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        // An empty password is valid in PBKDF2 but not as a SecretKeySpec key;
        // HMAC treats an empty key like a block of zeros.
        mac.init(SecretKeySpec(if (password.isEmpty()) ByteArray(1) else password, "HmacSHA256"))
        val hLen = mac.macLength
        val out = ByteArray(length)
        val blocks = (length + hLen - 1) / hLen
        val u = ByteArray(hLen)
        val t = ByteArray(hLen)
        for (block in 1..blocks) {
            mac.update(salt)
            mac.update(byteArrayOf((block ushr 24).toByte(), (block ushr 16).toByte(), (block ushr 8).toByte(), block.toByte()))
            mac.doFinal(u, 0)
            System.arraycopy(u, 0, t, 0, hLen)
            for (i in 1 until iterations) {
                mac.update(u)
                mac.doFinal(u, 0)
                for (j in 0 until hLen) t[j] = (t[j].toInt() xor u[j].toInt()).toByte()
            }
            val offset = (block - 1) * hLen
            System.arraycopy(t, 0, out, offset, minOf(hLen, length - offset))
        }
        return out
    }
}

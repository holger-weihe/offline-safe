package com.example.sgpwmobile

import android.app.Activity
import android.nfc.TagLostException
import android.os.Handler
import android.os.Looper
import android.util.Base64
import com.yubico.yubikit.android.YubiKitManager
import com.yubico.yubikit.android.transport.nfc.NfcConfiguration
import com.yubico.yubikit.android.transport.nfc.NfcNotAvailable
import com.yubico.yubikit.android.transport.usb.DeviceFilter
import com.yubico.yubikit.android.transport.usb.UsbConfiguration
import com.yubico.yubikit.core.YubiKeyDevice
import com.yubico.yubikit.core.fido.CtapException
import com.yubico.yubikit.core.fido.FidoConnection
import com.yubico.yubikit.core.smartcard.SmartCardConnection
import com.yubico.yubikit.fido.client.PinRequiredClientError
import com.yubico.yubikit.fido.client.WebAuthnClient
import com.yubico.yubikit.fido.client.clientdata.ClientDataProvider
import com.yubico.yubikit.fido.client.extensions.HmacSecretExtension
import com.yubico.yubikit.fido.ctap.Ctap2Session
import com.yubico.yubikit.fido.webauthn.AuthenticatorSelectionCriteria
import com.yubico.yubikit.fido.webauthn.Extensions
import com.yubico.yubikit.fido.webauthn.PublicKeyCredentialCreationOptions
import com.yubico.yubikit.fido.webauthn.PublicKeyCredentialDescriptor
import com.yubico.yubikit.fido.webauthn.PublicKeyCredentialParameters
import com.yubico.yubikit.fido.webauthn.PublicKeyCredentialRequestOptions
import com.yubico.yubikit.fido.webauthn.PublicKeyCredentialRpEntity
import com.yubico.yubikit.fido.webauthn.PublicKeyCredentialUserEntity
import com.yubico.yubikit.fido.webauthn.SerializationType
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Talks to FIDO2 security keys (any vendor) over NFC or USB.
 *
 * Methods (each waits up to 60 s for a key to be tapped or plugged in):
 * - info: CTAP2 getInfo (versions, extensions, options)
 * - register(pin, salt?): makes a non-discoverable credential with hmac-secret
 * and, with a salt, returns its secret too
 * - secret(credentialIds, salt, pin): the hmac-secret output for the salt from
 * whichever listed credential is on the presented key
 * - cancel: stops waiting
 *
 * The PIN is passed through to the key and never stored.
 */
class FidoChannelHandler(private val activity: Activity) {
    companion object {
        private const val CHANNEL = "com.example.sgpwmobile/fido"
        private const val RP_ID = "offlinesafe.local"
        private const val RP_NAME = "Offline Safe"
        private const val WAIT_MS = 60_000L
    }

    private val manager by lazy { YubiKitManager(activity) }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val random = SecureRandom()
    private var channel: MethodChannel? = null
    private var pending: Pending? = null

    private class Pending(val result: MethodChannel.Result) {
        val done = AtomicBoolean(false)
        val working = AtomicBoolean(false)
    }

    fun setupChannel(flutterEngine: FlutterEngine) {
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        this.channel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> waitForKey(result) { device -> info(device) }
                "register" -> {
                    val pin = call.argument<String>("pin")
                    val salt = call.argument<String>("salt")
                    val exclude = call.argument<List<String>>("excludeCredentialIds") ?: emptyList()
                    waitForKey(result) { device -> register(device, pin, salt, exclude) }
                }
                "secret" -> {
                    val credentialIds = call.argument<List<String>>("credentialIds")
                    val salt = call.argument<String>("salt")
                    val pin = call.argument<String>("pin")
                    if (credentialIds.isNullOrEmpty() || salt == null) {
                        result.error("BAD_ARGS", "credentialIds and salt are required", null)
                    } else {
                        waitForKey(result) { device -> secret(device, credentialIds, salt, pin) }
                    }
                }
                "cancel" -> {
                    finish(null, "CANCELLED", "Cancelled")
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Tells Dart what is happening: keyFound, keyLost. */
    private fun status(state: String) {
        mainHandler.post { channel?.invokeMethod("status", mapOf("state" to state)) }
    }

    /**
     * Starts NFC and USB discovery and runs [work] on the first key found.
     * If the key is taken away too early (NFC "Tag was lost"), the request
     * keeps waiting and runs again when the key comes back.
     */
    private fun waitForKey(result: MethodChannel.Result, work: (YubiKeyDevice) -> Map<String, Any?>) {
        finish(null, "CANCELLED", "Replaced by a new request")
        val request = Pending(result)
        pending = request

        val onDevice: (YubiKeyDevice) -> Unit = { device ->
            if (!request.done.get() && request.working.compareAndSet(false, true)) {
                status("keyFound")
                worker.execute {
                    try {
                        val reply = work(device)
                        mainHandler.post { finish(reply, null, null) }
                    } catch (e: Exception) {
                        if (isConnectionLost(e)) {
                            status("keyLost")
                        } else {
                            val (code, message) = errorFor(e)
                            mainHandler.post { finish(null, code, message) }
                        }
                    } finally {
                        request.working.set(false)
                    }
                }
            }
        }

        // Accept every vendor's key, not only Yubico's.
        manager.startUsbDiscovery(UsbConfiguration().setDeviceFilter(DeviceFilter())) { onDevice(it) }
        try {
            manager.startNfcDiscovery(NfcConfiguration().timeout(15_000), activity) { onDevice(it) }
        } catch (e: NfcNotAvailable) {
            // USB only: NFC is missing or turned off.
        }
        mainHandler.postDelayed({
            if (pending === request) finish(null, "TIMEOUT", "No security key found")
        }, WAIT_MS)
    }

    private fun causes(e: Throwable) = generateSequence(e) { it.cause }.take(10)

    /** NFC contact or the USB connection broke off in the middle. */
    private fun isConnectionLost(e: Throwable) = causes(e).any {
        it is TagLostException || (it is IOException && it.message?.contains("lost", true) == true)
    }

    /** Maps a failure to a code that Dart turns into a message. */
    private fun errorFor(e: Exception): Pair<String, String> {
        if (e is PinRequiredClientError) return "PIN_REQUIRED" to "The key needs its PIN"
        val ctap = causes(e).filterIsInstance<CtapException>().firstOrNull()
        val code = when (ctap?.ctapError) {
            CtapException.ERR_PIN_INVALID -> "WRONG_PIN"
            CtapException.ERR_PIN_BLOCKED -> "PIN_BLOCKED"
            CtapException.ERR_PIN_AUTH_BLOCKED -> "PIN_AUTH_BLOCKED"
            CtapException.ERR_PIN_NOT_SET -> "PIN_NOT_SET"
            CtapException.ERR_PIN_POLICY_VIOLATION -> "PIN_POLICY"
            CtapException.ERR_NO_CREDENTIALS -> "WRONG_KEY"
            CtapException.ERR_CREDENTIAL_EXCLUDED -> "ALREADY_REGISTERED"
            CtapException.ERR_UNSUPPORTED_EXTENSION -> "NOT_SUPPORTED"
            CtapException.ERR_OPERATION_DENIED -> "DENIED"
            else -> if (e is HmacSecretMissing) "NOT_SUPPORTED" else "FAILED"
        }
        return code to "${e.javaClass.simpleName}: ${e.message}"
    }

    private class HmacSecretMissing(message: String) : Exception(message)

    private fun finish(reply: Map<String, Any?>?, code: String?, message: String?) {
        val request = pending ?: return
        if (!request.done.compareAndSet(false, true)) return
        pending = null
        try {
            manager.stopNfcDiscovery(activity)
        } catch (_: Exception) {
        }
        manager.stopUsbDiscovery()
        if (code == null) request.result.success(reply) else request.result.error(code, message, null)
    }

    private fun info(device: YubiKeyDevice): Map<String, Any?> {
        val info = if (device.supportsConnection(FidoConnection::class.java)) {
            device.openConnection(FidoConnection::class.java).use { Ctap2Session(it).cachedInfo }
        } else {
            device.openConnection(SmartCardConnection::class.java).use { Ctap2Session(it).cachedInfo }
        }
        return mapOf(
            "transport" to device.transport.name,
            "versions" to info.versions,
            "extensions" to info.extensions,
            "options" to info.options.mapValues { it.value.toString() },
            "aaguid" to info.aaguid.joinToString("") { "%02x".format(it) },
            "firmware" to info.firmwareVersion,
            "minPinLength" to info.minPinLength,
        )
    }

    private fun client(device: YubiKeyDevice): WebAuthnClient =
        WebAuthnClient.create(device, listOf(HmacSecretExtension(true)))

    /**
     * Makes a non-discoverable credential with hmac-secret. With [salt], it
     * then reads the secret for it in the same contact, so adding a key
     * needs only one tap (over USB the key may ask to be touched twice).
     */
    private fun register(
        device: YubiKeyDevice, pin: String?, salt: String?, exclude: List<String>,
    ): Map<String, Any?> {
        val options = PublicKeyCredentialCreationOptions(
            PublicKeyCredentialRpEntity(RP_NAME, RP_ID),
            PublicKeyCredentialUserEntity("offline-safe", bytes(16), RP_NAME),
            bytes(32),
            listOf(
                PublicKeyCredentialParameters("public-key", -7), // ES256
                PublicKeyCredentialParameters("public-key", -8), // EdDSA
            ),
            WAIT_MS,
            // A key that already holds one of these refuses: no key twice.
            exclude.map { PublicKeyCredentialDescriptor("public-key", unb64(it)) },
            AuthenticatorSelectionCriteria(null, "discouraged", "required"),
            "none",
            Extensions.fromMap(mapOf("hmacCreateSecret" to true)),
        )
        val credentialId = client(device).use { client ->
            val credential = client.makeCredential(
                clientData(), options, RP_ID, pin?.toCharArray(), null, null,
            )
            val results = credential.clientExtensionResults?.toMap(SerializationType.JSON) ?: emptyMap()
            if (results["hmacCreateSecret"] != true) {
                throw HmacSecretMissing("The key does not support hmac-secret")
            }
            b64(credential.rawId)
        }
        val reply = mutableMapOf<String, Any?>(
            "transport" to device.transport.name,
            "credentialId" to credentialId,
            "hmacCreateSecret" to true,
        )
        if (salt != null) {
            reply["secret"] = secret(device, listOf(credentialId), salt, pin)["secret"]
        }
        return reply
    }

    /**
     * Reads the hmac-secret output for [salt] from whichever of
     * [credentialIds] belongs to the presented key.
     */
    private fun secret(
        device: YubiKeyDevice, credentialIds: List<String>, salt: String, pin: String?,
    ): Map<String, Any?> {
        val options = PublicKeyCredentialRequestOptions(
            bytes(32),
            WAIT_MS,
            RP_ID,
            credentialIds.map { PublicKeyCredentialDescriptor("public-key", unb64(it)) },
            "required",
            Extensions.fromMap(mapOf("hmacGetSecret" to mapOf("salt1" to salt))),
        )
        client(device).use { client ->
            val credential = client.getAssertion(
                clientData(), options, RP_ID, pin?.toCharArray(), null,
            )
            val results = credential.clientExtensionResults?.toMap(SerializationType.JSON) ?: emptyMap()
            val output = (results["hmacGetSecret"] as? Map<*, *>)?.get("output1") as? String
                ?: throw HmacSecretMissing("The key returned no hmac-secret output")
            return mapOf(
                "transport" to device.transport.name,
                "credentialId" to b64(credential.rawId),
                "secret" to output,
            )
        }
    }

    private fun clientData(): ClientDataProvider =
        ClientDataProvider.fromHash(MessageDigest.getInstance("SHA-256").digest(bytes(32)))

    private fun bytes(n: Int) = ByteArray(n).also { random.nextBytes(it) }

    private fun b64(data: ByteArray) =
        Base64.encodeToString(data, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)

    private fun unb64(text: String) = Base64.decode(text, Base64.URL_SAFE or Base64.NO_PADDING)
}

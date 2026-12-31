package com.example.sgpwmobile

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.util.Base64
import com.yubico.yubikit.android.YubiKitManager
import com.yubico.yubikit.android.transport.nfc.NfcConfiguration
import com.yubico.yubikit.android.transport.nfc.NfcNotAvailable
import com.yubico.yubikit.android.transport.usb.DeviceFilter
import com.yubico.yubikit.android.transport.usb.UsbConfiguration
import com.yubico.yubikit.core.YubiKeyDevice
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
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * FEASIBILITY TEST ONLY: talks to a FIDO2 security key over NFC or USB.
 *
 * Methods (each waits up to 60 s for a key to be tapped or plugged in):
 * - info: CTAP2 getInfo (versions, extensions, options)
 * - register(pin): makes a non-discoverable credential with hmac-secret
 * - secret(credentialId, salt, pin): gets the hmac-secret output for the salt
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
    private var pending: Pending? = null

    private class Pending(val result: MethodChannel.Result) {
        val done = AtomicBoolean(false)
    }

    fun setupChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "info" -> waitForKey(result) { device -> info(device) }
                    "register" -> {
                        val pin = call.argument<String>("pin")
                        waitForKey(result) { device -> register(device, pin) }
                    }
                    "secret" -> {
                        val credentialId = call.argument<String>("credentialId")
                        val salt = call.argument<String>("salt")
                        val pin = call.argument<String>("pin")
                        if (credentialId == null || salt == null) {
                            result.error("BAD_ARGS", "credentialId and salt are required", null)
                        } else {
                            waitForKey(result) { device -> secret(device, credentialId, salt, pin) }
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

    /** Starts NFC and USB discovery and runs [work] on the first key found. */
    private fun waitForKey(result: MethodChannel.Result, work: (YubiKeyDevice) -> Map<String, Any?>) {
        finish(null, "CANCELLED", "Replaced by a new request")
        val request = Pending(result)
        pending = request

        val onDevice: (YubiKeyDevice) -> Unit = { device ->
            if (!request.done.get()) {
                worker.execute {
                    try {
                        val reply = work(device)
                        mainHandler.post { finish(reply, null, null) }
                    } catch (e: PinRequiredClientError) {
                        mainHandler.post { finish(null, "PIN_REQUIRED", "The key needs its PIN") }
                    } catch (e: Exception) {
                        val message = "${e.javaClass.simpleName}: ${e.message}"
                        mainHandler.post { finish(null, "FAILED", message) }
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

    private fun register(device: YubiKeyDevice, pin: String?): Map<String, Any?> {
        val options = PublicKeyCredentialCreationOptions(
            PublicKeyCredentialRpEntity(RP_NAME, RP_ID),
            PublicKeyCredentialUserEntity("feasibility-test", bytes(16), "Feasibility test"),
            bytes(32),
            listOf(
                PublicKeyCredentialParameters("public-key", -7), // ES256
                PublicKeyCredentialParameters("public-key", -8), // EdDSA
            ),
            WAIT_MS,
            null,
            AuthenticatorSelectionCriteria(null, "discouraged", "required"),
            "none",
            Extensions.fromMap(mapOf("hmacCreateSecret" to true)),
        )
        client(device).use { client ->
            val credential = client.makeCredential(
                clientData(), options, RP_ID, pin?.toCharArray(), null, null,
            )
            val results = credential.clientExtensionResults?.toMap(SerializationType.JSON) ?: emptyMap()
            return mapOf(
                "transport" to device.transport.name,
                "credentialId" to b64(credential.rawId),
                "hmacCreateSecret" to results["hmacCreateSecret"],
            )
        }
    }

    private fun secret(
        device: YubiKeyDevice, credentialId: String, salt: String, pin: String?,
    ): Map<String, Any?> {
        val options = PublicKeyCredentialRequestOptions(
            bytes(32),
            WAIT_MS,
            RP_ID,
            listOf(PublicKeyCredentialDescriptor("public-key", unb64(credentialId))),
            "required",
            Extensions.fromMap(mapOf("hmacGetSecret" to mapOf("salt1" to salt))),
        )
        client(device).use { client ->
            val credential = client.getAssertion(
                clientData(), options, RP_ID, pin?.toCharArray(), null,
            )
            val results = credential.clientExtensionResults?.toMap(SerializationType.JSON) ?: emptyMap()
            val output = (results["hmacGetSecret"] as? Map<*, *>)?.get("output1") as? String
                ?: throw IllegalStateException("The key returned no hmac-secret output")
            return mapOf("transport" to device.transport.name, "secret" to output)
        }
    }

    private fun clientData(): ClientDataProvider =
        ClientDataProvider.fromHash(MessageDigest.getInstance("SHA-256").digest(bytes(32)))

    private fun bytes(n: Int) = ByteArray(n).also { random.nextBytes(it) }

    private fun b64(data: ByteArray) =
        Base64.encodeToString(data, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)

    private fun unb64(text: String) = Base64.decode(text, Base64.URL_SAFE or Base64.NO_PADDING)
}

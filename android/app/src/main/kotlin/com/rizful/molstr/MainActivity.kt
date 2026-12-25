package com.rizful.molstr

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.view.WindowManager
import android.widget.TextView
import android.graphics.Typeface
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

class MainActivity : FlutterActivity() {
    private val secureChannel = "com.rizful.molstr/secure"
    private val appearanceChannel = "com.rizful.molstr/appearance"
    private val identityChannel = "com.rizful.molstr/identity"
    private val amberRequestCode = 8614
    private var pendingAmberResult: MethodChannel.Result? = null
    private var amberCompletionAfterResume: (() -> Unit)? = null

    override fun onPostResume() {
        super.onPostResume()
        val completion = amberCompletionAfterResume
        amberCompletionAfterResume = null
        if (completion != null) {
            // Post to the resumed window; never bypass Tor or retry a payment.
            window.decorView.post { completion() }
        }
    }

    override fun onDestroy() {
        amberCompletionAfterResume = null
        val pending = pendingAmberResult
        pendingAmberResult = null
        pending?.error("amber_interrupted", "Signer activity was interrupted.", null)
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, secureChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "blockScreenshots" -> {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        result.success(true)
                    }
                    "allowScreenshots" -> {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appearanceChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getSystemFontBytes" -> {
                        // A native TextView captures OEM/theme default overrides.
                        val typeface = TextView(this).typeface ?: Typeface.DEFAULT
                        Thread {
                            val bytes = SystemFontBytes.read(typeface)
                            runOnUiThread { result.success(bytes) }
                        }.start()
                    }
                    "getSystemFontFamily" -> {
                        // Family-name fallback only. A Flutter alias does not
                        // guarantee the OEM typeface; getSystemFontBytes is
                        // preferred on API 31+ to register the actual font.
                        var detected: String? = null
                        for (key in listOf("font_family", "system_locales_font", "oem_font_family")) {
                            try {
                                val candidate = Settings.System.getString(contentResolver, key)?.trim()
                                if (!candidate.isNullOrEmpty() && !candidate.contains('/')) {
                                    detected = candidate
                                    break
                                }
                            } catch (_: Exception) {
                            }
                        }
                        result.success(detected ?: "sans-serif")
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, identityChannel)
            .setMethodCallHandler { call, result ->
                val arguments = call.arguments as? Map<*, *>
                if (arguments == null) {
                    result.error(
                        "invalid_arguments",
                        "Invalid signer request.",
                        null,
                    )
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "getPublicKey" -> {
                        val permissions = arguments["permissions"] as? List<*>
                        launchAmberRequest(
                            method = "get_public_key",
                            payload = "",
                            packageName = null,
                            requestId = null,
                            currentUser = null,
                            permissions = permissions,
                            result = result,
                        )
                    }
                    "signEvent" -> {
                        val event = arguments["event"] as? Map<*, *>
                        val packageName = arguments["packageName"] as? String
                        val currentUser = arguments["currentUser"] as? String
                        val requestId = arguments["requestId"] as? String
                        if (event == null || packageName == null ||
                            currentUser == null || requestId == null
                        ) {
                            result.error(
                                "invalid_arguments",
                                "Invalid event signing request.",
                                null,
                            )
                        } else {
                            launchAmberRequest(
                                method = "sign_event",
                                payload = JSONObject(event).toString(),
                                packageName = packageName,
                                requestId = requestId,
                                currentUser = currentUser,
                                result = result,
                            )
                        }
                    }
                    "tryNip44Decrypt" -> {
                        val payload = arguments["ciphertext"] as? String
                        val packageName = arguments["packageName"] as? String
                        val currentUser = arguments["currentUser"] as? String
                        val pubkey = arguments["pubkey"] as? String
                        if (payload == null || packageName == null || currentUser == null || pubkey == null) {
                            result.error("invalid_arguments", "Invalid decryption request.", null)
                        } else {
                            // NIP-55: try only a previously remembered permission here.
                            // A missing provider/permission must not open an approval screen.
                            Thread {
                                var value: String? = null
                                var rejected = false
                                try {
                                    val uri = Uri.parse("content://$packageName.NIP44_DECRYPT")
                                    contentResolver.query(uri, arrayOf(payload, pubkey, currentUser), null, null, null)?.use { cursor ->
                                        rejected = cursor.getColumnIndex("rejected") >= 0
                                        val index = cursor.getColumnIndex("result")
                                        if (!rejected && index >= 0 && cursor.moveToFirst()) {
                                            value = cursor.getString(index)
                                        }
                                    }
                                } catch (_: Exception) {
                                    // No usable provider: foreground approval remains optional.
                                }
                                runOnUiThread {
                                    if (rejected) result.error("amber_rejected", "The request was rejected in Amber.", null)
                                    else result.success(value)
                                }
                            }.start()
                        }
                    }
                    "nip44Encrypt", "nip44Decrypt" -> {
                        val method = if (call.method == "nip44Encrypt") {
                            "nip44_encrypt"
                        } else {
                            "nip44_decrypt"
                        }
                        val payloadKey = if (method == "nip44_encrypt") {
                            "plaintext"
                        } else {
                            "ciphertext"
                        }
                        val payload = arguments[payloadKey] as? String
                        val packageName = arguments["packageName"] as? String
                        val currentUser = arguments["currentUser"] as? String
                        val pubkey = arguments["pubkey"] as? String
                        if (payload == null || packageName == null ||
                            currentUser == null || pubkey == null
                        ) {
                            result.error(
                                "invalid_arguments",
                                "Invalid encryption request.",
                                null,
                            )
                        } else {
                            launchAmberRequest(
                                method = method,
                                payload = payload,
                                packageName = packageName,
                                requestId = null,
                                currentUser = currentUser,
                                pubkey = pubkey,
                                result = result,
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun launchAmberRequest(
        method: String,
        payload: String,
        packageName: String?,
        requestId: String?,
        currentUser: String?,
        permissions: List<*>? = null,
        pubkey: String? = null,
        result: MethodChannel.Result,
    ) {
        if (pendingAmberResult != null) {
            result.error("signer_busy", "Another Amber request is pending.", null)
            return
        }

        val intent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("nostrsigner:${Uri.encode(payload)}"),
        ).apply {
            if (packageName != null) setPackage(packageName)
            putExtra("type", method)
            if (requestId != null) putExtra("id", requestId)
            if (currentUser != null) putExtra("current_user", currentUser)
            if (pubkey != null) putExtra("pubkey", pubkey)
            if (permissions != null) {
                putExtra("permissions", JSONArray(permissions).toString())
            }
        }

        pendingAmberResult = result
        try {
            startActivityForResult(intent, amberRequestCode)
        } catch (_: ActivityNotFoundException) {
            pendingAmberResult = null
            result.error(
                "amber_not_found",
                "No compatible Amber signer was found.",
                null,
            )
        } catch (_: Exception) {
            pendingAmberResult = null
            result.error("amber_launch_failed", "Could not open the Amber signer.", null)
        }
    }

    @Deprecated("Deprecated in Android")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != amberRequestCode) return

        val result = pendingAmberResult ?: return
        if (resultCode != Activity.RESULT_OK) {
            pendingAmberResult = null
            result.error("amber_failed", "Amber could not complete the request.", null)
            return
        }
        if (data?.getBooleanExtra("rejected", false) == true) {
            pendingAmberResult = null
            result.error("amber_rejected", "The request was rejected in Amber.", null)
            return
        }

        val response = mapOf(
            "result" to data?.getStringExtra("result"),
            "event" to data?.getStringExtra("event"),
            "package" to data?.getStringExtra("package"),
        )
        amberCompletionAfterResume = {
            pendingAmberResult = null
            result.success(response)
        }
    }
}

package com.example.one_blade

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

class MainActivity : FlutterActivity() {
    // khoá multicast: giữ khi sảnh đấu giao hữu đang mở, để máy không lọc gói mDNS dò người
    private var lock: WifiManager.MulticastLock? = null

    // lời xin quyền Bluetooth đang chờ người dùng trả lời
    private var permResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // giải mã gói ảnh miền xa (`lib/app/pack_cipher.dart`) bằng mã hoá có sẵn của hệ điều hành: AES-256-CTR,
        // 16 byte IV đầu tệp (`tool/pack_realms.py`), đọc ghi từng khúc 1 MB trên luồng nền
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "one_blade/pack").setMethodCallHandler { call, result ->
            if (call.method != "decrypt") return@setMethodCallHandler result.notImplemented()
            val from = call.argument<String>("from")!!
            val to = call.argument<String>("to")!!
            val key = call.argument<ByteArray>("key")!!
            Thread {
                val err = try {
                    decryptPack(from, to, key)
                    null
                } catch (e: Exception) {
                    e.message ?: e.toString()
                }
                runOnUiThread { if (err == null) result.success(null) else result.error("decrypt", err, null) }
            }.start()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "one_blade/net").setMethodCallHandler { call, result ->
            when (call.method) {
                "multicastLock" -> {
                    val on = call.arguments as? Boolean ?: false
                    if (on) {
                        if (lock == null) {
                            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                            lock = wifi.createMulticastLock("one_blade_lobby").apply { setReferenceCounted(false) }
                        }
                        lock?.acquire()
                    } else {
                        lock?.release()
                    }
                    result.success(null)
                }
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "blePermissions" -> requestBle(result)
                // 11 trở xuống: dò BLE cần bật định vị
                "locationOn" -> {
                    val lm = applicationContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
                    result.success(
                        if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled
                        else lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                            lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
                    )
                }
                // quyền Bluetooth bị từ chối hẳn (hộp thoại thôi hiện): mở trang thông tin ứng dụng, mục Quyền
                "openSettings" -> {
                    try {
                        val uri = Uri.fromParts("package", packageName, null)
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, uri)
                        startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("openSettings", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // quyền BLE theo mức API (spec Bluetooth mục 5): 12 trở lên "Thiết bị lân cận" (dò, phát, nối); 11 trở xuống vị
    // trí (thư viện BLE xét cả vị trí thô lẫn vị trí chính xác mới coi là đã cấp)
    private fun blePermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= 31) arrayOf(
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.BLUETOOTH_CONNECT,
        ) else arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)

    private fun requestBle(result: MethodChannel.Result) {
        val missing = blePermissions().filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        // lời xin cũ chưa có trả lời (hộp thoại bị huỷ khi Activity dựng lại...): trả "chưa cấp" cho lời cũ rồi xin
        // lại, không để lời nào chờ mãi
        permResult?.success(false)
        permResult = result
        requestPermissions(missing.toTypedArray(), BLE_REQUEST)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != BLE_REQUEST) return
        permResult?.success(grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED })
        permResult = null
    }

    override fun onDestroy() {
        // Activity mất thì lời xin không còn ai trả lời: báo "chưa cấp", sảnh hiện nút thử lại
        permResult?.success(false)
        permResult = null
        super.onDestroy()
    }

    companion object {
        private const val BLE_REQUEST = 4711
    }

    private fun decryptPack(from: String, to: String, key: ByteArray) {
        File(from).inputStream().use { src ->
            File(to).outputStream().use { dst ->
                val iv = ByteArray(16)
                var n = 0
                while (n < 16) {
                    val r = src.read(iv, n, 16 - n)
                    if (r < 0) throw IllegalStateException("short file")
                    n += r
                }
                val c = Cipher.getInstance("AES/CTR/NoPadding")
                c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
                val buf = ByteArray(1 shl 20)
                while (true) {
                    val r = src.read(buf)
                    if (r < 0) break
                    c.update(buf, 0, r)?.let { dst.write(it) }
                }
                c.doFinal()?.let { dst.write(it) }
            }
        }
    }
}

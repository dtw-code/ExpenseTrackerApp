package com.example.expense_tracker

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "expense_tracker/sms_permissions"
        private const val RECEIVE_SMS_REQUEST_CODE = 9102
    }

    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isReceiveSmsGranted" -> {
                        result.success(hasReceiveSmsPermission())
                    }

                    "requestReceiveSms" -> {
                        requestReceiveSmsPermission(result)
                    }

                    "isNotificationAccessGranted" -> {
                        result.success(hasNotificationAccess())
                    }

                    "openNotificationAccessSettings" -> {
                        openNotificationAccessSettings()
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun hasReceiveSmsPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECEIVE_SMS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestReceiveSmsPermission(result: MethodChannel.Result) {
        if (hasReceiveSmsPermission()) {
            result.success(true)
            return
        }

        if (pendingResult != null) {
            result.error("PERMISSION_BUSY", "Another permission request is running.", null)
            return
        }

        pendingResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.RECEIVE_SMS),
            RECEIVE_SMS_REQUEST_CODE,
        )
    }

    private fun hasNotificationAccess(): Boolean {
        val enabledListeners = Settings.Secure.getString(
            contentResolver,
            "enabled_notification_listeners",
        ) ?: return false

        val serviceComponent = ComponentName(this, BankAlertNotificationListenerService::class.java)
        val serviceFlatName = serviceComponent.flattenToString()
        return enabledListeners.contains(serviceFlatName)
    }

    private fun openNotificationAccessSettings() {
        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
        startActivity(intent)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)

        if (requestCode != RECEIVE_SMS_REQUEST_CODE) return

        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED

        pendingResult?.success(granted)
        pendingResult = null
    }
}

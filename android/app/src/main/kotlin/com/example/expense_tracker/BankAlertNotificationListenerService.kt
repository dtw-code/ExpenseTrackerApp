package com.example.expense_tracker

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

class BankAlertNotificationListenerService : NotificationListenerService() {
    companion object {
        private val allowedPackages = setOf(
            "com.google.android.apps.messaging",
            "com.samsung.android.messaging",
            "com.truecaller",
            "com.whatsapp",
        )
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val activeNotification = sbn ?: return
        if (!allowedPackages.contains(activeNotification.packageName)) {
            return
        }

        val extras = activeNotification.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString().orEmpty()

        val content = listOf(text, bigText)
            .filter { it.isNotBlank() }
            .joinToString(" ")
            .trim()

        if (content.isBlank()) {
            return
        }

        val senderHint = title.ifBlank { activeNotification.packageName }
        val parsedDebit = SmsParser.parseDebit(
            sender = senderHint,
            body = content,
            smsTimestampMillis = activeNotification.postTime,
            sourceType = "notification",
            contextHint = "$title $content",
        ) ?: return

        SmsExpenseStore(applicationContext).insertIfNew(parsedDebit)
    }
}

package com.example.expense_tracker

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony

class SmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) {
            return
        }

        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (messages.isEmpty()) {
            return
        }

        val fullBody = messages.joinToString(separator = "") { message ->
            message.messageBody.orEmpty()
        }
        val sender = messages.firstOrNull()?.originatingAddress
        val timestampMillis = messages.minOfOrNull { it.timestampMillis }
            ?: System.currentTimeMillis()

        val parsedDebit = SmsParser.parseDebit(
            sender = sender,
            body = fullBody,
            smsTimestampMillis = timestampMillis,
            sourceType = "sms",
        ) ?: return

        SmsExpenseStore(context).insertIfNew(parsedDebit)
    }
}

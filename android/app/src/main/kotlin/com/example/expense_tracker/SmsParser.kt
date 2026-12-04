package com.example.expense_tracker

import java.util.Locale
import java.util.regex.Pattern

data class ParsedSmsDebit(
    val sender: String,
    val amount: Double,
    val smsTimestampMillis: Long,
    val referenceNumber: String?,
    val sourceType: String,
    val fingerprint: String,
)

object SmsParser {
    // Keep this list strict to avoid personal-message spoofing.
    private val trustedSenderTokens = setOf(
        "UNIONB", // ex: JX-UNIONB-S
        "UNIONBANKOFINDIA", // full-name sender style
        "HDFCBK", // common HDFC bank alert suffix
        "HDFCBN", // alternate HDFC bank alert suffix
        "HDFCBANK", // full-name sender style
        "SBIINB", // common SBI internet banking alert suffix
        "SBIBNK", // SBI bank alerts
        "SBYONO", // SBI YONO alerts
        "ATMSBI", // SBI ATM alerts
        "STATEBANKOFINDIA", // full-name sender style
    )

    private val amountPattern = Pattern.compile(
        "(?:rs\\.?|inr)\\s*[:.]?\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)",
        Pattern.CASE_INSENSITIVE,
    )

    private val referencePattern = Pattern.compile(
        "(?:ref(?:erence)?\\s*no\\.?\\s*|utr\\s*:?\\s*)([A-Za-z0-9]+)",
        Pattern.CASE_INSENSITIVE,
    )

    fun parseDebit(
        sender: String?,
        body: String,
        smsTimestampMillis: Long,
        sourceType: String = "sms",
        contextHint: String? = null,
    ): ParsedSmsDebit? {
        val safeSender = sender?.trim().orEmpty()
        val trustedSignal = listOf(safeSender, contextHint.orEmpty(), body).joinToString(" ")
        if (!containsTrustedBankToken(trustedSignal)) return null

        val normalizedBody =
            body
                .lowercase(Locale.US)
                .replace("\n", " ")
                .replace(Regex("\\s+"), " ")
                .trim()

        if (!normalizedBody.contains("debit")) return null
        if (normalizedBody.contains("credit")) return null

        val amountMatch = amountPattern.matcher(normalizedBody)
        if (!amountMatch.find()) return null

        val rawAmount = amountMatch.group(1)?.replace(",", "") ?: return null
        val amount = rawAmount.toDoubleOrNull() ?: return null
        if (amount <= 0) return null

        val referenceMatch = referencePattern.matcher(normalizedBody)
        val reference = if (referenceMatch.find()) referenceMatch.group(1) else null

        val fingerprint = buildFingerprint(safeSender, amount, smsTimestampMillis, sourceType)

        return ParsedSmsDebit(
            sender = safeSender,
            amount = amount,
            smsTimestampMillis = smsTimestampMillis,
            referenceNumber = reference,
            sourceType = sourceType,
            fingerprint = fingerprint,
        )
    }

    private fun containsTrustedBankToken(rawText: String): Boolean {
        if (rawText.isBlank()) return false

        val normalizedText =
            rawText
                .uppercase(Locale.US)
                .replace(Regex("[^A-Z0-9]"), "")

        return trustedSenderTokens.any { token ->
            normalizedText.contains(token)
        }
    }

    private fun buildFingerprint(
        sender: String,
        amount: Double,
        timestampMillis: Long,
        sourceType: String,
    ): String {
        val normalizedAmount = String.format(Locale.US, "%.2f", amount)
        val normalizedSlot = timestampMillis / 1000
        val normalizedSender =
            sender
                .uppercase(Locale.US)
                .replace(Regex("[^A-Z0-9]"), "")
        val normalizedSource =
            sourceType
                .lowercase(Locale.US)
                .replace(Regex("[^a-z0-9]"), "")
        return "$normalizedSource|$normalizedSender|$normalizedAmount|$normalizedSlot"
    }
}

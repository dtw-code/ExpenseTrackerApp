package com.example.expense_tracker

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.UUID

class SmsExpenseStore(private val context: Context) {
    companion object {
        private const val DB_NAME = "expense_tracker.db"
        private const val EXPENSES_TABLE = "expenses"
        private const val SMS_DEFAULT_TITLE = "SMS Debit"
        private const val SMS_DEFAULT_CATEGORY = "leisure"
        private const val DEDUP_WINDOW_MS = 120_000L
    }

    fun insertIfNew(parsed: ParsedSmsDebit) {
        val dbPath = context.getDatabasePath(DB_NAME)
        dbPath.parentFile?.mkdirs()

        val db = SQLiteDatabase.openDatabase(
            dbPath.path,
            null,
            SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.CREATE_IF_NECESSARY,
        )

        db.use { database ->
            val columns = getExpenseColumns(database)
            if (!columns.containsAll(listOf("id", "title", "amount", "date", "category"))) {
                return
            }

            if (isDuplicate(database, columns, parsed)) {
                return
            }

            val values = ContentValues().apply {
                put("id", UUID.randomUUID().toString())
                put("title", SMS_DEFAULT_TITLE)
                put("amount", parsed.amount)
                put("date", toIsoTimestamp(parsed.smsTimestampMillis))
                put("category", SMS_DEFAULT_CATEGORY)

                if (columns.contains("source_type")) put("source_type", parsed.sourceType)
                if (columns.contains("source_sender")) put("source_sender", parsed.sender)
                if (columns.contains("source_ref")) put("source_ref", parsed.referenceNumber)
                if (columns.contains("source_sms_ts")) put("source_sms_ts", parsed.smsTimestampMillis)
                if (columns.contains("source_fingerprint")) put("source_fingerprint", parsed.fingerprint)
            }

            database.insert(EXPENSES_TABLE, null, values)
        }
    }

    private fun getExpenseColumns(db: SQLiteDatabase): Set<String> {
        val result = mutableSetOf<String>()
        db.rawQuery("PRAGMA table_info($EXPENSES_TABLE)", null).use { cursor ->
            val nameIndex = cursor.getColumnIndex("name")
            while (cursor.moveToNext()) {
                if (nameIndex >= 0) {
                    result.add(cursor.getString(nameIndex))
                }
            }
        }
        return result
    }

    private fun isDuplicate(
        db: SQLiteDatabase,
        columns: Set<String>,
        parsed: ParsedSmsDebit,
    ): Boolean {
        if (columns.contains("source_ref") && !parsed.referenceNumber.isNullOrBlank()) {
            val duplicateByReference = """
                SELECT id FROM $EXPENSES_TABLE
                WHERE source_ref = ?
                  AND ABS(amount - ?) < 0.0001
                LIMIT 1
            """.trimIndent()

            db.rawQuery(
                duplicateByReference,
                arrayOf(
                    parsed.referenceNumber,
                    parsed.amount.toString(),
                ),
            ).use { cursor ->
                if (cursor.moveToFirst()) return true
            }
        }

        if (columns.containsAll(listOf("source_sender", "source_sms_ts"))) {
            val duplicateBySource = """
                SELECT id FROM $EXPENSES_TABLE
                WHERE source_sender = ?
                  AND ABS(source_sms_ts - ?) <= ?
                  AND ABS(amount - ?) < 0.0001
                LIMIT 1
            """.trimIndent()

            db.rawQuery(
                duplicateBySource,
                arrayOf(
                    parsed.sender,
                    parsed.smsTimestampMillis.toString(),
                    DEDUP_WINDOW_MS.toString(),
                    parsed.amount.toString(),
                ),
            ).use { cursor ->
                if (cursor.moveToFirst()) return true
            }

            if (columns.contains("source_fingerprint")) {
                val duplicateByFingerprint = """
                    SELECT id FROM $EXPENSES_TABLE
                    WHERE source_fingerprint = ?
                    LIMIT 1
                """.trimIndent()

                db.rawQuery(
                    duplicateByFingerprint,
                    arrayOf(parsed.fingerprint),
                ).use { cursor ->
                    if (cursor.moveToFirst()) return true
                }
            }

            return false
        }

        // Fallback for pre-migration schema.
        val windowStart = toIsoTimestamp(parsed.smsTimestampMillis - DEDUP_WINDOW_MS)
        val windowEnd = toIsoTimestamp(parsed.smsTimestampMillis + DEDUP_WINDOW_MS)
        val fallbackQuery = """
            SELECT id FROM $EXPENSES_TABLE
            WHERE title = ?
              AND date >= ?
              AND date <= ?
              AND ABS(amount - ?) < 0.0001
            LIMIT 1
        """.trimIndent()

        db.rawQuery(
            fallbackQuery,
            arrayOf(
                SMS_DEFAULT_TITLE,
                windowStart,
                windowEnd,
                parsed.amount.toString(),
            ),
        ).use { cursor ->
            return cursor.moveToFirst()
        }
    }

    private fun toIsoTimestamp(timestampMillis: Long): String {
        return DateTimeFormatter.ISO_OFFSET_DATE_TIME.format(
            Instant.ofEpochMilli(timestampMillis).atOffset(ZoneOffset.UTC),
        )
    }
}

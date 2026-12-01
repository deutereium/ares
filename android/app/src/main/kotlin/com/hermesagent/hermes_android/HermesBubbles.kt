package com.hermesagent.hermes_android

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import java.security.MessageDigest

internal object HermesBubbles {
    const val ACTIVITY = "com.hermesagent.hermes_android.BubbleChatActivity"
    private const val CATEGORY = "android.shortcut.conversation"
    private const val DESIRED_HEIGHT_DP = 600

    data class Attached(
        val shortcutId: String,
        val metadata: NotificationCompat.BubbleMetadata,
    )

    fun attach(
        context: Context,
        connectionId: String,
        sessionId: String,
        title: String,
        sender: Person,
        icon: IconCompat,
        bubbleIntent: Intent,
    ): Attached? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val shortcutId = shortcutId(connectionId, sessionId)
        val label = title.trim()
            .ifBlank { sender.name?.toString()?.trim().orEmpty() }
            .ifBlank { "Ares" }
            .take(80)
        val shortcut = ShortcutInfoCompat.Builder(context, shortcutId)
            .setShortLabel(label)
            .setLongLabel(label)
            .setIcon(icon)
            .setIntent(bubbleIntent)
            .setLongLived(true)
            .setPerson(sender)
            .setCategories(setOf(CATEGORY))
            .build()
        runCatching { ShortcutManagerCompat.pushDynamicShortcut(context, shortcut) }
        val pending = PendingIntent.getActivity(
            context,
            1,
            bubbleIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val metadata = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            NotificationCompat.BubbleMetadata.Builder(shortcutId)
                .setDesiredHeight(DESIRED_HEIGHT_DP)
                .setAutoExpandBubble(false)
                .build()
        } else {
            NotificationCompat.BubbleMetadata.Builder(pending, icon)
                .setDesiredHeight(DESIRED_HEIGHT_DP)
                .setAutoExpandBubble(false)
                .build()
        }
        return Attached(shortcutId, metadata)
    }

    private fun shortcutId(connectionId: String, sessionId: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("$connectionId\u0000$sessionId".toByteArray(Charsets.UTF_8))
        return buildString {
            append("ares-chat-")
            digest.take(12).forEach { append("%02x".format(it.toInt() and 0xff)) }
        }
    }
}

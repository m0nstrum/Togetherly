@file:Suppress("DEPRECATION") // Movie exposes deterministic GIF seeking on API 24+.

package com.togetherly.love

import android.appwidget.AppWidgetManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Movie
import android.os.SystemClock
import android.widget.RemoteViews
import java.io.File

/** Only a user tap plays the GIF. A partial update leaves the other half,
 * text, profile and click targets alone. The still is restored at the end. */
internal object PairPhotoPlayer {
    private const val EDGE = 256
    private const val RUN_MS = 4_000L
    private const val STEP_MS = 100L

    private class Side(val movie: Movie, val mine: Boolean) {
        val bitmap = Bitmap.createBitmap(EDGE, EDGE, Bitmap.Config.RGB_565)
        val canvas = Canvas(bitmap)
        val photo = if (mine) R.id.my_bg_photo else R.id.partner_bg_photo
        val overlay = if (mine) R.id.my_overlay else R.id.partner_overlay
        val status = if (mine) R.id.my_status else R.id.partner_status
        val message = if (mine) R.id.my_message else R.id.partner_message
        val music = if (mine) R.id.my_music else R.id.partner_music

        fun render(views: RemoteViews, elapsed: Long, restore: Boolean) {
            movie.setTime((elapsed % movie.duration()).toInt())
            canvas.drawColor(Color.BLACK)
            movie.draw(canvas, 0f, 0f)
            views.setImageViewBitmap(photo, bitmap)
            // Stable text while the scene moves from light to dark and back.
            val ink = if (restore) WidgetContrast.inkFor(bitmap) else null
            views.setInt(overlay, "setBackgroundColor", ink?.veil ?: 0x99000000.toInt())
            views.setTextColor(status, ink?.primary ?: Color.WHITE)
            views.setTextColor(message, ink?.secondary ?: Color.WHITE)
            views.setTextColor(music, ink?.tertiary ?: Color.WHITE)
        }
    }

    private fun load(file: File?, mine: Boolean): Side? {
        val movie = file?.let { Movie.decodeFile(it.path) } ?: return null
        if (movie.width() != EDGE || movie.height() != EDGE ||
            movie.duration() !in 90..3000) return null
        return Side(movie, mine)
    }

    fun play(context: Context, target: PairPlayback, current: () -> Boolean) {
        val manager = AppWidgetManager.getInstance(context)
        val sides = listOfNotNull(load(target.mine, true), load(target.partner, false))
        if (sides.isEmpty()) return
        val started = SystemClock.elapsedRealtime()
        try {
            while (current()) {
                val tick = SystemClock.elapsedRealtime()
                val elapsed = tick - started
                val restore = elapsed >= RUN_MS
                val views = RemoteViews(context.packageName, R.layout.love_widget)
                sides.forEach { it.render(views, if (restore) 0L else elapsed, restore) }
                if (!current()) return
                manager.partiallyUpdateAppWidget(target.id, views)
                if (restore) return
                val left = STEP_MS - (SystemClock.elapsedRealtime() - tick)
                if (left > 0) Thread.sleep(left)
            }
        } finally {
            sides.forEach { it.bitmap.recycle() }
        }
    }
}

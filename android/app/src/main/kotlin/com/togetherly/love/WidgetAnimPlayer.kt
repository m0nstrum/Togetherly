package com.togetherly.love

import android.appwidget.AppWidgetManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Rect
import android.os.SystemClock
import android.widget.RemoteViews
import org.json.JSONObject
import java.io.File

/** Animation of the mascot pixel atlas. Pair photos use PairPhotoPlayer. */
object WidgetAnimPlayer {

    /** Сколько крутим по одному нажатию. Дальше остаётся статичный кадр. */
    private const val RUN_MS = 4_000L

    /** Быстрее сотни лончеры не держат, а батарею тратят заметно. */
    private const val MIN_STEP_MS = 90L

    data class Sheet(val cols: Int, val rows: Int, val cell: Int, val frames: Int, val stepMs: Long)

    /** Разобрать манифест. null — значит живого фото нет, работаем как раньше. */
    fun manifestOf(json: String?): Sheet? {
        if (json.isNullOrBlank()) return null
        return try {
            val o = JSONObject(json)
            val cols = o.optInt("cols", 0)
            val rows = o.optInt("rows", 0)
            val cell = o.optInt("cell", 0)
            if (cols <= 0 || rows <= 0 || cell <= 0) return null
            val frames = o.optInt("frames", cols * rows).coerceIn(1, cols * rows)
            val step = o.optInt("step_ms", 100).toLong().coerceAtLeast(MIN_STEP_MS)
            Sheet(cols, rows, cell, frames, step)
        } catch (e: Exception) {
            null
        }
    }

    /** Кадр пиксельного персонажа увеличивается в целое число раз.
     * RGB_565 экономит место в транзакции Binder.
     */
    fun playPixel(
        context: Context,
        widgetIds: IntArray,
        path: String,
        manifest: String,
        imageViewId: Int,
        targetPx: Int,
        backgroundColor: Int,
        runMs: Long = RUN_MS,
        render: () -> RemoteViews,
    ) {
        val sheet = manifestOf(manifest) ?: return
        val atlas = decodePixelAtlas(path) ?: return
        val manager = AppWidgetManager.getInstance(context)

        val k = maxOf(1, targetPx / sheet.cell)
        val side = sheet.cell * k
        val frame = Bitmap.createBitmap(side, side, Bitmap.Config.RGB_565)
        val canvas = Canvas(frame)
        val paint = android.graphics.Paint().apply { isFilterBitmap = false }
        val dst = Rect(0, 0, side, side)

        val started = SystemClock.elapsedRealtime()
        var index = 0
        try {
            while (SystemClock.elapsedRealtime() - started < runMs) {
                val tick = SystemClock.elapsedRealtime()
                val i = index % sheet.frames
                val src = Rect(
                    (i % sheet.cols) * sheet.cell,
                    (i / sheet.cols) * sheet.cell,
                    (i % sheet.cols) * sheet.cell + sheet.cell,
                    (i / sheet.cols) * sheet.cell + sheet.cell,
                )
                canvas.drawColor(backgroundColor)
                canvas.drawBitmap(atlas, src, dst, paint)

                val views = render()
                views.setImageViewBitmap(imageViewId, frame)
                widgetIds.forEach { manager.updateAppWidget(it, views) }

                index++
                val spent = SystemClock.elapsedRealtime() - tick
                if (spent < sheet.stepMs) Thread.sleep(sheet.stepMs - spent)
            }
        } catch (e: InterruptedException) {
            // Прервали — остаётся последний кадр, это нормальное завершение.
        } finally {
            atlas.recycle()
        }
    }

    /** Атлас пиксель-арта: с прозрачностью и без пересчёта под плотность. */
    private fun decodePixelAtlas(path: String): Bitmap? {
        val f = File(path)
        if (!f.exists() || f.length() <= 0) return null
        return try {
            val opts = BitmapFactory.Options().apply {
                inScaled = false
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            BitmapFactory.decodeFile(path, opts)
        } catch (e: Throwable) {
            null
        }
    }
}

package com.togetherly.love

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.media.MediaMetadataRetriever
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream

/** Decode only local camera / picker files. No audio, storage, network or EXIF. */
internal object LivePhotoFrames {
    private const val EDGE = 256
    private const val MAX_BYTES = 25L * 1024 * 1024

    fun register(messenger: BinaryMessenger) {
        MethodChannel(
            messenger, "tethered/live_photo", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            if (call.method != "frames") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val frames = try {
                extract(File(call.arguments as String))
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
            if (frames == null) result.error("unreadable", null, null)
            else result.success(frames)
        }
    }

    private fun extract(source: File): Map<String, Any> {
        require(source.isAbsolute && source.isFile && source.length() in 1..MAX_BYTES)
        val media = MediaMetadataRetriever()
        try {
            // A file descriptor cannot be interpreted as a URL by the decoder.
            FileInputStream(source).use { media.setDataSource(it.fd) }
            val duration = media.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()?.coerceAtMost(3000L) ?: error("duration")
            require(duration > 0)
            val count = ((duration + 159) / 160).toInt().coerceIn(2, 18)
            val frames = ArrayList<ByteArray>(count)
            if (Build.VERSION.SDK_INT < 27) {
                val w = media.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                    ?.toLongOrNull() ?: error("size")
                val h = media.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                    ?.toLongOrNull() ?: error("size")
                require(w in 1..8192 && h in 1..8192 && w * h <= 12_582_912L)
            }
            val frame = Bitmap.createBitmap(EDGE, EDGE, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(frame)
                val dst = Rect(0, 0, EDGE, EDGE)
                val paint = Paint(Paint.FILTER_BITMAP_FLAG)
                for (i in 0 until count) {
                    val timeUs = duration * 1000 * i / count
                    val option = MediaMetadataRetriever.OPTION_CLOSEST
                    val raw = if (Build.VERSION.SDK_INT >= 27) {
                        media.getScaledFrameAtTime(timeUs, option, 768, 768)
                    } else {
                        media.getFrameAtTime(timeUs, option)
                    } ?: error("frame")
                    try {
                        val side = minOf(raw.width, raw.height)
                        val x = (raw.width - side) / 2
                        val y = (raw.height - side) / 2
                        canvas.drawBitmap(raw, Rect(x, y, x + side, y + side), dst, paint)
                        val buffer = ByteArrayOutputStream()
                        check(frame.compress(Bitmap.CompressFormat.JPEG, 90, buffer))
                        frames.add(buffer.toByteArray())
                    } finally {
                        raw.recycle()
                    }
                }
            } finally {
                frame.recycle()
            }
            return mapOf("frames" to frames, "stepMs" to maxOf(90L, duration / count))
        } finally {
            media.release()
        }
    }
}

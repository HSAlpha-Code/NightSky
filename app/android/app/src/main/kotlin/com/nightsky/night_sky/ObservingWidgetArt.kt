package com.nightsky.night_sky

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.PI

/** Small bitmaps drawn for the launcher's RemoteViews. Coordinates are in a 48-unit square. */
internal class ObservingWidgetArt(nightVision: Boolean) {
    private val light = if (nightVision) 0xffff6666.toInt() else 0xffe8e8ff.toInt()
    private val muted = if (nightVision) 0xffab4d52.toInt() else 0xff8899c9.toInt()
    private val tile = if (nightVision) 0xff29191e.toInt() else 0xff1e2942.toInt()

    fun calendar(content: CalendarWidgetContent): Bitmap {
        val cycle = content.moonCycle
        return when {
            cycle != null -> draw { canvas, paint -> moon(canvas, paint, cycle) }
            content.meteor -> draw(::meteor)
            else -> draw(::unavailable)
        }
    }

    fun darkness(state: DarkWindow.State): Bitmap {
        if (state == DarkWindow.State.UNAVAILABLE) return draw(::unavailable)
        return draw { canvas, paint ->
            paint.color = muted
            canvas.drawLine(9f, 32f, 39f, 32f, paint)
            paint.color = light
            when (state) {
                DarkWindow.State.DARK -> {
                    star(canvas, paint, 23f, 20f, 5f)
                    canvas.drawCircle(33f, 14f, 1.3f, paint)
                    canvas.drawCircle(14f, 24f, 1.1f, paint)
                }
                DarkWindow.State.UPCOMING -> {
                    canvas.drawArc(17f, 25f, 31f, 39f, 180f, 180f, false, paint)
                    canvas.drawLine(24f, 17f, 24f, 21f, paint)
                    canvas.drawLine(13f, 22f, 16f, 25f, paint)
                    canvas.drawLine(35f, 22f, 32f, 25f, paint)
                }
                DarkWindow.State.NO_DARKNESS -> {
                    canvas.drawCircle(24f, 20f, 5f, paint)
                    canvas.drawLine(24f, 10f, 24f, 12f, paint)
                    canvas.drawLine(14f, 20f, 16f, 20f, paint)
                    canvas.drawLine(32f, 20f, 34f, 20f, paint)
                    canvas.drawLine(24f, 28f, 24f, 29f, paint)
                }
                DarkWindow.State.UNAVAILABLE -> Unit
            }
        }
    }

    private fun draw(symbol: (Canvas, Paint) -> Unit): Bitmap {
        val bitmap = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.scale(2f, 2f)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = tile
            strokeWidth = 1.5f
            strokeCap = Paint.Cap.ROUND
        }
        canvas.drawRoundRect(0f, 0f, 48f, 48f, 13f, 13f, paint)
        symbol(canvas, paint)
        return bitmap
    }

    private fun moon(canvas: Canvas, paint: Paint, cycle: Double) {
        val center = 24f
        val radius = 13f
        val edge = RectF(center - radius, center - radius, center + radius, center + radius)

        paint.color = muted
        paint.style = Paint.Style.STROKE
        canvas.drawCircle(center, center, radius, paint)
        paint.style = Paint.Style.FILL
        if (cycle == 0.0) return

        // Waxing lights the right limb in this schematic. Mirror it for waning.
        val terminator = radius * cos(2 * PI * cycle).toFloat()
        val width = abs(terminator)
        val lit = Path().apply {
            arcTo(edge, -90f, 180f, true)
            if (width < 0.01f) {
                lineTo(center, edge.top)
            } else {
                val ellipse = RectF(center - width, edge.top, center + width, edge.bottom)
                arcTo(ellipse, 90f, if (terminator > 0) -180f else 180f, false)
            }
            close()
        }
        canvas.save()
        if (cycle > 0.5) canvas.scale(-1f, 1f, center, center)
        paint.color = light
        canvas.drawPath(lit, paint)
        canvas.restore()
    }

    private fun meteor(canvas: Canvas, paint: Paint) {
        paint.color = muted
        canvas.drawLine(13f, 26f, 27f, 12f, paint)
        canvas.drawLine(23f, 33f, 35f, 21f, paint)
        paint.color = light
        canvas.drawLine(18f, 31f, 34f, 15f, paint)
        canvas.drawCircle(18f, 31f, 2.7f, paint)
        star(canvas, paint, 34f, 30f, 3f)
    }

    private fun unavailable(canvas: Canvas, paint: Paint) {
        paint.color = muted
        paint.style = Paint.Style.STROKE
        canvas.drawCircle(24f, 24f, 10f, paint)
        paint.style = Paint.Style.FILL
        canvas.drawLine(20f, 24f, 28f, 24f, paint)
    }

    private fun star(canvas: Canvas, paint: Paint, x: Float, y: Float, radius: Float) {
        val shoulder = radius / 4f
        val shape = Path().apply {
            moveTo(x, y - radius)
            lineTo(x + shoulder, y - shoulder)
            lineTo(x + radius, y)
            lineTo(x + shoulder, y + shoulder)
            lineTo(x, y + radius)
            lineTo(x - shoulder, y + shoulder)
            lineTo(x - radius, y)
            lineTo(x - shoulder, y - shoulder)
            close()
        }
        canvas.drawPath(shape, paint)
    }
}

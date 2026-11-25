package com.nightsky.night_sky

import java.text.DateFormat
import java.util.Date

internal const val HOUR = 3_600_000L
internal data class ObservingEvent(val id: String, val title: String, val utc: Long, val kind: String) {
    // An opted-in alarm may catch up after reboot, until its event expires.
    fun trigger(now: Long, restoring: Boolean): Long? = when {
        utc <= now -> null
        utc - HOUR > now -> utc - HOUR
        restoring -> now
        else -> null
    }
}

internal fun localStamp(time: Long): String =
    DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(time))

internal data class CalendarWidgetContent(
    val title: String,
    val detail: String,
    val moonCycle: Double? = null,
    val meteor: Boolean = false,
)

// Fraction of a lunar cycle since new moon, using the bundled phase times.
private fun phasePoint(kind: String): Double = when (kind) {
    "new" -> 0.0
    "first" -> 0.25
    "full" -> 0.5
    "last" -> 0.75
    else -> error("Unknown lunar phase: $kind")
}

internal fun calendarWidgetContent(
    events: List<ObservingEvent>,
    now: Long,
    moon: Boolean,
): CalendarWidgetContent {
    val title = if (moon) "Moon phase" else "Next observing event"
    val next = events.firstOrNull { it.utc > now && (!moon || it.kind != "shower") }
    if (next == null || now < events.first().utc) {
        return CalendarWidgetContent(title, "Outside bundled calendar")
    }
    if (!moon) {
        return if (next.kind == "shower") {
            CalendarWidgetContent(next.title, "Approx. ${localStamp(next.utc)}", meteor = true)
        } else {
            CalendarWidgetContent(next.title, localStamp(next.utc), moonCycle = phasePoint(next.kind))
        }
    }
    val previous = events.lastOrNull { it.kind != "shower" && it.utc <= now }
        ?: return CalendarWidgetContent(title, "Outside bundled lunar calendar")
    val elapsed = now - previous.utc
    val phase = when {
        elapsed < 60_000L -> previous.title
        next.kind == "first" -> "Waxing crescent"
        next.kind == "full" -> "Waxing gibbous"
        next.kind == "last" -> "Waning gibbous"
        else -> "Waning crescent"
    }
    val progress = elapsed.toDouble() / (next.utc - previous.utc)
    val cycle = phasePoint(previous.kind) + 0.25 * progress
    return CalendarWidgetContent(phase, "Next: ${next.title} · ${localStamp(next.utc)}", cycle)
}

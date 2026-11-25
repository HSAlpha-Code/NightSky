package com.nightsky.night_sky

import java.time.Instant
import java.util.Locale
import java.util.TimeZone

fun main() {
    Locale.setDefault(Locale.US)
    TimeZone.setDefault(TimeZone.getTimeZone("America/New_York"))
    // Spring forward. A single elapsed hour crosses two local clock hours.
    val utc = Instant.parse("2026-03-08T07:30:00Z").toEpochMilli()
    val moon = ObservingEvent("full", "Full Moon", utc, "full")
    check(localStamp(utc - HOUR).contains("1:30"))
    check(localStamp(utc).contains("3:30"))
    check(moon.trigger(utc - 2 * HOUR, false) == utc - HOUR)
    check(moon.trigger(utc - HOUR / 2, false) == null)
    check(moon.trigger(utc - HOUR / 2, true) == utc - HOUR / 2)
    check(moon.trigger(utc, true) == null)

    val shower = ObservingEvent("shower", "Meteor maximum", utc + HOUR, "shower")
    val quarter = ObservingEvent("quarter", "Last Quarter", utc + 168 * HOUR, "last")
    val events = listOf(moon, shower, quarter)
    val full = calendarWidgetContent(events, utc, moon = true)
    check(full.title == "Full Moon" && full.moonCycle == 0.5)
    val gibbous = calendarWidgetContent(events, utc + 84 * HOUR, moon = true)
    check(gibbous.title == "Waning gibbous" && gibbous.moonCycle == 0.625)
    val meteor = calendarWidgetContent(events, utc, moon = false)
    check(meteor.title == "Meteor maximum" && meteor.meteor && meteor.detail.startsWith("Approx."))
    val nextQuarter = calendarWidgetContent(events, utc + HOUR, moon = false)
    check(nextQuarter.title == "Last Quarter" && nextQuarter.moonCycle == 0.75)
    val expired = calendarWidgetContent(events, quarter.utc + HOUR, moon = false)
    check(expired.detail == "Outside bundled calendar" && expired.moonCycle == null && !expired.meteor)

    val newMoon = ObservingEvent("new", "New Moon", quarter.utc + 168 * HOUR, "new")
    val first = ObservingEvent("first", "First Quarter", newMoon.utc + 168 * HOUR, "first")
    val phases = events + listOf(newMoon, first)
    check(calendarWidgetContent(phases, quarter.utc + 84 * HOUR, true).moonCycle == 0.875)
    check(calendarWidgetContent(phases, newMoon.utc, true).moonCycle == 0.0)
    check(calendarWidgetContent(phases, newMoon.utc + 84 * HOUR, true).moonCycle == 0.125)
}

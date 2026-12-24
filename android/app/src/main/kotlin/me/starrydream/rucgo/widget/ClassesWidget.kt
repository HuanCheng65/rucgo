package me.starrydream.rucgo.widget

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.LocalContext
import androidx.glance.LocalSize
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.appWidgetBackground
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.background
import androidx.glance.currentState
import androidx.glance.layout.Column
import androidx.glance.layout.ColumnScope
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.width
import androidx.glance.text.Text
import androidx.glance.unit.ColorProvider
import es.antonborri.home_widget.HomeWidgetGlanceState
import es.antonborri.home_widget.HomeWidgetGlanceStateDefinition
import es.antonborri.home_widget.HomeWidgetGlanceWidgetReceiver
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import me.starrydream.rucgo.R
import org.json.JSONObject

/**
 * 日程：接下来的一项（2×2）、那一天剩下的几项（4×2）、当天的全部（4×4）。课、考试、预约
 * 与自己添加的都在里面。
 *
 * 「接下来」由此刻从快照里挑：快照是近两周的，带绝对时刻；每一项的起止时刻由 Dart 那边
 * 排的闹钟叫这里重画。
 */
class ClassesWidget : GlanceAppWidget() {
    override val stateDefinition = HomeWidgetGlanceStateDefinition()

    override val sizeMode = SizeMode.Responsive(setOf(SMALL, WIDE, LARGE))

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        provideContent {
            val prefs = currentState<HomeWidgetGlanceState>().preferences
            Content(localized(LocalContext.current, prefs), prefs)
        }
    }

    companion object {
        val SMALL = DpSize(110.dp, 110.dp)
        val WIDE = DpSize(250.dp, 110.dp)
        val LARGE = DpSize(250.dp, 250.dp)
    }
}

class ClassesWidgetReceiver : HomeWidgetGlanceWidgetReceiver<ClassesWidget>() {
    override val glanceAppWidget = ClassesWidget()
}

/** 一节课、一场考试、一项预约，或者自己添加的一条日程。 */
private class Entry(
    val from: Long,
    val to: Long,
    val title: String,
    val place: String,
    val allDay: Boolean,
    /** 为 false 时只知道几点开始（考试），[to] 只用来判断有没有过去，不写出来。 */
    val endKnown: Boolean,
    val surface: ColorProvider,
    val text: ColorProvider,
)

private fun JSONObject.objects(key: String): List<JSONObject> =
    getJSONArray(key).let { array -> (0 until array.length()).map { array.getJSONObject(it) } }

/** 几份快照拼成一份：课用课程的颜色，考试反色，其余浅底。 */
private fun entries(prefs: SharedPreferences): List<Entry> {
    fun entry(e: JSONObject, title: String, surface: ColorProvider, text: ColorProvider) = Entry(
        e.getLong("from"), e.getLong("to"), title, e.optString("place"), e.optBoolean("allDay"),
        e.optBoolean("endKnown", true), surface, text,
    )
    val classes = prefs.json(Keys.CLASSES)?.objects("days").orEmpty().flatMap { it.objects("events") }.map {
        val (surface, text) = courseColors(it.getJSONObject("tint"))
        entry(it, it.getString("title"), surface, text)
    }
    val exams = prefs.json(Keys.EXAMS)?.objects("items").orEmpty()
        .map { entry(it, it.getString("title"), Palette.inverse, Palette.onInverse) }
    val events = prefs.json(Keys.EVENTS)?.objects("items").orEmpty()
        .map { entry(it, it.getString("title"), Palette.surfaceMuted, Palette.textPrimary) }
    val reservations = prefs.json(Keys.RESERVATIONS)?.objects("items").orEmpty()
        .map { entry(it, it.getString("name"), Palette.surfaceMuted, Palette.textPrimary) }
    return classes + exams + events + reservations
}

/**
 * 要显示的那一天与它剩下的几项。今天没有剩下的就是往后最近有安排的那天；都没有为 null。
 *
 * 哪一天按有时刻的算，全天的排在那天的最后：全天的一整天都没结束，按它算会挡住明早的课。
 */
private fun upcoming(all: List<Entry>, now: Long, today: LocalDate): Pair<LocalDate, List<Entry>>? {
    // 昨天开始、还没结束的算今天的。
    fun dayOf(e: Entry) = maxOf(instant(e.from).toLocalDate(), today)
    val left = all.filter { it.to > now }
    val day = left.filter { !it.allDay }.minOfOrNull(::dayOf) ?: left.minOfOrNull(::dayOf) ?: return null
    val timed = left.filter { !it.allDay && dayOf(it) == day }.sortedBy { it.from }
    val allDay = left.filter { it.allDay && dayOf(it) <= day && instant(it.to - 1).toLocalDate() >= day }
    return Pair(day, timed + allDay)
}

@Composable
private fun Content(context: Context, prefs: SharedPreferences) {
    val classes = prefs.json(Keys.CLASSES)
    val size = LocalSize.current
    Column(
        modifier = panel().appWidgetBackground().fillMaxSize().padding(horizontal = 16.dp, vertical = 14.dp)
            .clickable(openApp(context, "timetable")),
    ) {
        if (classes == null && prefs.json(Keys.EVENTS) == null) {
            Placeholder(context.getString(R.string.widget_open_app))
            return@Column
        }
        val today = LocalDate.now()
        val next = upcoming(entries(prefs), System.currentTimeMillis(), today)
        when {
            size.width >= ClassesWidget.WIDE.width && size.height >= ClassesWidget.LARGE.height ->
                Large(context, next, today)
            size.width >= ClassesWidget.WIDE.width -> Wide(context, next, today)
            else -> Small(context, next, today)
        }
        Spacer(GlanceModifier.defaultWeight())
        Footer(context, prefs, classes?.getLong("at"))
    }
}

private fun startText(context: Context, entry: Entry): String =
    if (entry.allDay) context.getString(R.string.widget_all_day) else clock(entry.from)

@Composable
private fun Empty(context: Context) {
    Spacer(GlanceModifier.height(8.dp))
    Text(context.getString(R.string.widget_no_schedule), style = Type.meta())
}

/** 2×2：接下来的一项。 */
@Composable
private fun ColumnScope.Small(context: Context, next: Pair<LocalDate, List<Entry>>?, today: LocalDate) {
    val label = when {
        next == null || next.first == today -> context.getString(R.string.widget_next)
        else -> dayName(context, next.first, today)
    }
    Text(label, style = Type.label(), maxLines = 1)
    if (next == null) return Empty(context)
    val entry = next.second.first()
    Spacer(GlanceModifier.height(6.dp))
    Text(startText(context, entry), style = Type.figure(34.sp, Palette.textPrimary), maxLines = 1)
    Text(entry.title, style = Type.title(), maxLines = 1)
    if (entry.place.isNotEmpty()) Text(entry.place, style = Type.meta(), maxLines = 1)
}

/** 4×2：那一天剩下的，至多三项并排。 */
@Composable
private fun ColumnScope.Wide(context: Context, next: Pair<LocalDate, List<Entry>>?, today: LocalDate) {
    Row(modifier = GlanceModifier.fillMaxWidth()) {
        Text(
            if (next == null) context.getString(R.string.widget_today) else dayName(context, next.first, today),
            style = Type.label(),
            maxLines = 1,
            modifier = GlanceModifier.defaultWeight(),
        )
        if (next != null) {
            Text(
                context.resources.getQuantityString(R.plurals.widget_schedule_left, next.second.size, next.second.size),
                style = Type.label(),
                maxLines = 1,
            )
        }
    }
    if (next == null) return Empty(context)
    Spacer(GlanceModifier.height(8.dp))
    Row(modifier = GlanceModifier.fillMaxWidth()) {
        next.second.take(3).forEachIndexed { i, entry ->
            if (i > 0) Spacer(GlanceModifier.width(8.dp))
            Block(entry, time = startText(context, entry), modifier = GlanceModifier.defaultWeight())
        }
    }
}

/** 4×4：那一天的日期，与剩下的每一项（至多四项）。 */
@Composable
private fun ColumnScope.Large(context: Context, next: Pair<LocalDate, List<Entry>>?, today: LocalDate) {
    val day = next?.first ?: today
    Text(
        day.format(DateTimeFormatter.ofPattern(context.getString(R.string.widget_long_date), context.locale())),
        style = Type.label(),
        maxLines = 1,
    )
    if (next == null) return Empty(context)
    Spacer(GlanceModifier.height(10.dp))
    next.second.take(4).forEachIndexed { i, entry ->
        if (i > 0) Spacer(GlanceModifier.height(8.dp))
        Block(entry, time = if (entry.allDay || !entry.endKnown) startText(context, entry) else "${clock(entry.from)}–${clock(entry.to)}", modifier = GlanceModifier.fillMaxWidth())
    }
}

/** 一项：时刻、名字、地点。 */
@Composable
private fun Block(entry: Entry, time: String, modifier: GlanceModifier) {
    Column(modifier = modifier.background(entry.surface).cornerRadius(14.dp).padding(horizontal = 11.dp, vertical = 9.dp)) {
        Text(time, style = Type.figure(14.sp, entry.text), maxLines = 1)
        Text(entry.title, style = Type.title(entry.text).copy(fontSize = 14.sp), maxLines = 1)
        if (entry.place.isNotEmpty()) Text(entry.place, style = Type.small(entry.text), maxLines = 1)
    }
}

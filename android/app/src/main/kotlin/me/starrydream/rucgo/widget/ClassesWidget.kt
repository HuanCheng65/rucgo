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
import es.antonborri.home_widget.HomeWidgetGlanceState
import es.antonborri.home_widget.HomeWidgetGlanceStateDefinition
import es.antonborri.home_widget.HomeWidgetGlanceWidgetReceiver
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import me.starrydream.rucgo.R
import org.json.JSONObject

/**
 * 课程：下一节课（2×2）、那一天剩下的几节（4×2）、当天的全部（4×4）。
 *
 * 「下一节」由此刻从快照里挑：快照是今天到下周日的全部课，带绝对时刻；每节课的
 * 上下课时刻由 Dart 那边排的闹钟叫这里重画。今天没有剩下的课，就显示往后最近有课
 * 的那一天。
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

private class Lesson(val from: Long, val to: Long, val title: String, val place: String, val tint: JSONObject)

/** 要显示的那一天与它剩下的课。今天没有剩下的就是往后最近有课的那天；都没有为 null。 */
private fun upcoming(snapshot: JSONObject, now: Long): Pair<LocalDate, List<Lesson>>? {
    val days = snapshot.getJSONArray("days")
    for (i in 0 until days.length()) {
        val day = days.getJSONObject(i)
        val events = day.getJSONArray("events")
        val left = (0 until events.length()).map { events.getJSONObject(it) }
            .filter { it.getLong("to") > now }
            .map { Lesson(it.getLong("from"), it.getLong("to"), it.getString("title"), it.getString("place"), it.getJSONObject("tint")) }
            .sortedBy { it.from }
        if (left.isNotEmpty()) return Pair(instant(day.getLong("day")).toLocalDate(), left)
    }
    return null
}

@Composable
private fun Content(context: Context, prefs: SharedPreferences) {
    val snapshot = prefs.json(Keys.CLASSES)
    val size = LocalSize.current
    Column(
        modifier = panel().appWidgetBackground().fillMaxSize().padding(horizontal = 16.dp, vertical = 14.dp)
            .clickable(openApp(context, "timetable")),
    ) {
        if (snapshot == null) {
            Placeholder(context.getString(R.string.widget_open_app))
            return@Column
        }
        val today = LocalDate.now()
        val next = upcoming(snapshot, System.currentTimeMillis())
        when {
            size.width >= ClassesWidget.WIDE.width && size.height >= ClassesWidget.LARGE.height ->
                Large(context, next, today)
            size.width >= ClassesWidget.WIDE.width -> Wide(context, next, today)
            else -> Small(context, next, today)
        }
        Spacer(GlanceModifier.defaultWeight())
        Footer(context, prefs, snapshot.getLong("at"))
    }
}

@Composable
private fun Empty(context: Context) {
    Spacer(GlanceModifier.height(8.dp))
    Text(context.getString(R.string.widget_no_classes), style = Type.meta())
}

/** 2×2：下一节。 */
@Composable
private fun ColumnScope.Small(context: Context, next: Pair<LocalDate, List<Lesson>>?, today: LocalDate) {
    val label = when {
        next == null || next.first == today -> context.getString(R.string.widget_next_class)
        else -> dayName(context, next.first, today)
    }
    Text(label, style = Type.label(), maxLines = 1)
    if (next == null) return Empty(context)
    val lesson = next.second.first()
    Spacer(GlanceModifier.height(6.dp))
    Text(clock(lesson.from), style = Type.figure(34.sp, Palette.textPrimary), maxLines = 1)
    Text(lesson.title, style = Type.title(), maxLines = 1)
    if (lesson.place.isNotEmpty()) Text(lesson.place, style = Type.meta(), maxLines = 1)
}

/** 4×2：那一天剩下的，至多三节并排。 */
@Composable
private fun ColumnScope.Wide(context: Context, next: Pair<LocalDate, List<Lesson>>?, today: LocalDate) {
    Row(modifier = GlanceModifier.fillMaxWidth()) {
        Text(
            if (next == null) context.getString(R.string.widget_today) else dayName(context, next.first, today),
            style = Type.label(),
            maxLines = 1,
            modifier = GlanceModifier.defaultWeight(),
        )
        if (next != null) {
            Text(
                context.resources.getQuantityString(R.plurals.widget_classes_left, next.second.size, next.second.size),
                style = Type.label(),
                maxLines = 1,
            )
        }
    }
    if (next == null) return Empty(context)
    Spacer(GlanceModifier.height(8.dp))
    Row(modifier = GlanceModifier.fillMaxWidth()) {
        next.second.take(3).forEachIndexed { i, lesson ->
            if (i > 0) Spacer(GlanceModifier.width(8.dp))
            Block(lesson, time = clock(lesson.from), modifier = GlanceModifier.defaultWeight())
        }
    }
}

/** 4×4：那一天的日期，与剩下的每一节（至多四节）。 */
@Composable
private fun ColumnScope.Large(context: Context, next: Pair<LocalDate, List<Lesson>>?, today: LocalDate) {
    val day = next?.first ?: today
    Text(
        day.format(DateTimeFormatter.ofPattern(context.getString(R.string.widget_long_date), context.locale())),
        style = Type.label(),
        maxLines = 1,
    )
    if (next == null) return Empty(context)
    Spacer(GlanceModifier.height(10.dp))
    next.second.take(4).forEachIndexed { i, lesson ->
        if (i > 0) Spacer(GlanceModifier.height(8.dp))
        Block(lesson, time = "${clock(lesson.from)}–${clock(lesson.to)}", modifier = GlanceModifier.fillMaxWidth())
    }
}

/** 一节课：整块课程色，时刻、课程名、地点。 */
@Composable
private fun Block(lesson: Lesson, time: String, modifier: GlanceModifier) {
    val (surface, text) = courseColors(lesson.tint)
    Column(modifier = modifier.background(surface).cornerRadius(14.dp).padding(horizontal = 11.dp, vertical = 9.dp)) {
        Text(time, style = Type.figure(14.sp, text), maxLines = 1)
        Text(lesson.title, style = Type.title(text).copy(fontSize = 14.sp), maxLines = 1)
        if (lesson.place.isNotEmpty()) Text(lesson.place, style = Type.small(text), maxLines = 1)
    }
}

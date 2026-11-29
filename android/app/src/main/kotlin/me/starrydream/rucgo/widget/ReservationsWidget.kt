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
import androidx.glance.appwidget.provideContent
import androidx.glance.currentState
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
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
import me.starrydream.rucgo.R
import org.json.JSONObject

/**
 * 预约：最近的一项（4×1），最近的几项（4×2）。
 *
 * 只写开始时刻与哪一天（「今天」「明天」「周三」），不写「30 分钟后」：小组件不能每分钟
 * 重画，相对时间很快就是错的。
 */
class ReservationsWidget : GlanceAppWidget() {
    override val stateDefinition = HomeWidgetGlanceStateDefinition()

    override val sizeMode = SizeMode.Responsive(setOf(STRIP, WIDE))

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        provideContent {
            val prefs = currentState<HomeWidgetGlanceState>().preferences
            Content(localized(LocalContext.current, prefs), prefs)
        }
    }

    companion object {
        val STRIP = DpSize(250.dp, 40.dp)
        val WIDE = DpSize(250.dp, 110.dp)
    }
}

class ReservationsWidgetReceiver : HomeWidgetGlanceWidgetReceiver<ReservationsWidget>() {
    override val glanceAppWidget = ReservationsWidget()
}

private class Booking(val from: Long, val name: String)

private fun upcoming(snapshot: JSONObject, now: Long): List<Booking> {
    val items = snapshot.getJSONArray("items")
    return (0 until items.length()).map { items.getJSONObject(it) }
        .filter { it.getLong("to") > now }
        .map { Booking(it.getLong("from"), it.getString("name")) }
}

@Composable
private fun Content(context: Context, prefs: SharedPreferences) {
    val snapshot = prefs.json(Keys.RESERVATIONS)
    val strip = LocalSize.current.height < ReservationsWidget.WIDE.height
    val today = LocalDate.now()
    val items = snapshot?.let { upcoming(it, System.currentTimeMillis()) }
    val modifier = panel().appWidgetBackground().fillMaxSize().clickable(openApp(context, "reservations"))

    if (strip) {
        Row(modifier = modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            when {
                snapshot == null -> Text(context.getString(R.string.widget_open_app), style = Type.meta(), maxLines = 1)
                items!!.isEmpty() -> Text(context.getString(R.string.widget_no_reservations), style = Type.meta(), maxLines = 1)
                else -> {
                    val next = items.first()
                    Text(clock(next.from), style = Type.figure(15.sp, Palette.textPrimary), maxLines = 1)
                    Spacer(GlanceModifier.width(10.dp))
                    Text(next.name, style = Type.title(), maxLines = 1, modifier = GlanceModifier.defaultWeight())
                    Spacer(GlanceModifier.width(10.dp))
                    Text(footerText(context, prefs, snapshot.getLong("at"))
                        ?: dayName(context, instant(next.from).toLocalDate(), today),
                        style = Type.small(), maxLines = 1)
                }
            }
        }
        return
    }

    Column(modifier = modifier.padding(horizontal = 16.dp, vertical = 14.dp)) {
        Row(modifier = GlanceModifier.fillMaxWidth()) {
            Text(context.getString(R.string.widget_reservations_label), style = Type.label(), maxLines = 1,
                modifier = GlanceModifier.defaultWeight())
            if (!items.isNullOrEmpty()) {
                Text(context.resources.getQuantityString(R.plurals.widget_items, items.size, items.size),
                    style = Type.label(), maxLines = 1)
            }
        }
        Spacer(GlanceModifier.height(8.dp))
        when {
            snapshot == null -> Placeholder(context.getString(R.string.widget_open_app))
            items!!.isEmpty() -> Text(context.getString(R.string.widget_no_reservations), style = Type.meta())
            else -> items.take(3).forEachIndexed { i, b ->
                if (i > 0) Spacer(GlanceModifier.height(8.dp))
                Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(clock(b.from), style = Type.figure(14.sp, Palette.textPrimary), maxLines = 1,
                        modifier = GlanceModifier.width(48.dp))
                    Text(b.name, style = Type.title().copy(fontSize = 14.sp), maxLines = 1,
                        modifier = GlanceModifier.defaultWeight())
                    Text(dayName(context, instant(b.from).toLocalDate(), today), style = Type.small(), maxLines = 1)
                }
            }
        }
        Spacer(GlanceModifier.defaultWeight())
        if (snapshot != null) Footer(context, prefs, snapshot.getLong("at"))
    }
}

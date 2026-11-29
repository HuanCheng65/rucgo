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
import androidx.glance.unit.ColorProvider
import androidx.glance.currentState
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.padding
import androidx.glance.layout.width
import androidx.glance.text.Text
import es.antonborri.home_widget.HomeWidgetGlanceState
import es.antonborri.home_widget.HomeWidgetGlanceStateDefinition
import es.antonborri.home_widget.HomeWidgetGlanceWidgetReceiver
import me.starrydream.rucgo.R
import org.json.JSONObject

/**
 * 校园卡：余额（2×1、2×2），余额与宿舍电量并排（4×2）。
 *
 * 余额用一卡通的整块红（每屏至多一块，桌面上同样）；电量用电量色。低于提醒阈值时
 * 在数字下写出阈值，与「今天」页的磁贴一致。
 */
class CardWidget : GlanceAppWidget() {
    override val stateDefinition = HomeWidgetGlanceStateDefinition()

    override val sizeMode = SizeMode.Responsive(setOf(STRIP, SQUARE, WIDE))

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        provideContent {
            val prefs = currentState<HomeWidgetGlanceState>().preferences
            Content(localized(LocalContext.current, prefs), prefs)
        }
    }

    companion object {
        val STRIP = DpSize(110.dp, 40.dp)
        val SQUARE = DpSize(110.dp, 110.dp)
        val WIDE = DpSize(250.dp, 110.dp)
    }
}

class CardWidgetReceiver : HomeWidgetGlanceWidgetReceiver<CardWidget>() {
    override val glanceAppWidget = CardWidget()
}

@Composable
private fun Content(context: Context, prefs: SharedPreferences) {
    val size = LocalSize.current
    val card = prefs.json(Keys.CARD)
    when {
        size.width >= CardWidget.WIDE.width -> Row(modifier = GlanceModifier.fillMaxSize().appWidgetBackground()) {
            Balance(context, prefs, card, strip = false, modifier = GlanceModifier.defaultWeight().fillMaxHeight())
            Spacer(GlanceModifier.width(8.dp))
            Power(context, prefs, prefs.json(Keys.POWER), modifier = GlanceModifier.defaultWeight().fillMaxHeight())
        }
        else -> Balance(
            context, prefs, card,
            strip = size.height < CardWidget.SQUARE.height,
            modifier = GlanceModifier.fillMaxSize().appWidgetBackground(),
        )
    }
}

/** 「低于 ¥20」：低于阈值时才写。 */
private fun below(context: Context, value: Double, below: Double?, format: (Double) -> String): String? =
    if (below != null && value < below) context.getString(R.string.widget_below, format(below)) else null

@Composable
private fun Balance(context: Context, prefs: SharedPreferences, card: JSONObject?, strip: Boolean, modifier: GlanceModifier) {
    val m = modifier.then(panel(Palette.cardSurface)).clickable(openApp(context, "card"))
    if (card == null) {
        Box(modifier = m.padding(14.dp)) {
            Text(context.getString(R.string.widget_open_app), style = Type.meta(Palette.onCardSecondary), maxLines = 3)
        }
        return
    }
    val cents = card.getLong("balance")
    val threshold = if (card.isNull("below")) null else card.getLong("below")
    val alert = below(context, cents.toDouble(), threshold?.toDouble()) { yuan(it.toLong()) }
    if (strip) {
        Row(modifier = m.padding(start = 16.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(yuan(cents), style = Type.figure(22.sp, Palette.onCardSurface), maxLines = 1,
                modifier = GlanceModifier.defaultWeight())
            val side = footerText(context, prefs, card.getLong("at")) ?: alert
            if (side != null) Text(side, style = Type.small(Palette.onCardSecondary), maxLines = 1)
        }
        return
    }
    Column(modifier = m.padding(horizontal = 16.dp, vertical = 14.dp)) {
        Text(context.getString(R.string.widget_card_label), style = Type.label(Palette.onCardSecondary), maxLines = 1)
        Spacer(GlanceModifier.defaultWeight())
        Text(yuan(cents), style = Type.figure(34.sp, Palette.onCardSurface), maxLines = 1)
        if (alert != null) Text(alert, style = Type.meta(Palette.onCardSecondary), maxLines = 1)
        Footer(context, prefs, card.getLong("at"), onDark = true)
    }
}

@Composable
private fun Power(context: Context, prefs: SharedPreferences, power: JSONObject?, modifier: GlanceModifier) {
    val on: ColorProvider = Palette.onElectricity
    Column(
        modifier = modifier.then(panel(Palette.electricity)).padding(horizontal = 16.dp, vertical = 14.dp)
            .clickable(openApp(context, "electricity")),
    ) {
        Text(context.getString(R.string.widget_power_label), style = Type.label(on), maxLines = 1)
        Spacer(GlanceModifier.defaultWeight())
        when {
            power == null -> Text(context.getString(R.string.widget_open_app), style = Type.meta(on), maxLines = 2)
            !power.getBoolean("bound") -> Text(context.getString(R.string.widget_no_dorm), style = Type.meta(on), maxLines = 2)
            else -> {
                val value = power.getDouble("kwh")
                val threshold = if (power.isNull("below")) null else power.getDouble("below")
                Row(verticalAlignment = Alignment.Bottom) {
                    Text(kwh(value), style = Type.figure(34.sp, on), maxLines = 1)
                    Text(" kWh", style = Type.title(on), maxLines = 1)
                }
                below(context, value, threshold) { kwh(it) + " kWh" }?.let { Text(it, style = Type.meta(on), maxLines = 1) }
            }
        }
        if (power != null) Footer(context, prefs, power.getLong("at"))
    }
}

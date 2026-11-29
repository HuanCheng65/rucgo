package me.starrydream.rucgo.widget

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.Image
import androidx.glance.ImageProvider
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
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.text.Text
import es.antonborri.home_widget.HomeWidgetGlanceState
import es.antonborri.home_widget.HomeWidgetGlanceStateDefinition
import es.antonborri.home_widget.HomeWidgetGlanceWidgetReceiver
import me.starrydream.rucgo.R

/**
 * 快捷：付款码（1×1），加扫一扫（2×1），再加用水码、缴电费（2×2）。
 *
 * 不带数据，不受登录状态影响。点开走 App 里同样的入口，付款码、扫一扫的验证开关照常
 * 生效。
 */
class QuickWidget : GlanceAppWidget() {
    override val stateDefinition = HomeWidgetGlanceStateDefinition()

    override val sizeMode = SizeMode.Responsive(setOf(ONE, TWO, FOUR))

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        provideContent {
            val prefs = currentState<HomeWidgetGlanceState>().preferences
            Content(localized(LocalContext.current, prefs))
        }
    }

    companion object {
        val ONE = DpSize(50.dp, 50.dp)
        val TWO = DpSize(110.dp, 50.dp)
        val FOUR = DpSize(110.dp, 110.dp)
    }
}

class QuickWidgetReceiver : HomeWidgetGlanceWidgetReceiver<QuickWidget>() {
    override val glanceAppWidget = QuickWidget()
}

private class Shortcut(val icon: Int, val label: Int, val target: String)

private val payCode = Shortcut(R.drawable.widget_pay_code, R.string.widget_pay_code, "payCode")
private val scan = Shortcut(R.drawable.widget_scan, R.string.widget_scan, "scan")
private val water = Shortcut(R.drawable.widget_water, R.string.widget_water_code, "waterCode")
private val power = Shortcut(R.drawable.widget_power, R.string.widget_pay_power, "electricity")

@Composable
private fun Content(context: Context) {
    val size = LocalSize.current
    val modifier = GlanceModifier.fillMaxSize().appWidgetBackground()
    when {
        size.height >= QuickWidget.FOUR.height && size.width >= QuickWidget.FOUR.width ->
            Column(modifier = modifier) {
                Row(modifier = GlanceModifier.fillMaxWidth().defaultWeight()) {
                    Tile(context, payCode, GlanceModifier.defaultWeight().fillMaxHeight())
                    Spacer(GlanceModifier.width(8.dp))
                    Tile(context, scan, GlanceModifier.defaultWeight().fillMaxHeight())
                }
                Spacer(GlanceModifier.height(8.dp))
                Row(modifier = GlanceModifier.fillMaxWidth().defaultWeight()) {
                    Tile(context, water, GlanceModifier.defaultWeight().fillMaxHeight())
                    Spacer(GlanceModifier.width(8.dp))
                    Tile(context, power, GlanceModifier.defaultWeight().fillMaxHeight())
                }
            }
        size.width >= QuickWidget.TWO.width -> Row(modifier = modifier) {
            Tile(context, payCode, GlanceModifier.defaultWeight().fillMaxHeight())
            Spacer(GlanceModifier.width(8.dp))
            Tile(context, scan, GlanceModifier.defaultWeight().fillMaxHeight())
        }
        else -> Tile(context, payCode, modifier)
    }
}

/** 一格：图标在上、名字在下，整格可点。格子太矮放不下名字时只留图标。 */
@Composable
private fun Tile(context: Context, shortcut: Shortcut, modifier: GlanceModifier) {
    Column(
        modifier = modifier.then(panel()).clickable(openApp(context, shortcut.target)),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Image(
            provider = ImageProvider(shortcut.icon),
            contentDescription = if (LocalSize.current.height < 70.dp) context.getString(shortcut.label) else null,
            colorFilter = ColorFilter.tint(Palette.textPrimary),
            modifier = GlanceModifier.size(26.dp),
        )
        if (LocalSize.current.height >= 70.dp) {
            Spacer(GlanceModifier.height(6.dp))
            Text(context.getString(shortcut.label), style = Type.title().copy(fontSize = 13.sp), maxLines = 1)
        }
    }
}

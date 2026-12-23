package me.starrydream.rucgo.widget

import android.content.Context
import android.content.SharedPreferences
import android.content.res.Configuration
import android.net.Uri
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceModifier
import androidx.glance.action.Action
import androidx.glance.appwidget.cornerRadius
import androidx.glance.background
import androidx.glance.color.ColorProvider as DayNight
import androidx.glance.unit.ColorProvider
import androidx.glance.layout.Box
import androidx.glance.layout.padding
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import es.antonborri.home_widget.actionStartActivity
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import me.starrydream.rucgo.MainActivity
import me.starrydream.rucgo.R
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import kotlin.math.abs

/*
 * 四种小组件共用的东西：读快照、颜色、文字样式、点开 App。
 *
 * 快照由 Dart 那边写（lib/widgets/widget_snapshot.dart 的 SnapshotKeys），键名两边
 * 要一致。这里只读、只画，不联网。
 */

/** 与 lib/widgets/widget_snapshot.dart 的 SnapshotKeys 一致。 */
object Keys {
    const val CLASSES = "snapshot.classes"
    const val EVENTS = "snapshot.events"
    const val EXAMS = "snapshot.exams"
    const val CARD = "snapshot.card"
    const val POWER = "snapshot.power"
    const val RESERVATIONS = "snapshot.reservations"
    const val SIGN_IN = "snapshot.signIn"
    const val LOCALE = "snapshot.locale"
}

fun SharedPreferences.json(key: String): JSONObject? {
    val raw = getString(key, null) ?: return null
    return try {
        JSONObject(raw)
    } catch (_: JSONException) {
        null
    }
}

/** 按 App 里选的语言取字符串；跟随系统时就是系统语言。 */
fun localized(context: Context, prefs: SharedPreferences): Context {
    val code = prefs.getString(Keys.LOCALE, null) ?: return context
    val config = Configuration(context.resources.configuration)
    config.setLocale(Locale.forLanguageTag(code))
    return context.createConfigurationContext(config)
}

fun Context.locale(): Locale = resources.configuration.locales[0]

/**
 * 颜色：lib/design/tokens.dart 里 RucColors 的浅色、深色两套，抄的是用到的几个槽位。
 * Glance 按系统的深浅色取，跟不了 App 里单独选的主题。
 */
object Palette {
    private fun pair(day: Long, night: Long) = DayNight(day = Color(day), night = Color(night))

    val surface = pair(0xFFFFFFFF, 0xFF1F1D1C)
    val surfaceMuted = pair(0xFFEEECE8, 0xFF2A2726)
    val textPrimary = pair(0xFF161413, 0xFFF2EFEC)
    val textSecondary = pair(0xFF6F6862, 0xFFA9A098)
    val brand = pair(0xFF8C1D24, 0xFFE0808A)
    val cardSurface = pair(0xFF8C1D24, 0xFF7A1A20)
    val onCardSurface = pair(0xFFFFFFFF, 0xFFFFFFFF)
    val onCardSecondary = pair(0xC7FFFFFF, 0xC7FFFFFF)
    val electricity = pair(0xFFF2DFC2, 0xFF4A3A1F)
    val onElectricity = pair(0xFF3F2C08, 0xFFF2DFC2)

    /** 主按钮的那一对：黑底白字（深色主题下反过来）。 */
    val inverse = pair(0xFF161413, 0xFFF2EFEC)
    val onInverse = pair(0xFFFFFFFF, 0xFF141312)
}

/** 小组件外框的圆角，与磁贴的 Radii.card 相同。 */
val widgetRadius = 22.dp

fun panel(color: ColorProvider = Palette.surface): GlanceModifier =
    GlanceModifier.background(color).cornerRadius(widgetRadius)

object Type {
    /** 数字四档：与 RucTypography 的 figure* 对应，字体用系统的（小组件读不到 Manrope）。 */
    fun figure(size: TextUnit, color: ColorProvider) =
        TextStyle(fontSize = size, fontWeight = FontWeight.Bold, color = color)

    fun label(color: ColorProvider = Palette.textSecondary) =
        TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Medium, color = color)

    fun title(color: ColorProvider = Palette.textPrimary) =
        TextStyle(fontSize = 15.sp, fontWeight = FontWeight.Medium, color = color)

    fun meta(color: ColorProvider = Palette.textSecondary) =
        TextStyle(fontSize = 13.sp, color = color)

    fun small(color: ColorProvider = Palette.textSecondary) =
        TextStyle(fontSize = 12.sp, color = color)
}

/**
 * 点开小组件：启动 App，去 [target] 那一页。[target] 是 ReminderTarget.encode() 的样子
 * （JSON 数组），由 lib/widgets/widget_snapshot.dart 的 widgetTarget 解开。
 */
fun openApp(context: Context, vararg target: Any): Action {
    val to = JSONArray(target.toList()).toString()
    val uri = Uri.Builder().scheme("rucgo").authority("open").appendQueryParameter("to", to).build()
    return actionStartActivity<MainActivity>(context, uri)
}

fun instant(ms: Long): LocalDateTime =
    LocalDateTime.ofInstant(Instant.ofEpochMilli(ms), ZoneId.systemDefault())

fun clock(ms: Long): String = instant(ms).format(DateTimeFormatter.ofPattern("HH:mm"))

/** 「今天」「明天」，再往后是「周三」。 */
fun dayName(context: Context, day: LocalDate, today: LocalDate): String = when (day) {
    today -> context.getString(R.string.widget_today)
    today.plusDays(1) -> context.getString(R.string.widget_tomorrow)
    else -> day.format(DateTimeFormatter.ofPattern("EEE", context.locale()))
}

/** 「¥12.40」；兼容负余额并固定 ASCII 数字格式。 */
fun yuan(cents: Long): String {
    val sign = if (cents < 0) "-" else ""
    val v = abs(cents)
    return "%s¥%d.%02d".format(Locale.US, sign, v / 100, v % 100)
}

/** 「7.5」：与 App 里的 NumberFormat('0.#') 一致。 */
fun kwh(value: Double): String {
    val rounded = Math.round(value * 10) / 10.0
    return if (rounded == Math.floor(rounded)) "%d".format(Locale.US, rounded.toLong()) else "%.1f".format(Locale.US, rounded)
}

/** 数据多久没更新就写出「更新于」：后台两小时取一次，再宽限一个小时。 */
const val STALE_AFTER_MS = 3 * 60 * 60 * 1000L

/**
 * 外框底部的那一行：登录失效时一个「需要登录」，数据旧了写「更新于 07:40」。都没有时为
 * null，不占位置。
 */
@Composable
fun Footer(context: Context, prefs: SharedPreferences, at: Long?, onDark: Boolean = false) {
    val text = footerText(context, prefs, at) ?: return
    val signIn = prefs.json(Keys.SIGN_IN) != null
    if (signIn) {
        Box(
            modifier = GlanceModifier
                .background(if (onDark) Palette.onCardSurface else Palette.inverse)
                .cornerRadius(999.dp)
                .padding(horizontal = 10.dp, vertical = 3.dp),
        ) {
            Text(
                text,
                style = TextStyle(
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = if (onDark) Palette.cardSurface else Palette.onInverse,
                ),
                maxLines = 1,
            )
        }
    } else {
        Text(text, style = Type.small(if (onDark) Palette.onCardSecondary else Palette.textSecondary), maxLines = 1)
    }
}

fun footerText(context: Context, prefs: SharedPreferences, at: Long?): String? {
    if (prefs.json(Keys.SIGN_IN) != null) return context.getString(R.string.widget_sign_in)
    if (at == null || System.currentTimeMillis() - at < STALE_AFTER_MS) return null
    val day = instant(at).toLocalDate()
    val today = LocalDate.now()
    val time = clock(at)
    val whenText = when (day) {
        today -> time
        today.minusDays(1) -> "${context.getString(R.string.widget_yesterday)} $time"
        else -> "${day.format(DateTimeFormatter.ofPattern(context.getString(R.string.widget_short_date), context.locale()))} $time"
    }
    return context.getString(R.string.widget_updated_at, whenText)
}

/** 还没有任何数据时，整块只写一句下一步。 */
@Composable
fun Placeholder(text: String) {
    Text(text, style = Type.meta(), maxLines = 3)
}

/** 课程色块的底色与字色，快照里给的是两套主题的 ARGB。 */
fun courseColors(tint: JSONObject): Pair<ColorProvider, ColorProvider> = Pair(
    DayNight(day = Color(tint.getLong("light").toInt()), night = Color(tint.getLong("dark").toInt())),
    DayNight(day = Color(tint.getLong("onLight").toInt()), night = Color(tint.getLong("onDark").toInt())),
)

package com.dexterous.flutterlocalnotifications;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParseException;
import com.google.gson.JsonParser;

import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;

/**
 * RUCGo 本地补丁：定时通知过没过期。
 *
 * <p>课已经开始了，「10 分钟后上课」就不该再弹。截止时刻由 Dart 侧写在 payload 里：
 * {@code {"target":[...],"until":毫秒}}，见 lib/reminders/reminder_plan.dart。没有截止时刻的
 * （余额、成绩、自动任务）晚了也照样弹。
 */
final class ReminderExpiry {
  private ReminderExpiry() {}

  /** 加截止时刻之前排好的提醒，payload 只有去向。这几种去向的是按时刻的提醒。 */
  private static final Set<String> LEGACY_TIMED =
      new HashSet<>(Arrays.asList("timetable", "reservations", "activity", "exams"));

  /** 旧提醒不知道几点作废，按「过了该响的时刻这么久」算。 */
  static final long LEGACY_GRACE_MILLIS = 5 * 60 * 1000;

  /**
   * @param scheduledAt 该响的时刻，不知道时为 null
   */
  static boolean isExpired(String payload, Long scheduledAt, long now) {
    if (payload == null) return false;
    JsonElement json;
    try {
      json = JsonParser.parseString(payload);
    } catch (JsonParseException e) {
      return false;
    }
    if (json.isJsonObject()) {
      JsonObject object = json.getAsJsonObject();
      return object.has("until") && now >= object.get("until").getAsLong();
    }
    if (!json.isJsonArray() || scheduledAt == null) return false;
    JsonArray target = json.getAsJsonArray();
    return target.size() > 0
        && LEGACY_TIMED.contains(target.get(0).getAsString())
        && now >= scheduledAt + LEGACY_GRACE_MILLIS;
  }
}

package com.getstag.app.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import androidx.core.content.ContextCompat
import com.getstag.app.MainActivity
import com.getstag.app.R

/**
 * Home-screen widget: Spending left + Tzedaka available, read from
 * the SharedPreferences cache the app writes via [writeCache].
 *
 * Plain RemoteViews on purpose — no Glance dependency for two
 * numbers. The widget never touches the network or the session: it
 * only re-reads the cache (on placement, hourly per
 * `stage_widget_info.xml`, and whenever the app calls
 * [requestUpdate]). Freshness therefore depends on the app calling
 * [writeCache] after every successful Home/Funds load — the same
 * figures Home shows, so widget/Home/Funds cannot disagree.
 *
 * INTEGRATION (app/UI side, one call after figures load):
 * ```
 * StageWidgetProvider.writeCache(
 *     context,
 *     spendingLeftCents = <Home spending-left cents>,
 *     tzedakaAvailableCents = <Tzedaka available cents>,
 * )
 * ```
 * Call [clearCache] on sign-out / account deletion so a signed-out
 * phone never keeps showing the last household's money.
 */
class StageWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val snapshot = readCache(context)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, buildViews(context, snapshot))
        }
    }

    private fun buildViews(context: Context, snapshot: WidgetSnapshot): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_stage)
        views.setTextViewText(R.id.widget_spending_amount, WidgetText.spendingAmount(snapshot))
        views.setTextViewText(R.id.widget_tzedaka_amount, WidgetText.tzedakaAmount(snapshot))
        views.setTextViewText(R.id.widget_hint, WidgetText.hint(snapshot))
        // Overspent (negative) spending reads red, matching the app;
        // a missing value keeps the normal ink colour.
        val spendingColor = if ((snapshot.spendingLeftCents ?: 0) < 0) {
            R.color.widget_negative
        } else {
            R.color.widget_amount
        }
        views.setTextColor(
            R.id.widget_spending_amount,
            ContextCompat.getColor(context, spendingColor),
        )
        val tzedakaColor = if ((snapshot.tzedakaAvailableCents ?: 0) < 0) {
            R.color.widget_negative
        } else {
            R.color.widget_amount
        }
        views.setTextColor(
            R.id.widget_tzedaka_amount,
            ContextCompat.getColor(context, tzedakaColor),
        )
        val openApp = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        views.setOnClickPendingIntent(R.id.widget_root, openApp)
        return views
    }

    companion object {
        // Own prefs file, separate from the encrypted session store
        // ("stage.session"): these are display figures only, no
        // tokens, and the widget process must read them without
        // unlocking anything.
        const val PREFS_NAME = "stage.widget"
        const val KEY_SPENDING_LEFT_CENTS = "spending_left_cents"
        const val KEY_TZEDAKA_AVAILABLE_CENTS = "tzedaka_available_cents"
        const val KEY_UPDATED_AT_MILLIS = "updated_at_millis"

        /**
         * Cache the figures Home is showing and repaint every placed
         * widget. Either figure may be null when that read failed —
         * the key is then removed so the widget shows "—" for it
         * instead of a stale or invented number.
         */
        fun writeCache(
            context: Context,
            spendingLeftCents: Int?,
            tzedakaAvailableCents: Int?,
            updatedAtMillis: Long = System.currentTimeMillis(),
        ) {
            val editor = prefs(context).edit()
            if (spendingLeftCents == null) {
                editor.remove(KEY_SPENDING_LEFT_CENTS)
            } else {
                editor.putInt(KEY_SPENDING_LEFT_CENTS, spendingLeftCents)
            }
            if (tzedakaAvailableCents == null) {
                editor.remove(KEY_TZEDAKA_AVAILABLE_CENTS)
            } else {
                editor.putInt(KEY_TZEDAKA_AVAILABLE_CENTS, tzedakaAvailableCents)
            }
            editor.putLong(KEY_UPDATED_AT_MILLIS, updatedAtMillis).apply()
            requestUpdate(context)
        }

        /** Sign-out / account deletion: forget the figures, repaint. */
        fun clearCache(context: Context) {
            prefs(context).edit().clear().apply()
            requestUpdate(context)
        }

        fun readCache(context: Context): WidgetSnapshot {
            val prefs = prefs(context)
            // contains() distinguishes "cached $0" from "never
            // cached" — getInt's default must never invent a zero.
            return WidgetSnapshot(
                spendingLeftCents = if (prefs.contains(KEY_SPENDING_LEFT_CENTS)) {
                    prefs.getInt(KEY_SPENDING_LEFT_CENTS, 0)
                } else {
                    null
                },
                tzedakaAvailableCents = if (prefs.contains(KEY_TZEDAKA_AVAILABLE_CENTS)) {
                    prefs.getInt(KEY_TZEDAKA_AVAILABLE_CENTS, 0)
                } else {
                    null
                },
                updatedAtMillis = prefs.getLong(KEY_UPDATED_AT_MILLIS, 0L),
            )
        }

        fun requestUpdate(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(
                ComponentName(context, StageWidgetProvider::class.java),
            )
            if (ids.isEmpty()) return
            val intent = Intent(context, StageWidgetProvider::class.java).apply {
                action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
            }
            context.sendBroadcast(intent)
        }

        private fun prefs(context: Context) =
            context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }
}

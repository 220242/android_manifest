package org.edge1.tools;

import android.content.ContentResolver;
import android.content.Context;
import android.content.res.Resources;
import android.provider.Settings;
import android.util.Log;

/**
 * What a TV box does out of the box and AOSP leaves to the maker, set once, on the first
 * boot. Everything here is an ordinary setting: Settings shows it and can change it, and
 * nothing the owner has set already is touched.
 *
 *   screensaver  Edge1 Home's clock, after 10 minutes without a key and no video playing
 *   sleep        after two more hours: HDMI goes off and the TV goes to standby
 *   power key    held: asks before it shuts the board down, which only the board's own
 *                button or the power supply turns on again (the default does not ask)
 *
 * The names are the keys of android.provider.Settings, several of them hidden there.
 */
final class Defaults {
    private static final String TAG = "Edge1Defaults";
    private static final int VERSION = 1;

    private static final String DREAM = "org.edge1.home/org.edge1.home.ClockDream";
    private static final int SCREEN_OFF_MS = 10 * 60_000;
    private static final int SLEEP_MS = 130 * 60_000;
    /** PhoneWindowManager.LONG_PRESS_POWER_SHUT_OFF: with the confirmation. */
    private static final int POWER_ASK = 2;

    private Defaults() {}

    private static String systemDream() {
        Resources sys = Resources.getSystem();
        int id = sys.getIdentifier("config_dreamsDefaultComponent", "string", "android");
        return id == 0 ? null : sys.getString(id);
    }

    static void applyOnce(Context context) {
        if (Prefs.get(context).getInt(Prefs.DEFAULTS, 0) >= VERSION) return;
        ContentResolver r = context.getContentResolver();
        try {
            // SettingsProvider starts it out as the framework's own default.
            String dream = Settings.Secure.getString(r, "screensaver_components");
            if (dream == null || dream.isEmpty() || dream.equals(systemDream())) {
                Settings.Secure.putString(r, "screensaver_components", DREAM);
                Settings.Secure.putString(r, "screensaver_default_component", DREAM);
                Settings.Secure.putInt(r, "screensaver_enabled", 1);
                Settings.Secure.putInt(r, "screensaver_activate_on_sleep", 1);
                // SettingsProvider's own value is there from the start, so there is no
                // telling it from a choice; with no screensaver chosen, it is not one.
                Settings.System.putInt(r, Settings.System.SCREEN_OFF_TIMEOUT, SCREEN_OFF_MS);
                Settings.Secure.putInt(r, "sleep_timeout", SLEEP_MS);
            }
            if (Settings.Global.getString(r, "power_button_long_press") == null) {
                Settings.Global.putInt(r, "power_button_long_press", POWER_ASK);
            }
        } catch (RuntimeException e) {
            Log.e(TAG, "defaults", e);
            return;
        }
        Prefs.get(context).edit().putInt(Prefs.DEFAULTS, VERSION).apply();
        Log.i(TAG, "defaults set, version " + VERSION);
    }
}

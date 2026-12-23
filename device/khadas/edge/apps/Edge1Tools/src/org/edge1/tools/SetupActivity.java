package org.edge1.tools;

import android.app.Activity;
import android.app.AlarmManager;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.SharedPreferences;
import android.hardware.input.InputManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.Log;
import android.view.KeyEvent;
import android.view.LayoutInflater;
import android.view.View;
import android.widget.Button;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import com.android.internal.app.LocalePicker;

import java.util.Date;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.TimeZone;

/**
 * The first-run setup: a remote, the language, the network, the time zone, the apps. One
 * screen, what the step is about on the left and its choices on the right. Shown after
 * the first boot, and after later ones until it is finished or skipped; BACK is one step
 * back. The step is kept, since changing the language makes the activity anew.
 *
 * TvProvision has already marked the box as set up by then (Settings.Secure), so HOME
 * works during it, and leaving it breaks nothing.
 */
public class SetupActivity extends Activity implements InputManager.InputDeviceListener {
    private static final String TAG = "Edge1Setup";

    private static final int REMOTE = 0;
    private static final int LANGUAGE = 1;
    private static final int NETWORK = 2;
    private static final int TIME = 3;
    private static final int APPS = 4;
    private static final int DONE = 5;
    private static final int STEPS = 6;

    private static final int[] TITLES = {R.string.setup_remote, R.string.setup_language,
            R.string.setup_network, R.string.setup_time, R.string.setup_apps, R.string.setup_done};
    private static final int[] TEXTS = {R.string.setup_remote_text, R.string.setup_language_text,
            R.string.setup_network_text, R.string.setup_time_text, R.string.setup_apps_text,
            R.string.setup_done_text};
    private static final int[] ICONS = {R.drawable.ic_tv, R.drawable.ic_language, R.drawable.ic_wifi,
            R.drawable.ic_clock, R.drawable.ic_apps, R.drawable.ic_check};

    private static final String[] LANGUAGES =
            {"ru-RU", "en-US", "uk-UA", "de-DE", "es-ES", "fr-FR", "pt-BR", "tr-TR", "zh-CN"};
    /** Russia's zones, west to east; anywhere else is in Settings' own list. */
    private static final String[] ZONES = {"Europe/Kaliningrad", "Europe/Moscow", "Europe/Samara",
            "Asia/Yekaterinburg", "Asia/Omsk", "Asia/Krasnoyarsk", "Asia/Irkutsk", "Asia/Yakutsk",
            "Asia/Vladivostok", "Asia/Magadan", "Asia/Kamchatka"};

    /** With no remote the pairing screen opens by itself: at first soon, then again. */
    private static final long PAIR_FIRST_MS = 4_000;
    private static final long PAIR_AGAIN_MS = 15_000;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private int step;
    private boolean paired;
    private LinearLayout choices;
    private TextView state;
    private Button next;

    private List<Preinstaller.Offer> offers;
    private final Set<String> wanted = new HashSet<>();

    private final Runnable pair = () -> {
        paired = true;
        RemotePairing.open(this);
    };

    private final ConnectivityManager.NetworkCallback connection =
            new ConnectivityManager.NetworkCallback() {
        @Override
        public void onCapabilitiesChanged(Network n, NetworkCapabilities caps) {
            showNetwork(caps);
        }

        @Override
        public void onLost(Network n) {
            showNetwork(null);
        }
    };

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        // An installer card's boot is not for setting up; the next one is.
        if (InstallActivity.pending()) {
            finish();
            return;
        }
        setContentView(R.layout.activity_setup);
        choices = findViewById(R.id.choices);
        state = findViewById(R.id.state);
        next = findViewById(R.id.next);
        next.setOnClickListener(v -> next());
        findViewById(R.id.skip).setOnClickListener(v -> finishSetup());

        getSystemService(InputManager.class).registerInputDeviceListener(this, handler);
        getSystemService(ConnectivityManager.class)
                .registerDefaultNetworkCallback(connection, handler);
        new Thread(() -> {
            List<Preinstaller.Offer> found = Preinstaller.offers(getApplicationContext());
            handler.post(() -> {
                offers = found;
                if (step == APPS && !isDestroyed()) show(APPS);
            });
        }, "edge1-offers").start();

        show(Prefs.get(this).getInt(Prefs.SETUP_STEP, REMOTE));
    }

    @Override
    protected void onResume() {
        super.onResume();
        // Back from Settings or from pairing.
        if (step == REMOTE) show(REMOTE); else if (step == TIME) show(TIME);
    }

    @Override
    protected void onPause() {
        handler.removeCallbacks(pair);
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        if (choices == null) return;
        getSystemService(InputManager.class).unregisterInputDeviceListener(this);
        getSystemService(ConnectivityManager.class).unregisterNetworkCallback(connection);
    }

    // --- the steps ---

    private void next() {
        if (step == APPS) installWanted();
        if (step == DONE) {
            finishSetup();
        } else {
            show(step + 1);
        }
    }

    @Override
    public void onBackPressed() {
        // Not back to a remote there already is.
        if (step > LANGUAGE) show(step - 1);
    }

    private void show(int s) {
        handler.removeCallbacks(pair);
        if (s == REMOTE && RemotePairing.externalInput(this) != null) s = LANGUAGE;
        step = Math.max(0, Math.min(s, STEPS - 1));
        Prefs.get(this).edit().putInt(Prefs.SETUP_STEP, step).apply();

        ((ImageView) findViewById(R.id.icon)).setImageResource(ICONS[step]);
        ((TextView) findViewById(R.id.title)).setText(TITLES[step]);
        ((TextView) findViewById(R.id.text)).setText(TEXTS[step]);
        ((TextView) findViewById(R.id.count)).setText(
                getString(R.string.setup_count, step + 1, STEPS));
        findViewById(R.id.skip).setVisibility(step == DONE ? View.GONE : View.VISIBLE);
        next.setText(step == DONE ? R.string.setup_finish : R.string.setup_next);
        next.setEnabled(true);
        state.setVisibility(View.GONE);
        choices.removeAllViews();
        ((ScrollView) findViewById(R.id.scroll)).scrollTo(0, 0);

        View focus = next;
        switch (step) {
            case REMOTE:
                row(getString(R.string.setup_remote_search),
                        getString(R.string.setup_remote_search_text), pair);
                handler.postDelayed(pair, paired ? PAIR_AGAIN_MS : PAIR_FIRST_MS);
                break;
            case LANGUAGE:
                focus = languages();
                break;
            case NETWORK:
                row(getString(R.string.setup_wifi), getString(R.string.setup_wifi_text),
                        () -> open(new Intent(Settings.ACTION_WIFI_SETTINGS)));
                ConnectivityManager cm = getSystemService(ConnectivityManager.class);
                NetworkCapabilities caps = cm.getNetworkCapabilities(cm.getActiveNetwork());
                showNetwork(caps);
                if (caps == null) focus = choices.getChildAt(0);
                break;
            case TIME:
                focus = zones();
                break;
            case APPS:
                apps();
                break;
            default:
                break;
        }
        focus.requestFocus();
    }

    private View row(CharSequence title, CharSequence text, Runnable action) {
        View row = getLayoutInflater().inflate(R.layout.row_nav, choices, false);
        Ui.row(row, title, text, 0, v -> action.run());
        choices.addView(row);
        return row;
    }

    /** The current language first, chosen by pressing "Next". */
    private View languages() {
        Locale now = getResources().getConfiguration().getLocales().get(0);
        View current = null;
        for (String tag : LANGUAGES) {
            Locale l = Locale.forLanguageTag(tag);
            boolean is = l.getLanguage().equals(now.getLanguage());
            String name = l.getDisplayLanguage(l);
            View row = row(name.substring(0, 1).toUpperCase(l) + name.substring(1), null, () -> {
                Prefs.get(this).edit().putInt(Prefs.SETUP_STEP, NETWORK).commit();
                if (is) {
                    show(NETWORK);
                } else {
                    // Every activity starts again in it, this one at the step above.
                    LocalePicker.updateLocale(l);
                }
            });
            mark(row, is);
            if (is) current = row;
        }
        row(getString(R.string.setup_language_other), null,
                () -> open(new Intent(Settings.ACTION_LOCALE_SETTINGS)));
        return current != null ? current : next;
    }

    private View zones() {
        TimeZone now = TimeZone.getDefault();
        View current = null;
        java.text.DateFormat clock = android.text.format.DateFormat.getTimeFormat(this);
        state(getString(R.string.setup_time_now, clock.format(new Date()),
                now.getDisplayName(now.inDaylightTime(new Date()), TimeZone.SHORT)));
        if ("ru".equals(getResources().getConfiguration().getLocales().get(0).getLanguage())) {
            String[] names = getResources().getStringArray(R.array.setup_zones);
            for (int i = 0; i < ZONES.length; i++) {
                TimeZone z = TimeZone.getTimeZone(ZONES[i]);
                java.text.DateFormat f = android.text.format.DateFormat.getTimeFormat(this);
                f.setTimeZone(z);
                boolean is = ZONES[i].equals(now.getID());
                View row = row(names[i], f.format(new Date()), () -> {
                    getSystemService(AlarmManager.class).setTimeZone(z.getID());
                    TimeZone.setDefault(z);
                    show(APPS);
                });
                mark(row, is);
                if (is) current = row;
            }
        }
        row(getString(R.string.setup_time_other), null,
                () -> open(new Intent(Settings.ACTION_DATE_SETTINGS)));
        return current != null ? current : next;
    }

    /** What the image has and is not installed, each with a switch; nothing is on. */
    private void apps() {
        if (offers == null) {
            state(getString(R.string.setup_apps_reading));
            return;
        }
        LayoutInflater inflater = getLayoutInflater();
        for (Preinstaller.Offer o : offers) {
            if (Preinstaller.installedVersion(getPackageManager(), o.pkg) >= 0) continue;
            String name = o.apk.getName();
            View row = inflater.inflate(R.layout.row_switch, choices, false);
            Ui.row(row, o.label, getString(R.string.app_summary, o.versionName,
                    String.format(Locale.ROOT, "%.0f MB", o.apk.length() / 1048576.0)), 0, v -> {
                        if (!wanted.remove(name)) wanted.add(name);
                        Ui.checked(v, wanted.contains(name));
                        countWanted();
                    });
            Ui.checked(row, wanted.contains(name));
            choices.addView(row);
        }
        if (choices.getChildCount() == 0) state(getString(R.string.setup_apps_none));
        countWanted();
    }

    private void countWanted() {
        next.setText(wanted.isEmpty() ? getString(R.string.setup_next)
                : getString(R.string.setup_apps_install, wanted.size()));
    }

    private void installWanted() {
        for (String name : wanted) PreinstallJob.schedule(this, name);
        wanted.clear();
    }

    /** Finished or skipped: not again, and home. */
    private void finishSetup() {
        SharedPreferences.Editor e = Prefs.get(this).edit();
        e.putBoolean(Prefs.SETUP_DONE, true).remove(Prefs.SETUP_STEP).commit();
        startActivity(new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        finish();
    }

    // --- what happens meanwhile ---

    /** The pairing screen, on top of this one, has done its work: on to the next step. */
    @Override
    public void onInputDeviceAdded(int id) {
        if (step != REMOTE || RemotePairing.externalInput(this) == null) return;
        Log.i(TAG, "input device connected: " + RemotePairing.externalInput(this));
        // Leave it a moment to say that it is connected, then close it.
        handler.postDelayed(() -> {
            if (step != REMOTE || isDestroyed()) return;
            show(LANGUAGE);
            startActivity(new Intent(this, SetupActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP));
        }, 2_500);
    }

    @Override public void onInputDeviceRemoved(int id) {}
    @Override public void onInputDeviceChanged(int id) {}

    /** A key with no device of its own: the TV's remote, over HDMI-CEC. That will do. */
    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        if (step == REMOTE && event.getAction() == KeyEvent.ACTION_DOWN) {
            show(LANGUAGE);
            return true;
        }
        return super.dispatchKeyEvent(event);
    }

    private void showNetwork(NetworkCapabilities caps) {
        if (step != NETWORK) return;
        if (caps == null) {
            state(getString(R.string.setup_network_none));
        } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
            state(getString(R.string.setup_network_cable));
        } else {
            state(getString(R.string.setup_network_wifi));
        }
    }

    // --- small things ---

    private void state(CharSequence s) {
        state.setText(s);
        state.setVisibility(View.VISIBLE);
    }

    private static void mark(View row, boolean current) {
        row.setActivated(current);
    }

    private void open(Intent intent) {
        try {
            startActivity(intent);
        } catch (ActivityNotFoundException | SecurityException e) {
            Log.w(TAG, intent + ": " + e);
        }
    }
}

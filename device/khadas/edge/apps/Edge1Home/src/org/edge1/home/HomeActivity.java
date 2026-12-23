package org.edge1.home;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.LauncherApps;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.UserHandle;
import android.provider.Settings;
import android.util.Log;
import android.view.KeyEvent;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextClock;
import android.widget.TextView;
import android.widget.Toast;

import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The home screen: the time, the network, Settings, and every app as a tile. OK opens
 * one, holding OK (or MENU) moves, hides or uninstalls it. HOME comes back to the top.
 */
public class HomeActivity extends Activity {
    private static final String TAG = "Edge1Home";
    private static final int COLUMNS = 5;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final ExecutorService loader = Executors.newSingleThreadExecutor();

    private ScrollView scroll;
    private LinearLayout rows;
    private TextView network;

    /** Everything installed, in order; and what of it is on screen. */
    private List<Apps.App> all = new ArrayList<>();
    private final List<Apps.App> shown = new ArrayList<>();
    private final List<View> tiles = new ArrayList<>();

    private final LauncherApps.Callback packages = new LauncherApps.Callback() {
        @Override public void onPackageAdded(String pkg, UserHandle user) { reloadSoon(); }
        @Override public void onPackageRemoved(String pkg, UserHandle user) { reloadSoon(); }
        @Override public void onPackageChanged(String pkg, UserHandle user) { reloadSoon(); }
        @Override public void onPackagesAvailable(String[] pkgs, UserHandle user, boolean r) { reloadSoon(); }
        @Override public void onPackagesUnavailable(String[] pkgs, UserHandle user, boolean r) { reloadSoon(); }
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

        @Override
        public void onLinkPropertiesChanged(Network n, LinkProperties p) {}
    };

    private final Runnable reload = this::load;

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        setContentView(R.layout.home);
        scroll = findViewById(R.id.scroll);
        rows = findViewById(R.id.rows);
        network = findViewById(R.id.network);
        ClockDream.setFormats(this, findViewById(R.id.clock), findViewById(R.id.date));

        network.setOnClickListener(v -> open(new Intent(Settings.ACTION_WIFI_SETTINGS)));
        findViewById(R.id.settings).setOnClickListener(
                v -> open(new Intent(Settings.ACTION_SETTINGS)));
        showNetwork(null);

        getSystemService(LauncherApps.class).registerCallback(packages, handler);
        getSystemService(ConnectivityManager.class)
                .registerDefaultNetworkCallback(connection, handler);
        load();
    }

    @Override
    protected void onDestroy() {
        getSystemService(LauncherApps.class).unregisterCallback(packages);
        getSystemService(ConnectivityManager.class).unregisterNetworkCallback(connection);
        handler.removeCallbacks(reload);
        loader.shutdown();
        super.onDestroy();
    }

    /** HOME pressed while already home: back to the first app. */
    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        scroll.smoothScrollTo(0, 0);
        if (!tiles.isEmpty()) tiles.get(0).requestFocus();
    }

    /** There is nothing behind the home screen. */
    @Override
    public void onBackPressed() {}

    @Override
    public boolean onKeyDown(int code, KeyEvent event) {
        if (code == KeyEvent.KEYCODE_MENU) {
            int i = tiles.indexOf(scroll.findFocus());
            if (i >= 0) {
                menu(shown.get(i));
                return true;
            }
        }
        return super.onKeyDown(code, event);
    }

    /** An update is a removal and an addition; several callbacks make one reload. */
    private void reloadSoon() {
        handler.removeCallbacks(reload);
        handler.postDelayed(reload, 500);
    }

    private void load() {
        loader.execute(() -> {
            List<Apps.App> found = Apps.load(getApplicationContext());
            handler.post(() -> {
                if (isDestroyed()) return;
                all = found;
                show(null);
            });
        });
    }

    /** Lays the tiles out; focus goes to that app, or stays where it was. */
    private void show(Apps.App focus) {
        int old = tiles.indexOf(scroll.findFocus());
        String pkg = focus != null ? focus.pkg : old >= 0 ? shown.get(old).pkg : null;
        boolean elsewhere = pkg == null && scroll.findFocus() != null && !tiles.isEmpty();

        Set<String> hidden = Apps.hidden(this);
        shown.clear();
        for (Apps.App a : all) if (!hidden.contains(a.pkg)) shown.add(a);

        rows.removeAllViews();
        tiles.clear();
        LayoutInflater inflater = getLayoutInflater();
        int gap = getResources().getDimensionPixelSize(R.dimen.gap);
        LinearLayout row = null;
        for (int i = 0; i < shown.size(); i++) {
            if (i % COLUMNS == 0) {
                row = new LinearLayout(this);
                row.setClipChildren(false);
                LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                lp.topMargin = gap;
                rows.addView(row, lp);
            }
            View cell = inflater.inflate(R.layout.tile, row, false);
            if (i % COLUMNS != 0) {
                ((LinearLayout.LayoutParams) cell.getLayoutParams()).setMarginStart(gap);
            }
            fill(cell, shown.get(i));
            row.addView(cell);
        }
        // The last row's tiles keep their width.
        for (int i = shown.size(); row != null && i % COLUMNS != 0; i++) {
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, 1, 1);
            lp.setMarginStart(gap);
            row.addView(new View(this), lp);
        }

        if (tiles.isEmpty() || elsewhere) return;
        int now = 0;
        for (int i = 0; i < shown.size(); i++) if (shown.get(i).pkg.equals(pkg)) now = i;
        // Its app is gone: the one that took its place.
        if (pkg != null && old >= 0 && !shown.get(now).pkg.equals(pkg)) {
            now = Math.min(old, shown.size() - 1);
        }
        tiles.get(now).requestFocus();
    }

    private void fill(View cell, Apps.App app) {
        View tile = cell.findViewById(R.id.tile);
        ImageView banner = cell.findViewById(R.id.banner);
        ImageView icon = cell.findViewById(R.id.icon);
        TextView label = cell.findViewById(R.id.label);
        if (app.banner != null) {
            banner.setImageDrawable(app.banner);
        } else {
            banner.setImageResource(R.drawable.tile_plain);
            icon.setImageDrawable(app.icon);
        }
        label.setText(app.label);
        tile.setContentDescription(app.label);
        tile.setOnClickListener(v -> launch(app));
        tile.setOnLongClickListener(v -> {
            menu(app);
            return true;
        });
        float lift = 10 * getResources().getDisplayMetrics().density;
        tile.setOnFocusChangeListener((v, on) -> {
            label.setTextColor(getColor(on ? R.color.on_surface : R.color.on_surface_variant));
            v.animate().scaleX(on ? 1.1f : 1f).scaleY(on ? 1.1f : 1f)
                    .translationZ(on ? lift : 0f).setDuration(120).start();
            label.animate().translationY(on ? lift / 2 : 0f).setDuration(120).start();
        });
        tiles.add(tile);
    }

    private void launch(Apps.App app) {
        try {
            startActivity(app.intent());
        } catch (ActivityNotFoundException | SecurityException e) {
            Log.w(TAG, app.component + ": " + e);
            Toast.makeText(this, getString(R.string.cannot_open, app.label),
                    Toast.LENGTH_LONG).show();
        }
    }

    private void open(Intent intent) {
        try {
            startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        } catch (ActivityNotFoundException | SecurityException e) {
            Log.w(TAG, intent + ": " + e);
        }
    }

    /** What can be done with an app, and with the hidden ones. */
    private void menu(Apps.App app) {
        int i = shown.indexOf(app);
        List<CharSequence> names = new ArrayList<>();
        List<Runnable> actions = new ArrayList<>();
        add(names, actions, R.string.menu_open, () -> launch(app));
        if (i > 0) {
            add(names, actions, R.string.menu_first, () -> {
                Apps.moveBefore(this, all, app, null);
                show(app);
            });
            add(names, actions, R.string.menu_left, () -> {
                Apps.moveBefore(this, all, app, shown.get(i - 1));
                show(app);
            });
        }
        if (i >= 0 && i < shown.size() - 1) {
            add(names, actions, R.string.menu_right, () -> {
                Apps.moveAfter(this, all, app, shown.get(i + 1));
                show(app);
            });
        }
        add(names, actions, R.string.menu_hide, () -> {
            Apps.hide(this, app.pkg);
            show(null);
        });
        int hidden = all.size() - shown.size();
        if (hidden > 0) {
            names.add(getString(R.string.menu_show_hidden, hidden));
            actions.add(() -> {
                Apps.showAll(this);
                show(app);
            });
        }
        Uri uri = Uri.fromParts("package", app.pkg, null);
        add(names, actions, R.string.menu_info, () -> open(
                new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, uri)));
        if (app.removable) {
            add(names, actions, R.string.menu_uninstall, () -> open(
                    new Intent(Intent.ACTION_DELETE, uri)));
        }
        new AlertDialog.Builder(this)
                .setTitle(app.label)
                .setItems(names.toArray(new CharSequence[0]), (d, w) -> actions.get(w).run())
                .show();
    }

    private void add(List<CharSequence> names, List<Runnable> actions, int name, Runnable action) {
        names.add(getString(name));
        actions.add(action);
    }

    private void showNetwork(NetworkCapabilities caps) {
        int icon = R.drawable.ic_no_network;
        int text = R.string.network_none;
        if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
            icon = R.drawable.ic_ethernet;
            text = R.string.network_ethernet;
        } else if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
            icon = R.drawable.ic_wifi;
            text = R.string.network_wifi;
        }
        network.setCompoundDrawablesRelativeWithIntrinsicBounds(icon, 0, 0, 0);
        network.setText(text);
    }
}

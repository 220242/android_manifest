package org.edge1.home;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.graphics.drawable.Drawable;
import android.text.TextUtils;

import java.text.Collator;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The apps on the home screen, in the owner's order. An app is one tile: its TV entry
 * (LEANBACK_LAUNCHER), or its phone entry when it has no other, as a sideloaded app may.
 *
 * What is kept is the order, as a list of packages, and which are hidden. An app that is
 * not in the list yet goes to the end, apps from before the list was made by name.
 */
final class Apps {
    private static final String ORDER = "order";
    private static final String HIDDEN = "hidden";

    static final class App {
        final String pkg;
        final ComponentName component;
        final CharSequence label;
        /** Exactly one of the two is set. */
        final Drawable banner;
        final Drawable icon;
        final boolean tv;
        final boolean removable;

        App(String pkg, ComponentName component, CharSequence label, Drawable banner,
                Drawable icon, boolean tv, boolean removable) {
            this.pkg = pkg;
            this.component = component;
            this.label = label;
            this.banner = banner;
            this.icon = icon;
            this.tv = tv;
            this.removable = removable;
        }

        Intent intent() {
            return new Intent(Intent.ACTION_MAIN)
                    .addCategory(tv ? Intent.CATEGORY_LEANBACK_LAUNCHER : Intent.CATEGORY_LAUNCHER)
                    .setComponent(component)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                            | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
        }
    }

    private Apps() {}

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("home", Context.MODE_PRIVATE);
    }

    /** Every app, hidden ones too, in order. Loads pictures: call off the UI thread. */
    static List<App> load(Context context) {
        PackageManager pm = context.getPackageManager();
        Map<String, App> found = new LinkedHashMap<>();
        collect(context, pm, Intent.CATEGORY_LEANBACK_LAUNCHER, true, found);
        collect(context, pm, Intent.CATEGORY_LAUNCHER, false, found);
        List<App> rest = new ArrayList<>(found.values());
        Collator byName = Collator.getInstance();
        rest.sort((a, b) -> byName.compare(a.label.toString(), b.label.toString()));

        List<App> out = new ArrayList<>();
        for (String pkg : order(context)) {
            App a = found.remove(pkg);
            if (a != null) out.add(a);
        }
        for (App a : rest) if (found.containsKey(a.pkg)) out.add(a);
        // An app installed later must go after these, whatever its name.
        saveOrder(context, out);
        return out;
    }

    private static void collect(Context context, PackageManager pm, String category, boolean tv,
            Map<String, App> found) {
        Intent query = new Intent(Intent.ACTION_MAIN).addCategory(category);
        for (ResolveInfo ri : pm.queryIntentActivities(query, 0)) {
            if (ri.activityInfo == null) continue;
            String pkg = ri.activityInfo.packageName;
            // Settings has a button of its own; its phone entry would be a second one.
            if (found.containsKey(pkg) || pkg.equals(context.getPackageName())
                    || pkg.equals("com.android.tv.settings")) {
                continue;
            }
            Drawable banner = null;
            if (tv) {
                banner = ri.activityInfo.loadBanner(pm);
                if (banner == null) banner = ri.activityInfo.applicationInfo.loadBanner(pm);
            }
            int flags = ri.activityInfo.applicationInfo.flags;
            found.put(pkg, new App(pkg, new ComponentName(pkg, ri.activityInfo.name),
                    ri.loadLabel(pm), banner, banner == null ? ri.loadIcon(pm) : null, tv,
                    (flags & ApplicationInfo.FLAG_SYSTEM) == 0));
        }
    }

    private static List<String> order(Context c) {
        String s = prefs(c).getString(ORDER, "");
        return s.isEmpty() ? new ArrayList<>() : Arrays.asList(s.split(","));
    }

    private static void saveOrder(Context c, List<App> apps) {
        List<String> pkgs = new ArrayList<>();
        for (App a : apps) pkgs.add(a.pkg);
        String s = TextUtils.join(",", pkgs);
        if (!s.equals(prefs(c).getString(ORDER, ""))) prefs(c).edit().putString(ORDER, s).apply();
    }

    /** Moves an app in front of another in the full list; null for the very front. */
    static void moveBefore(Context c, List<App> all, App app, App before) {
        all.remove(app);
        all.add(before == null ? 0 : all.indexOf(before), app);
        saveOrder(c, all);
    }

    static void moveAfter(Context c, List<App> all, App app, App after) {
        all.remove(app);
        all.add(all.indexOf(after) + 1, app);
        saveOrder(c, all);
    }

    static Set<String> hidden(Context c) {
        return new HashSet<>(prefs(c).getStringSet(HIDDEN, new HashSet<>()));
    }

    static void hide(Context c, String pkg) {
        Set<String> h = hidden(c);
        h.add(pkg);
        prefs(c).edit().putStringSet(HIDDEN, h).apply();
    }

    static void showAll(Context c) {
        prefs(c).edit().remove(HIDDEN).apply();
    }
}

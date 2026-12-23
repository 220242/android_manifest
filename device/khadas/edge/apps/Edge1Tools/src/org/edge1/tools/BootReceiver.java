package org.edge1.tools;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.util.Log;

/**
 * After every boot: the overlay, if asked - unless the overlay is what the board
 * keeps resetting after. Card 18 reset about ten seconds after each boot
 * completed, once the overlay was set to start with it; so each autostart counts
 * a try, the overlay clears the count once it has run SETTLE_MS, and two tries
 * that never got there turn autostart off. Committed, not applied: a reset seconds
 * later must find it on disk.
 *
 * And the launcher picked in Edge1 Tools (Launchers): put back as HOME if
 * something else is; and the remote pairing screen if nothing to steer with has
 * connected (RemotePairing). On the first boot, the settings a TV box starts with
 * (Defaults) and the setup (SetupActivity) instead.
 *
 * Nothing is installed at boot: the bundled apps go in one by one, when the owner
 * presses their button in MainActivity.
 */
public class BootReceiver extends BroadcastReceiver {
    static final String TAG = "Edge1Boot";
    private static final int MAX_TRIES = 2;

    @Override
    public void onReceive(Context context, Intent intent) {
        if (!Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction())) return;

        // goAsync: the role is set by a callback, which should get to log its result.
        PendingResult launcher = goAsync();
        Launchers.restore(context, launcher::finish);

        Defaults.applyOnce(context);

        SharedPreferences p = Prefs.get(context);
        if (p.getBoolean(Prefs.SETUP_DONE, false) || InstallActivity.pending()) {
            // No remote connected a little later: the pairing screen (RemotePairing).
            RemotePairing.schedule(context);
        } else {
            // The first boot, or one after a setup that was left: it pairs a remote too.
            context.startActivity(new Intent(context, SetupActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        }
        if (!p.getBoolean(Prefs.HUD_AUTOSTART, false)) return;
        int tries = p.getInt(Prefs.HUD_BOOT_TRIES, 0);
        if (tries >= MAX_TRIES) {
            Log.w(TAG, "overlay autostart off: the last " + tries
                    + " boots that started it ended within "
                    + HudService.SETTLE_MS / 1000 + "s");
            p.edit().putBoolean(Prefs.HUD_AUTOSTART, false)
                    .putBoolean(Prefs.HUD_AUTOSTART_TRIPPED, true)
                    .remove(Prefs.HUD_BOOT_TRIES)
                    .commit();
            return;
        }
        p.edit().putInt(Prefs.HUD_BOOT_TRIES, tries + 1).commit();
        HudService.start(context, HudService.BOOT_DELAY_MS);
    }
}

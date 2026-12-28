package org.edge1.tools;

import android.app.Activity;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemProperties;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.TextView;

/**
 * What the installer card is doing (bin/edge1-install-boot.sh, which opens this and
 * tells it): the minute before it writes, with a button that calls it off, then the
 * copying, then how it ended. The state is in sys.edge1.install:
 *
 *   wait:<seconds>:<target>, copy::<target>, done::<target>, cancelled, failed:<code>
 *
 * with target emmc, nvme, emmc-update or nvme-update.
 */
public class InstallActivity extends Activity {
    private static final String STATE = "sys.edge1.install";
    private static final String CANCEL = "sys.edge1.install_cancel";

    private final Handler handler = new Handler(Looper.getMainLooper());
    private TextView title;
    private TextView text;
    private View progress;
    private Button button;
    private String shown = "";

    private final Runnable tick = new Runnable() {
        @Override
        public void run() {
            refresh();
            handler.postDelayed(this, 500);
        }
    };

    /** This boot is an installer card's: nothing else should open over it. */
    static boolean pending() {
        String s = SystemProperties.get(STATE, "");
        return !s.isEmpty() && !s.equals("cancelled") && !s.startsWith("failed");
    }

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        setContentView(R.layout.activity_install);
        // The screensaver would hide it halfway.
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        title = findViewById(R.id.title);
        text = findViewById(R.id.text);
        progress = findViewById(R.id.progress);
        button = findViewById(R.id.button);
    }

    @Override
    protected void onResume() {
        super.onResume();
        handler.post(tick);
    }

    @Override
    protected void onPause() {
        handler.removeCallbacks(tick);
        super.onPause();
    }

    /** There is no way back out of a running copy, and the button is the way before it. */
    @Override
    public void onBackPressed() {
        if (!pending()) super.onBackPressed();
    }

    private void refresh() {
        String s = SystemProperties.get(STATE, "");
        if (s.equals(shown)) return;
        String before = shown;
        shown = s;
        String[] p = s.split(":", 3);
        String target = p.length > 2 ? p[2] : "";
        boolean update = target.endsWith("-update");
        String disk = target.startsWith("nvme") ? "SSD" : "eMMC";

        boolean copying = p[0].equals("copy");
        progress.setVisibility(copying ? View.VISIBLE : View.GONE);
        button.setVisibility(copying || p[0].equals("done") ? View.GONE : View.VISIBLE);
        switch (p[0]) {
            case "wait":
                title.setText(getString(update ? R.string.install_update : R.string.install_new, disk));
                text.setText(getString(update ? R.string.install_update_wait
                        : R.string.install_new_wait, disk, p[1]));
                button.setText(R.string.cancel);
                button.setOnClickListener(v -> {
                    SystemProperties.set(CANCEL, "1");
                    v.setEnabled(false);
                });
                if (!before.startsWith("wait")) button.requestFocus();
                break;
            case "copy":
                title.setText(getString(update ? R.string.install_update : R.string.install_new, disk));
                text.setText(R.string.install_copying);
                break;
            case "done":
                title.setText(R.string.install_done);
                text.setText(target.startsWith("nvme") ? R.string.install_done_nvme
                        : R.string.install_done_emmc);
                break;
            case "failed":
                title.setText(R.string.install_failed);
                text.setText(getString(R.string.install_failed_text, p.length > 1 ? p[1] : "?"));
                close();
                break;
            default:
                title.setText(R.string.install_cancelled);
                text.setText(R.string.install_cancelled_text);
                close();
                break;
        }
    }

    private void close() {
        button.setText(R.string.close);
        button.setEnabled(true);
        button.setOnClickListener(v -> finish());
        button.requestFocus();
    }
}

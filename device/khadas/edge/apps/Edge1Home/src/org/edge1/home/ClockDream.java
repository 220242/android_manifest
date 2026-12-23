package org.edge1.home;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.service.dreams.DreamService;
import android.text.format.DateFormat;
import android.view.View;
import android.widget.TextClock;

import java.util.Locale;
import java.util.Random;

/**
 * The screensaver: the time and the date on black, somewhere else on the screen every
 * minute, so that no pixel of the TV shows the same thing all night.
 */
public class ClockDream extends DreamService {
    private static final long MOVE_MS = 60_000;
    private static final long FADE_MS = 1_500;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Random random = new Random();
    private View face;

    private final Runnable move = new Runnable() {
        @Override
        public void run() {
            face.animate().alpha(0f).setDuration(FADE_MS).withEndAction(() -> {
                place();
                face.animate().alpha(1f).setDuration(FADE_MS).start();
            }).start();
            handler.postDelayed(this, MOVE_MS);
        }
    };

    @Override
    public void onAttachedToWindow() {
        super.onAttachedToWindow();
        setInteractive(false);
        setFullscreen(true);
        setContentView(R.layout.dream);
        face = findViewById(R.id.face);
        setFormats(this, findViewById(R.id.clock), findViewById(R.id.date));
        face.post(() -> {
            place();
            face.setAlpha(0f);
            face.setVisibility(View.VISIBLE);
            face.animate().alpha(1f).setDuration(FADE_MS).start();
        });
    }

    @Override
    public void onDreamingStarted() {
        super.onDreamingStarted();
        handler.postDelayed(move, MOVE_MS);
    }

    @Override
    public void onDreamingStopped() {
        handler.removeCallbacks(move);
        super.onDreamingStopped();
    }

    /** Anywhere the whole face fits inside the TV's safe area. */
    private void place() {
        View screen = (View) face.getParent();
        int mx = screen.getWidth() / 20;
        int my = screen.getHeight() / 20;
        int w = screen.getWidth() - face.getWidth() - 2 * mx;
        int h = screen.getHeight() - face.getHeight() - 2 * my;
        face.setX(mx + (w > 0 ? random.nextInt(w) : 0));
        face.setY(my + (h > 0 ? random.nextInt(h) : 0));
    }

    /** The time without AM/PM, and the weekday, day and month as the language writes them. */
    static void setFormats(Context c, TextClock clock, TextClock date) {
        clock.setFormat24Hour("HH:mm");
        clock.setFormat12Hour("h:mm");
        String f = DateFormat.getBestDateTimePattern(Locale.getDefault(),
                c.getString(R.string.date_skeleton));
        date.setFormat24Hour(f);
        date.setFormat12Hour(f);
    }
}

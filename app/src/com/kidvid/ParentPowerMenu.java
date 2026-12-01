package com.kidvid;

import android.os.SystemClock;

/**
 * Short parent-only window (after PIN + confirm) during which lock task
 * allows the system power menu. Used when there is no root to run
 * `reboot -p`. Everything else in KidVid treats the window as closed
 * once it expires, and lock-task features go back to NONE.
 */
final class ParentPowerMenu {
    static final long WINDOW_MS = 60000L;
    private static volatile long openUntil = 0L;

    private ParentPowerMenu() {}

    static void open() {
        openUntil = SystemClock.elapsedRealtime() + WINDOW_MS;
    }

    static void close() {
        openUntil = 0L;
    }

    static boolean isOpen() {
        return SystemClock.elapsedRealtime() < openUntil;
    }
}

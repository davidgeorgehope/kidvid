package com.kidvid;

import android.content.Context;
import android.content.pm.PackageManager;
import android.provider.Settings;
import android.util.Log;

/**
 * Keeps Android wireless debugging on for the non-rooted kids' phone so the
 * Mac mini deploy can always reach it. Android turns adb_wifi_enabled off at
 * boot until Wi-Fi is up (and BOOT_COMPLETED usually wins that race), so
 * this is re-asserted whenever KidVid resumes, a network comes up, or a
 * sync runs. Needs WRITE_SECURE_SETTINGS, granted once by the deploy script.
 */
final class AdbWifiKeeper {
    private static final String TAG = "KidVid.AdbWifi";
    private static final String ADB_WIFI_ENABLED = "adb_wifi_enabled";

    private AdbWifiKeeper() {}

    static void ensure(Context context) {
        try {
            if (context.checkSelfPermission("android.permission.WRITE_SECURE_SETTINGS")
                    != PackageManager.PERMISSION_GRANTED) {
                return;
            }
            int cur = Settings.Global.getInt(context.getContentResolver(), ADB_WIFI_ENABLED, 0);
            if (cur != 1) {
                Settings.Global.putInt(context.getContentResolver(), ADB_WIFI_ENABLED, 1);
                Log.i(TAG, "wireless debugging re-enabled");
            }
        } catch (Exception e) {
            Log.w(TAG, "could not enable wireless debugging: " + e);
        }
    }
}

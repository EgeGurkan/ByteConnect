package com.byteconnect.setup;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.util.Log;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;

import com.byteconnect.app.R;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.Arrays;
import java.util.Collection;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * One small file for every Android device. It fetches the newest Byte Connect for the processor of this
 * device and hands it to the installer of Android. Both have the same package and the same key, so the app
 * takes the place of this one, and Android accepts nothing that was signed by somebody else.
 */
public class Setup extends Activity {
    private static final String LATEST = "https://raw.githubusercontent.com/EgeGurkan/ByteConnect/updates/latest.json";
    private static final String FILES = "https://github.com/EgeGurkan/ByteConnect/releases/download/v";

    private TextView text;
    private ProgressBar bar;
    private Button button;
    /** Complete and waits for the installer. */
    private File ready;
    private boolean works, asked;

    /** What the files of a release are called, or null when there is none for this device. */
    static String kindFor(Collection<String> abis) {
        if (abis.contains("arm64-v8a")) return "64bit";
        return abis.contains("armeabi-v7a") ? "32bit" : null;
    }

    /** Only a number: it becomes a part of an address. */
    static String versionIn(String json) {
        Matcher m = Pattern.compile("\"version\"\\s*:\\s*\"(\\d{1,4}(?:\\.\\d{1,4}){1,3})\"").matcher(json);
        return m.find() ? m.group(1) : null;
    }

    static File folder(android.content.Context c) {
        return new File(c.getCacheDir(), "setup");
    }

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        float dp = getResources().getDisplayMetrics().density;
        LinearLayout all = new LinearLayout(this);
        all.setOrientation(LinearLayout.VERTICAL);
        all.setGravity(Gravity.CENTER);
        int edge = (int) (28 * dp);
        all.setPadding(edge, edge, edge, edge);

        ImageView icon = new ImageView(this);
        icon.setImageResource(R.mipmap.ic_launcher);
        all.addView(icon, new LinearLayout.LayoutParams((int) (84 * dp), (int) (84 * dp)));
        TextView name = new TextView(this);
        name.setText(R.string.app_name);
        name.setTextSize(26);
        name.setTextColor(0xFFFFFFFF);
        all.addView(name, place((int) (14 * dp), ViewGroup.LayoutParams.WRAP_CONTENT));
        text = new TextView(this);
        text.setTextSize(16);
        text.setTextColor(0xFFC3CCDA);
        text.setGravity(Gravity.CENTER);
        text.setMaxWidth((int) (420 * dp));
        all.addView(text, place((int) (14 * dp), ViewGroup.LayoutParams.WRAP_CONTENT));
        bar = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        bar.setMax(1000);
        all.addView(bar, place((int) (20 * dp), (int) (260 * dp)));
        button = new Button(this);
        button.setVisibility(View.GONE);
        button.setOnClickListener(v -> go());
        all.addView(button, place((int) (20 * dp), ViewGroup.LayoutParams.WRAP_CONTENT));
        setContentView(all);
        fetch();
    }

    private static LinearLayout.LayoutParams place(int top, int width) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(width, ViewGroup.LayoutParams.WRAP_CONTENT);
        p.topMargin = top;
        return p;
    }

    @Override
    protected void onResume() {
        super.onResume();
        // Back from the page on which the user allowed it.
        if (asked && ready != null && mayInstall()) {
            asked = false;
            install();
        }
    }

    private void show(String what, int done, int press) {
        runOnUiThread(() -> {
            text.setText(what);
            bar.setVisibility(done == -2 ? View.GONE : View.VISIBLE);
            bar.setIndeterminate(done == -1);
            if (done >= 0) bar.setProgress(done);
            button.setVisibility(press == 0 ? View.GONE : View.VISIBLE);
            if (press != 0) {
                button.setText(press);
                // For the remote of a TV.
                button.requestFocus();
            }
        });
    }

    private void go() {
        if (ready != null) install();
        else fetch();
    }

    private void fetch() {
        if (works) return;
        String kind = kindFor(Arrays.asList(Build.SUPPORTED_ABIS));
        if (kind == null) {
            show(getString(R.string.old), -2, 0);
            return;
        }
        works = true;
        show(getString(R.string.looking), -1, 0);
        new Thread(() -> {
            try {
                String version = versionIn(latest());
                if (version == null) throw new IOException("no version");
                File f = load(version, kind);
                runOnUiThread(() -> {
                    works = false;
                    ready = f;
                    install();
                });
            } catch (Exception e) {
                Log.e("ByteConnectSetup", "download", e);
                runOnUiThread(() -> works = false);
                show(getString(R.string.failed), -2, R.string.retry);
            }
        }).start();
    }

    private static HttpURLConnection open(String address) throws IOException {
        HttpURLConnection c = (HttpURLConnection) new URL(address).openConnection();
        c.setConnectTimeout(20_000);
        c.setReadTimeout(30_000);
        c.setUseCaches(false);
        // Else it is packed on the way, and nobody knows how long it is.
        c.setRequestProperty("Accept-Encoding", "identity");
        if (c.getResponseCode() != 200) throw new IOException("HTTP " + c.getResponseCode());
        return c;
    }

    private static String latest() throws IOException {
        HttpURLConnection c = open(LATEST);
        try (InputStream in = c.getInputStream()) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] b = new byte[4096];
            for (int n; (n = in.read(b)) > 0 && out.size() < 65536; ) out.write(b, 0, n);
            return out.toString("UTF-8");
        } finally {
            c.disconnect();
        }
    }

    private File load(String version, String kind) throws IOException {
        File done = new File(folder(this), "ByteConnect-" + version + "-" + kind + ".apk");
        if (done.isFile()) return done;
        File[] old = folder(this).listFiles();
        if (old != null) for (File f : old) f.delete();
        if (!folder(this).isDirectory() && !folder(this).mkdirs()) throw new IOException("no folder");
        String what = getString(R.string.loading, version, kind.replace("bit", " bit"));
        show(what, 0, 0);
        HttpURLConnection c = open(FILES + version + "/" + done.getName());
        File half = new File(done.getPath() + ".part");
        try (InputStream in = c.getInputStream(); FileOutputStream out = new FileOutputStream(half)) {
            long size = c.getContentLength(), got = 0;
            int shown = 0;
            byte[] b = new byte[65536];
            for (int n; (n = in.read(b)) > 0; ) {
                out.write(b, 0, n);
                got += n;
                int now = size > 0 ? (int) (got * 1000 / size) : -1;
                if (now != shown) show(what, shown = now, 0);
            }
            out.getFD().sync();
            if (size > 0 && got != size) throw new IOException(got + " of " + size);
        } finally {
            c.disconnect();
        }
        if (!half.renameTo(done)) throw new IOException("no file");
        return done;
    }

    private boolean mayInstall() {
        return Build.VERSION.SDK_INT < 26 || getPackageManager().canRequestPackageInstalls();
    }

    private void install() {
        if (!mayInstall()) {
            if (!asked) {
                asked = true;
                show(getString(R.string.allow), -2, R.string.open_settings);
                return;
            }
            try {
                startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + getPackageName())));
                return;
            } catch (RuntimeException e) {
                // Some TVs have no such page. Their installer asks by itself.
                Log.w("ByteConnectSetup", "no page", e);
            }
        }
        show(getString(R.string.ready), -2, R.string.install);
        Uri file = Build.VERSION.SDK_INT < 24 ? Uri.fromFile(outside()) : Uri.parse("content://" + getPackageName() + ".setup/" + ready.getName());
        startActivity(new Intent(Intent.ACTION_VIEW)
                .setDataAndType(file, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK));
    }

    /** The installer of old versions opens files only, and has to be allowed to read this one. */
    private File outside() {
        folder(this).setExecutable(true, false);
        getCacheDir().setExecutable(true, false);
        ready.setReadable(true, false);
        return ready;
    }
}
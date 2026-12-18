package app.aghorizon.tv

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * A new version: downloads its APK (the pages found it on the releases page) and installs it over this one with
 * Android's PackageInstaller. Android only accepts it when it is signed with the same key.
 *
 * Silent where Android allows it (Android 12 and newer, once this app installed the version that is there: from the
 * second update made this way on): then it installs when the person leaves the app, and the next start is the new
 * version. Otherwise Android asks ("Update?"), without the installer's "Open / Done" screen after.
 * What happens is told to the pages as { state: 'downloading' | 'ready' | 'error', percent, message }.
 */
class Updater(private val activity: Activity, private val emit: (JSONObject) -> Unit) {
    @Volatile private var busy = false
    private val file: File get() = File(File(activity.cacheDir, "update").apply { mkdirs() }, "AG-Horizon-TV.apk")
    private val debuggable: Boolean get() = (activity.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    /** Install when the person leaves the app (the pages ask for it once the download is ready and silent is possible). */
    @Volatile var installOnLeave = false
    @Volatile private var installing = false
    private var confirm: Intent? = null   // Android's "Update?", when it came while the app wasn't on screen

    /**
     * Whether Android lets this app update itself without asking: Android 12+, and this app installed the version that
     * is there (so not the first update after it was installed by hand: Android asks then, once; the emulator test
     * android/ci/smoke.js shows both).
     */
    fun canSilent(): Boolean {
        if (Build.VERSION.SDK_INT < 31) return false
        return try {
            val src = activity.packageManager.getInstallSourceInfo(activity.packageName)
            src.installingPackageName == activity.packageName || (Build.VERSION.SDK_INT >= 34 && src.updateOwnerPackageName == activity.packageName)
        } catch (e: Exception) { false }
    }

    fun download(url: String) {
        if (busy) return
        // from this app's releases on GitHub only (a debug build may also fetch from a test server)
        if (!((RELEASE_APK.matches(url) && !url.contains("..")) || (debuggable && url.startsWith("http://")))) { tell("error", message = "Not a download address."); return }
        busy = true
        Thread({
            try {
                tell("downloading", 0)
                val part = File(file.path + ".part")
                var address = url
                var conn: HttpURLConnection
                var hops = 0
                while (true) {   // GitHub sends the file from another host: follow it there
                    conn = (URL(address).openConnection() as HttpURLConnection).apply {
                        instanceFollowRedirects = false
                        connectTimeout = 15_000
                        readTimeout = 30_000
                        setRequestProperty("User-Agent", "AG-Horizon-TV")
                        setRequestProperty("Accept", "application/octet-stream")
                    }
                    val code = conn.responseCode
                    if (code in 300..399 && hops++ < 5) {
                        val next = conn.getHeaderField("Location") ?: throw IOException("The download led nowhere.")
                        conn.disconnect()
                        address = URL(URL(address), next).toString()
                        if (!(address.startsWith("https://") || (debuggable && address.startsWith("http://")))) throw IOException("The download led to an unsafe address.")
                        continue
                    }
                    if (code !in 200..299) throw IOException("The download failed (HTTP $code).")
                    break
                }
                val total = conn.contentLengthLong
                conn.inputStream.use { input ->
                    part.outputStream().use { out ->
                        val buf = ByteArray(64 * 1024)
                        var done = 0L
                        var shown = 0
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            done += n
                            val pct = if (total > 0) (done * 100 / total).toInt() else 0
                            if (pct != shown) { shown = pct; tell("downloading", pct) }
                        }
                        if (total > 0 && done != total) throw IOException("The download was cut off.")
                    }
                }
                file.delete()
                if (!part.renameTo(file)) throw IOException("The file could not be saved.")
                tell("ready", 100)
            } catch (e: Exception) {
                Log.w(TAG, "update download failed", e)
                tell("error", message = e.message ?: e.toString())
            } finally {
                busy = false
            }
        }, "update-download").start()
    }

    /**
     * Installs the downloaded file. False when there is none. Android closes the app when it installs it: silently,
     * or after its "Update?" where it asks.
     */
    fun install(): Boolean {
        if (!file.exists()) return false
        if (installing) return true
        installing = true
        installOnLeave = false
        listen()
        Thread({
            try {
                val pi = activity.packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                    setAppPackageName(activity.packageName)
                    setSize(file.length())
                    if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                }
                val id = pi.createSession(params)
                pi.openSession(id).use { session ->
                    file.inputStream().use { input ->
                        session.openWrite("base.apk", 0, file.length()).use { out ->
                            input.copyTo(out, 64 * 1024)
                            session.fsync(out)
                        }
                    }
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                    val done = PendingIntent.getBroadcast(activity, 0, Intent(ACTION).setPackage(activity.packageName), flags)
                    session.commit(done.intentSender)
                }
            } catch (e: Exception) {
                Log.w(TAG, "install failed", e)
                installing = false
                tell("error", message = e.message ?: e.toString())
            }
        }, "update-install").start()
        return true
    }

    /** Back on screen: Android's "Update?" that came while the app was away. */
    fun resumed() {
        val c = confirm ?: return
        confirm = null
        try { activity.startActivity(c) } catch (e: Exception) { Log.w(TAG, "confirm failed", e) }
    }

    private var listening = false
    private fun listen() {
        if (listening) return
        listening = true
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        // Android asks first: its "Update?" (the app is closed once it is installed)
                        @Suppress("DEPRECATION")
                        val ask = (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                            else intent.getParcelableExtra(Intent.EXTRA_INTENT)) ?: return
                        ask.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        if (activity.hasWindowFocus()) { try { activity.startActivity(ask) } catch (e: Exception) { confirm = ask } } else confirm = ask
                    }
                    PackageInstaller.STATUS_SUCCESS -> installing = false   // (this one usually isn't heard: the app is replaced)
                    else -> {
                        installing = false
                        val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                        // "Update?" answered with Cancel: no error, the download stays ready
                        if (status == PackageInstaller.STATUS_FAILURE_ABORTED) tell("ready", 100)
                        else tell("error", message = msg ?: "Android could not install the update ($status).")
                    }
                }
            }
        }
        val filter = IntentFilter(ACTION)
        if (Build.VERSION.SDK_INT >= 33) activity.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else activity.registerReceiver(receiver, filter)
    }

    private fun tell(state: String, percent: Int = 0, message: String = "") {
        emit(JSONObject().put("state", state).put("percent", percent).put("message", message))
    }

    companion object {
        private const val TAG = "AGHorizon"
        private const val ACTION = "app.aghorizon.tv.UPDATE_INSTALLED"
        /** A release's APK: <tag>/<file>.apk under this app's releases, in plain characters only (no "%2e%2e" or "\\"; ".." is checked apart). */
        private val RELEASE_APK = Regex("""^https://github\.com/Andreas-Graesmo/AGHorizon/releases/download/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\.apk$""")
    }
}

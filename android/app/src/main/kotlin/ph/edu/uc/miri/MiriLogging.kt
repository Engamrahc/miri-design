package ph.edu.uc.miri

import android.content.Context
import android.content.pm.ApplicationInfo

/**
 * MIRI-LOG-01 - one switch for every Kotlin log line MIRI emits.
 *
 * WHY THIS EXISTS
 * MiriSurface logged every foreground package and MiriContent logged every
 * extraction, at Log.i, unconditionally. On a privacy-first thesis, anyone
 * running `adb logcat` during the demo saw a live browsing trail. Dart is
 * already safe (debugPrint compiles out in release); Kotlin was not.
 *
 * Derived from the manifest debuggable flag rather than BuildConfig, because
 * BuildConfig generation is off by default under AGP 8 and this must not
 * depend on a gradle setting to compile.
 */
object MiriLogging {

    @Volatile
    var verbose: Boolean = false
        private set

    fun initFrom(context: Context) {
        verbose = try {
            (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        } catch (e: Exception) {
            false
        }
    }
}


/**
 * MIRI-LOG-01 - the single logging entry point for MIRI's Kotlin layer.
 *
 * Named `Log` on purpose. Files that drop `import android.util.Log` resolve
 * every existing Log.i / Log.v / Log.w call site to this object instead, with
 * no call-site edits and no import. Files that keep the android import are
 * untouched, because an explicit import outranks a package-level declaration.
 *
 * Patch 15 tried this as a `private object Log` in each file. That does not
 * compile: top-level `private` does not remove a declaration from the package
 * namespace, so two files declaring it in ph.edu.uc.miri is a redeclaration.
 * One shared internal object is the version that works.
 *
 * Warnings and errors are gated too. The whole point is that a release build
 * emits nothing: MiriSurface logged every foreground package and MiriContent
 * logged every extraction, which on a privacy-first thesis meant anyone
 * running `adb logcat` during the demo saw a live browsing trail.
 */
internal object Log {

    fun v(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.v(tag, msg)
    }

    fun d(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.d(tag, msg)
    }

    fun i(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.i(tag, msg)
    }

    fun w(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.w(tag, msg)
    }

    fun w(tag: String, msg: String, tr: Throwable) {
        if (MiriLogging.verbose) android.util.Log.w(tag, msg, tr)
    }

    fun e(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.e(tag, msg)
    }

    fun e(tag: String, msg: String, tr: Throwable) {
        if (MiriLogging.verbose) android.util.Log.e(tag, msg, tr)
    }
}
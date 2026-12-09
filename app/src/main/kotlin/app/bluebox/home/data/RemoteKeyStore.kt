package app.bluebox.home.data

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.InputDevice
import android.view.KeyEvent
import app.bluebox.home.logic.KeyPress
import app.bluebox.home.logic.LearnedKey
import app.bluebox.home.logic.RemoteKeys

/**
 * The buttons the box has seen, shared by [RemoteKeyService] and the «Кнопки пульта» screen (one process).
 * Kept in memory and written to prefs a moment after the last press, so holding a D-pad key costs no disk writes.
 *
 * A learning session ([learning] != null) is the only time a key is consumed: the screen gets every press, even Home.
 */
object RemoteKeyStore {
    private const val FILE = "remote_keys"
    private const val KEY = "learned"
    private const val FLUSH_MS = 1500L

    private val main = Handler(Looper.getMainLooper())
    private var loaded: List<LearnedKey>? = null
    private var appContext: Context? = null
    private val flush = Runnable { save() }

    /** Called on the main thread after every recorded press: (press, button after the update, new button?). */
    @Volatile var listener: ((KeyPress, LearnedKey, Boolean) -> Unit)? = null

    /** Set by the screen while it learns: receives raw events (down and up) from the service; null = pass everything. */
    @Volatile var learning: ((KeyEvent, Boolean) -> Unit)? = null

    /** True while the accessibility service is connected: then the screen leaves recording to it (no double counts). */
    @Volatile var serviceConnected = false

    fun all(c: Context): List<LearnedKey> {
        loaded?.let { return it }
        appContext = c.applicationContext
        return RemoteKeys.decode(prefs(c).getString(KEY, null)).also { loaded = it }
    }

    /**
     * Records one finished press (key-up of [up], whose key-down carried [repeats]). Main thread only.
     * Returns the button after the update.
     */
    fun record(c: Context, up: KeyEvent, repeats: Int): LearnedKey {
        val press = KeyPress(
            keyCode = up.keyCode, scanCode = up.scanCode,
            systemName = KeyEvent.keyCodeToString(up.keyCode).removePrefix("KEYCODE_"),
            device = deviceName(up.deviceId), atMs = System.currentTimeMillis(),
            held = RemoteKeys.isHold(up.downTime, up.eventTime, repeats) || (up.flags and KeyEvent.FLAG_LONG_PRESS) != 0,
        )
        val before = all(c)
        val isNew = before.none { it.id == RemoteKeys.id(press.keyCode, press.scanCode) }
        val after = RemoteKeys.record(before, press)
        loaded = after
        main.removeCallbacks(flush); main.postDelayed(flush, FLUSH_MS)
        val key = after.first { it.id == RemoteKeys.id(press.keyCode, press.scanCode) }
        listener?.invoke(press, key, isNew)
        return key
    }

    fun remove(c: Context, id: String) { loaded = all(c).filter { it.id != id }; save() }

    fun clear(c: Context) { loaded = emptyList(); save() }

    private fun save() {
        val c = appContext ?: return
        prefs(c).edit().putString(KEY, RemoteKeys.encode(loaded.orEmpty())).apply()
    }

    private fun prefs(c: Context) = c.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    /** "Virtual" for injected keys (adb input), else the remote's name as the system knows it. */
    fun deviceName(id: Int): String = runCatching { InputDevice.getDevice(id)?.name }.getOrNull().orEmpty()
}

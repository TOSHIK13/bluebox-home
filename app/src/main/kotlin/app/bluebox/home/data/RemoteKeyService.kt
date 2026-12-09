package app.bluebox.home.data

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Context
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import android.view.accessibility.AccessibilityEvent

/**
 * Accessibility service «Кнопки пульта» (docs/remote-keys.md): sees every remote key before apps do, including the
 * ones an activity never gets (Home, «Все приложения»). Stage 1 only recognizes: it records which buttons exist and
 * passes every key on unchanged; the one exception is a learning session on the «Кнопки пульта» screen, which takes
 * the keys itself (so Home does not leave the screen while it is being learned).
 */
class RemoteKeyService : AccessibilityService() {
    /** Repeat count of the key-down per key code, read again at key-up (the up event carries none). */
    private val repeats = HashMap<Int, Int>()

    override fun onServiceConnected() {
        RemoteKeyStore.serviceConnected = true
        Log.i(TAG, "connected")
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        RemoteKeyStore.serviceConnected = false
        RemoteKeyStore.learning = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() { RemoteKeyStore.serviceConnected = false; super.onDestroy() }

    override fun onKeyEvent(event: KeyEvent): Boolean {
        // never let a failure here eat keys: any exception means "pass it on"
        return runCatching {
            val down = event.action == KeyEvent.ACTION_DOWN
            if (down) repeats[event.keyCode] = event.repeatCount
            val learn = RemoteKeyStore.learning
            // a press counts at key-up, and only when its key-down was seen too (as Key Mapper does)
            val r = if (event.action == KeyEvent.ACTION_UP) repeats.remove(event.keyCode) else null
            if (r != null) {
                val k = RemoteKeyStore.record(this, event, r)
                if (learn != null || k.presses == 1) Log.i(TAG, "key ${event.keyCode} scan=${event.scanCode} dev=${k.devices.firstOrNull()} hold=${k.canHold} new=${k.presses == 1}")
            }
            if (learn != null) { learn(event, true); true } else false
        }.onFailure { Log.w(TAG, "key ${event.keyCode} failed", it) }.getOrDefault(false)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    companion object {
        private const val TAG = "BBHomeKeys"

        fun enabled(c: Context): Boolean {
            val flat = Settings.Secure.getString(c.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES).orEmpty()
            val me = ComponentName(c, RemoteKeyService::class.java)
            return flat.split(':').any { ComponentName.unflattenFromString(it) == me }
        }
    }
}

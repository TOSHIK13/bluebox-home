package app.bluebox.home

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import app.bluebox.home.data.Apps
import app.bluebox.home.data.RemoteKeyService
import app.bluebox.home.data.RemoteKeyStore
import app.bluebox.home.logic.KeyPress
import app.bluebox.home.logic.LearnedKey
import app.bluebox.home.logic.Reach
import app.bluebox.home.logic.RemoteKeys

/**
 * Settings → «Кнопки пульта» (docs/remote-keys.md, stage 1: recognition and learning).
 *
 * List mode: the buttons the box has seen, grouped (Навигация, Системные, Медиа…), each with what the system tells
 * about it (code, scan code, remote, can it be held). Any press updates the list live.
 * Learning mode: every press goes to a big card ("new" / "already known"); nothing else reacts, even Home when the
 * service is on. Leaves after [IDLE_MS] without presses, by holding Back, or when the screen loses focus.
 */
class RemoteKeysActivity : Activity() {
    private lateinit var apps: Apps
    private lateinit var list: LinearLayout
    private lateinit var help: TextView
    private val main = Handler(Looper.getMainLooper())
    private var focusIndex = 0

    /** Sub-line of each button row by id: a press updates its counters without rebuilding the list. */
    private val subs = HashMap<String, TextView>()
    private var lastLine: TextView? = null
    private var lastText: String? = null

    // learning session
    private var learning = false
    private var lastPressAt = 0L
    private val sessionIds = LinkedHashSet<String>()
    private val sessionNew = HashSet<String>()
    private var card: LearnCard? = null
    private val tick = object : Runnable {
        override fun run() {
            if (!learning) return
            val left = IDLE_MS - (System.currentTimeMillis() - lastPressAt)
            if (left <= 0) { stopLearning(); return }
            card?.countdown?.text = getString(R.string.keys_learn_countdown, ((left + 999) / 1000).toInt())
            main.postDelayed(this, 250)
        }
    }

    /** Repeat count of each key-down, read at key-up, for presses the activity records itself (service off). */
    private val repeats = HashMap<Int, Int>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        apps = Apps(this)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(Color.parseColor("#0f161b"))
            setPadding(dp(Tok.SAFE_X), dp(Tok.SAFE_Y), dp(Tok.SAFE_X), dp(Tok.SAFE_Y))
        }
        val left = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(0, 0, dp(24), 0) }
        left.addView(label(getString(R.string.keys_title), 26, bold = true))
        left.addView(space(0, 8))
        help = label(getString(R.string.keys_help), 14, Tok.text56)
        left.addView(help)
        root.addView(left, lp(dp(300), -1))
        list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(ScrollView(this).apply { isVerticalScrollBarEnabled = false; addView(list) }, lp(0, -1, 1f))
        setContentView(root)
    }

    override fun onResume() {
        super.onResume()
        RemoteKeyStore.listener = ::onPress
        render()
    }

    override fun onPause() {
        stopLearning(rerender = false)
        RemoteKeyStore.listener = null
        super.onPause()
    }

    /**
     * Without the service the activity records presses itself (all but Home and the few the system keeps).
     * In learning mode it takes every key; Back held for [EXIT_HOLD_MS] leaves.
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val selfRecord = !RemoteKeyStore.serviceConnected
        if (event.action == KeyEvent.ACTION_DOWN) repeats[event.keyCode] = event.repeatCount
        val r = if (event.action == KeyEvent.ACTION_UP) repeats.remove(event.keyCode) else null
        if (r != null && selfRecord) RemoteKeyStore.record(this, event, r)
        if (learning) { learnKey(event); return true }
        return super.dispatchKeyEvent(event)
    }

    // ---- learning

    private fun startLearning() {
        learning = true
        sessionIds.clear(); sessionNew.clear()
        lastPressAt = System.currentTimeMillis()
        // the OK that started learning is still held: its key-up must not count as the first learned button
        swallowUp = KeyEvent.KEYCODE_DPAD_CENTER
        if (RemoteKeyStore.serviceConnected) RemoteKeyStore.learning = { e, _ -> learnKey(e) }
        render()
        main.post(tick)
    }

    private var swallowUp = 0

    private fun stopLearning(rerender: Boolean = true) {
        if (!learning) return
        learning = false
        RemoteKeyStore.learning = null
        main.removeCallbacks(tick)
        card = null
        if (rerender) render()
    }

    /** Keys during learning (from the service or the activity): watch for "hold Back to leave". */
    private fun learnKey(e: KeyEvent) {
        if (e.keyCode == KeyEvent.KEYCODE_BACK && e.action == KeyEvent.ACTION_DOWN && e.repeatCount > 0 &&
            e.eventTime - e.downTime >= EXIT_HOLD_MS) {
            main.post { stopLearning() }
        }
    }

    private fun onPress(p: KeyPress, k: LearnedKey, isNew: Boolean) {
        if (learning) {
            if (swallowUp != 0 && p.keyCode == swallowUp && System.currentTimeMillis() - lastPressAt < 2000) { swallowUp = 0; return }
            swallowUp = 0
            lastPressAt = System.currentTimeMillis()
            if (sessionIds.isEmpty() || sessionIds.last() != k.id) { sessionIds.remove(k.id); sessionIds.add(k.id) }
            if (isNew) sessionNew += k.id
            showCard(k, p, isNew)
            return
        }
        lastText = pressLine(k, p)
        lastLine?.text = lastText
        val sub = subs[k.id]
        if (sub != null) sub.text = info(k) else render()
    }

    // ---- list mode

    private fun render() {
        val keep = list.focusedChild?.let { list.indexOfChild(it) }?.takeIf { it >= 0 } ?: focusIndex
        list.removeAllViews(); subs.clear(); lastLine = null
        if (learning) { renderLearning(); return }
        help.text = getString(R.string.keys_help)

        val on = RemoteKeyService.enabled(this)
        section(getString(R.string.keys_sec_recognition), first = true)
        row(getString(R.string.keys_service), getString(if (on) R.string.keys_service_on_hint else R.string.keys_service_off_hint),
            getString(if (on) R.string.on else R.string.off)) { apps.accessibility() }
        row(getString(R.string.keys_learn), getString(R.string.keys_learn_hint), null) { startLearning() }
        lastLine = label(lastText ?: getString(R.string.keys_last_none), 13, Tok.text56).apply { setPadding(dp(4), dp(6), 0, 0); maxLines = 2 }
        list.addView(lastLine)

        val all = RemoteKeyStore.all(this)
        if (all.isEmpty()) {
            section(getString(R.string.keys_sec_found, 0))
            list.addView(label(getString(R.string.keys_empty), 14, Tok.text56).apply { setPadding(dp(4), 0, 0, 0) })
        }
        RemoteKeys.arrange(all).forEach { (g, keys) ->
            section("${g.title} · ${keys.size}")
            keys.forEach { k ->
                val sub = label(info(k), 12, Tok.text56).apply { maxLines = 4 }
                subs[k.id] = sub
                row(RemoteKeys.name(k), null, getString(R.string.keys_action_default), sub = sub) { details(k.id) }
            }
        }
        if (all.isNotEmpty()) {
            section(getString(R.string.keys_sec_list))
            row(getString(R.string.keys_clear), getString(R.string.keys_clear_hint, all.size), null) {
                AlertDialog.Builder(this).setTitle(R.string.keys_clear)
                    .setMessage(getString(R.string.keys_clear_confirm, all.size))
                    .setPositiveButton(R.string.keys_clear) { _, _ -> RemoteKeyStore.clear(this); render() }
                    .setNegativeButton(android.R.string.cancel, null).show()
            }
        }
        list.addView(space(0, 24))
        val target = list.getChildAt(keep.coerceIn(0, list.childCount - 1))
        (if (target?.isFocusable == true) target else (0 until list.childCount).map { list.getChildAt(it) }.firstOrNull { it.isFocusable })?.requestFocus()
    }

    /** "PROG_RED · код 183 · скан 0x18E · пульт «G20S» · нажатий 12 · держится" + where it can be caught. */
    private fun info(k: LearnedKey): String = buildString {
        if (k.systemName.isNotEmpty()) append(k.systemName).append(" · ")
        append("код ${k.keyCode}")
        if (k.scanCode != 0) append(" · скан 0x%X".format(k.scanCode))
        append(" · нажатий ${k.presses}")
        if (k.canHold) append(" · умеет долгое нажатие")
        k.devices.firstOrNull()?.let { append("\n").append(getString(R.string.keys_from, k.devices.joinToString(", ") { d -> "«$d»" })) }
        when {
            RemoteKeys.reach(k.keyCode) == Reach.SystemOnly -> append("\n").append(getString(R.string.keys_reach_system))
            RemoteKeys.reach(k.keyCode) == Reach.ServiceOnly -> append("\n").append(getString(R.string.keys_reach_service))
        }
    }

    private fun pressLine(k: LearnedKey, p: KeyPress): String =
        getString(R.string.keys_last, RemoteKeys.name(k), k.keyCode, if (p.held) getString(R.string.keys_held) else "")

    private fun details(id: String) {
        val k = RemoteKeyStore.all(this).firstOrNull { it.id == id } ?: return
        val fmt = java.text.SimpleDateFormat("d MMM, HH:mm", java.util.Locale("ru"))
        val msg = info(k) + "\n\n" + getString(R.string.keys_seen, fmt.format(java.util.Date(k.firstSeen)), fmt.format(java.util.Date(k.lastSeen))) +
            "\n\n" + getString(R.string.keys_action_later)
        AlertDialog.Builder(this).setTitle(RemoteKeys.name(k)).setMessage(msg)
            .setPositiveButton(android.R.string.ok, null)
            .setNegativeButton(R.string.keys_forget) { _, _ -> RemoteKeyStore.remove(this, id); render() }
            .show()
    }

    // ---- learning mode

    private class LearnCard(val name: TextView, val meta: TextView, val badge: TextView, val countdown: TextView, val session: TextView)

    private fun renderLearning() {
        help.text = getString(R.string.keys_learn_help)
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(32), dp(28), dp(32), dp(28))
            background = rounded(Tok.surface, dp(14).toFloat())
        }
        val title = label(getString(R.string.keys_learn_prompt), 22, bold = true)
        val countdown = label("", 13, Tok.text56)
        val badge = label("", 12, Tok.accentSoft, bold = true)
        val name = label("…", 40, bold = true)
        val meta = label(getString(R.string.keys_learn_waiting), 14, Tok.text72).apply { maxLines = 4 }
        box.addView(title); box.addView(space(0, 6)); box.addView(countdown); box.addView(space(0, 26))
        box.addView(badge); box.addView(space(0, 6)); box.addView(name); box.addView(space(0, 10)); box.addView(meta)
        list.addView(box, lp(-1, -2))
        val session = label("", 13, Tok.text56).apply { setPadding(dp(4), dp(14), 0, 0); maxLines = 6 }
        list.addView(session)
        if (!RemoteKeyStore.serviceConnected) {
            list.addView(label(getString(R.string.keys_learn_no_service), 13, Tok.warn).apply { setPadding(dp(4), dp(10), 0, 0); maxLines = 4 })
        }
        card = LearnCard(name, meta, badge, countdown, session)
        countdown.text = getString(R.string.keys_learn_countdown, (IDLE_MS / 1000).toInt())
    }

    private fun showCard(k: LearnedKey, p: KeyPress, isNew: Boolean) {
        val c = card ?: return
        c.name.text = RemoteKeys.name(k)
        c.badge.text = if (isNew) getString(R.string.keys_badge_new) else getString(R.string.keys_badge_known, k.presses)
        c.badge.setTextColor(if (isNew) Tok.ok else Tok.accentSoft)
        c.meta.text = (if (p.held) getString(R.string.keys_held_long) + "\n" else "") + info(k)
        val names = sessionIds.mapNotNull { id -> RemoteKeyStore.all(this).firstOrNull { it.id == id } }.map { RemoteKeys.name(it) }
        c.session.text = getString(R.string.keys_learn_session, sessionIds.size, sessionNew.size) + "\n" + names.joinToString(" · ")
    }

    // ---- rows (same look as Settings)

    private fun section(title: String, first: Boolean = false) {
        if (!first) list.addView(space(0, 22))
        list.addView(label(title.uppercase(), 12, Tok.accentSoft, bold = true).apply { setPadding(dp(4), 0, 0, dp(8)) })
    }

    private fun row(title: String, hint: String?, value: String?, sub: TextView? = null, onClick: () -> Unit): View {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(12))
            minimumHeight = dp(56)
            plate(10)
            setOnClickListener { focusIndex = list.indexOfChild(this); onClick() }
        }
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val t = label(title, 16, bold = true)
        col.addView(t)
        val s = sub ?: hint?.let { label(it, 12, Tok.text56).apply { maxLines = 4 } }
        if (s != null) { col.addView(space(0, 3)); col.addView(s) }
        box.addView(col, lp(0, -2, 1f))
        val right = label(value ?: "›", if (value != null) 14 else 22, Tok.text72, bold = value != null).apply { setPadding(dp(16), 0, 0, 0) }
        box.addView(right)
        box.flipTexts(listOf(t, right), listOfNotNull(s))
        list.addView(box, lp(-1, -2).apply { bottomMargin = dp(6) })
        return box
    }

    companion object {
        const val IDLE_MS = 10_000L
        const val EXIT_HOLD_MS = 1_500L
    }
}

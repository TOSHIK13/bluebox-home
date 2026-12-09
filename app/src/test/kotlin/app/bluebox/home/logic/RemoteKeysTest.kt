package app.bluebox.home.logic

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class RemoteKeysTest {
    private fun p(code: Int, scan: Int = 0, dev: String = "Remote", at: Long = 1, held: Boolean = false, sys: String = "") =
        KeyPress(code, scan, sys, dev, at, held)

    @Test fun `known codes get russian names, unknown ones the system name, codeless ones the scan code`() {
        assertEquals("Красная", RemoteKeys.name(183, 0, "KEYCODE_PROG_RED"))
        assertEquals("Домой", RemoteKeys.name(RemoteKeys.HOME, 102, "KEYCODE_HOME"))
        assertEquals("Media sleep", RemoteKeys.name(999, 0, "KEYCODE_MEDIA_SLEEP"))
        assertEquals("Кнопка 999", RemoteKeys.name(999, 0, "999"))
        assertEquals("Кнопка без кода (скан 428)", RemoteKeys.name(0, 428, "KEYCODE_UNKNOWN"))
    }

    @Test fun `groups and reach`() {
        assertEquals(KeyGroup.Navigation, RemoteKeys.group(RemoteKeys.BACK))
        assertEquals(KeyGroup.Digits, RemoteKeys.group(12))
        assertEquals(KeyGroup.Apps, RemoteKeys.group(0))
        assertEquals(KeyGroup.Other, RemoteKeys.group(999))
        assertEquals(Reach.ServiceOnly, RemoteKeys.reach(RemoteKeys.HOME))
        assertEquals(Reach.SystemOnly, RemoteKeys.reach(26))
        assertEquals(Reach.Normal, RemoteKeys.reach(183))
        assertTrue(RemoteKeys.isNavigation(RemoteKeys.DPAD_CENTER))
        assertFalse(RemoteKeys.isNavigation(RemoteKeys.HOME))
    }

    @Test fun `first press adds a button, next presses update it`() {
        var list = RemoteKeys.record(emptyList(), p(183, 0x18e, at = 10, sys = "PROG_RED"))
        list = RemoteKeys.record(list, p(183, 0x18e, at = 20, held = true))
        assertEquals(1, list.size)
        val k = list[0]
        assertEquals(2, k.presses); assertEquals(10, k.firstSeen); assertEquals(20, k.lastSeen)
        assertTrue(k.canHold); assertEquals("PROG_RED", k.systemName)
    }

    @Test fun `one code from two remotes is one button listing both, newest first, at most three`() {
        var list = RemoteKeys.record(emptyList(), p(85, dev = "A"))
        listOf("B", "A", "C", "D").forEach { list = RemoteKeys.record(list, p(85, dev = it)) }
        assertEquals(listOf("D", "C", "A"), list.single().devices)
    }

    @Test fun `codeless buttons are told apart by scan code`() {
        var list = RemoteKeys.record(emptyList(), p(0, 428))
        list = RemoteKeys.record(list, p(0, 429))
        assertEquals(listOf("s428", "s429"), list.map { it.id })
    }

    @Test fun `arrange keeps group order and sorts by code inside`() {
        var list = emptyList<LearnedKey>()
        listOf(186, 20, 19, 3, 8, 7).forEach { list = RemoteKeys.record(list, p(it)) }
        val a = RemoteKeys.arrange(list)
        assertEquals(listOf(KeyGroup.Navigation, KeyGroup.System, KeyGroup.Color, KeyGroup.Digits), a.map { it.first })
        assertEquals(listOf(19, 20), a[0].second.map { it.keyCode })
        assertEquals(listOf(7, 8), a[3].second.map { it.keyCode })
    }

    @Test fun `hold is a repeat or a long enough press`() {
        assertTrue(RemoteKeys.isHold(0, 100, repeats = 1))
        assertTrue(RemoteKeys.isHold(0, 600, repeats = 0))
        assertFalse(RemoteKeys.isHold(0, 200, repeats = 0))
    }

    @Test fun `encode and decode round-trip, tabs in names do not break lines, junk lines are dropped`() {
        var list = RemoteKeys.record(emptyList(), p(183, 5, dev = "Remote\tG20", at = 7, held = true, sys = "PROG_RED"))
        list = RemoteKeys.record(list, p(0, 428, dev = ""))
        val back = RemoteKeys.decode(RemoteKeys.encode(list) + "\ngarbage\n")
        assertEquals(list.map { it.copy(devices = it.devices.map { d -> d.replace('\t', ' ') }) }, back)
        assertEquals(emptyList(), RemoteKeys.decode(null))
    }
}

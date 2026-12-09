package app.bluebox.home.logic

/**
 * Remote buttons the box has seen (docs/remote-keys.md). Pure Kotlin: the Android side hands in plain numbers from
 * KeyEvent / InputDevice, so names, groups, merging and storage are unit-tested.
 *
 * A button is identified by its key code; a button the system maps to no key code (KEYCODE_UNKNOWN = 0) by its scan
 * code. One code pressed on two remotes is one button: the remotes are listed on it.
 */
data class LearnedKey(
    val keyCode: Int,
    val scanCode: Int,
    /** System name without the prefix, e.g. "PROG_RED" (from KeyEvent.keyCodeToString); empty when not known. */
    val systemName: String,
    val presses: Int,
    val firstSeen: Long,
    val lastSeen: Long,
    /** Seen held long enough to send repeats or a long-press flag: the button can carry a separate long-press action. */
    val canHold: Boolean,
    /** Names of the input devices it came from, most recent first (at most [RemoteKeys.MAX_DEVICES]). */
    val devices: List<String>,
) {
    val id: String get() = RemoteKeys.id(keyCode, scanCode)
}

/** One key press as the recognizer saw it, already reduced to plain values. */
data class KeyPress(
    val keyCode: Int,
    val scanCode: Int,
    val systemName: String,
    val device: String,
    val atMs: Long,
    val held: Boolean,
)

enum class KeyGroup(val title: String) {
    Navigation("Навигация"),
    System("Системные"),
    Media("Медиа"),
    Volume("Звук и каналы"),
    Color("Цветные"),
    Digits("Цифры"),
    Apps("Кнопки приложений"),
    Other("Другие"),
}

/** Whether an app can ever get this button: Power and the Assistant are taken by the system before any app. */
enum class Reach { Normal, ServiceOnly, SystemOnly }

object RemoteKeys {
    const val MAX_DEVICES = 3
    const val HOLD_MS = 500L

    // KeyEvent codes (android.view.KeyEvent), copied as numbers so this file stays plain Kotlin.
    const val HOME = 3
    const val BACK = 4
    const val DPAD_UP = 19
    const val DPAD_DOWN = 20
    const val DPAD_LEFT = 21
    const val DPAD_RIGHT = 22
    const val DPAD_CENTER = 23
    const val ENTER = 66
    const val ALL_APPS = 284

    private class Known(val name: String, val group: KeyGroup, val reach: Reach = Reach.Normal)

    private val known: Map<Int, Known> = buildMap {
        put(DPAD_UP, Known("Вверх", KeyGroup.Navigation)); put(DPAD_DOWN, Known("Вниз", KeyGroup.Navigation))
        put(DPAD_LEFT, Known("Влево", KeyGroup.Navigation)); put(DPAD_RIGHT, Known("Вправо", KeyGroup.Navigation))
        put(DPAD_CENTER, Known("OK", KeyGroup.Navigation)); put(ENTER, Known("OK (Enter)", KeyGroup.Navigation))
        put(160, Known("OK (Enter цифрового блока)", KeyGroup.Navigation))
        put(BACK, Known("Назад", KeyGroup.Navigation)); put(111, Known("Esc", KeyGroup.Navigation))

        put(HOME, Known("Домой", KeyGroup.System, Reach.ServiceOnly))
        put(ALL_APPS, Known("Все приложения", KeyGroup.System, Reach.ServiceOnly))
        put(82, Known("Меню", KeyGroup.System)); put(176, Known("Настройки", KeyGroup.System))
        put(178, Known("Источник (Input)", KeyGroup.System)); put(172, Known("Гид (Guide)", KeyGroup.System))
        put(170, Known("ТВ", KeyGroup.System)); put(165, Known("Инфо", KeyGroup.System))
        put(84, Known("Поиск", KeyGroup.System)); put(171, Known("Окно", KeyGroup.System))
        put(175, Known("Субтитры", KeyGroup.System)); put(225, Known("Сопряжение", KeyGroup.System))
        put(26, Known("Питание", KeyGroup.System, Reach.SystemOnly)); put(177, Known("Питание ТВ", KeyGroup.System, Reach.SystemOnly))
        put(223, Known("Сон", KeyGroup.System, Reach.SystemOnly)); put(224, Known("Пробуждение", KeyGroup.System, Reach.SystemOnly))
        put(219, Known("Ассистент", KeyGroup.System, Reach.SystemOnly)); put(231, Known("Голосовой ассистент", KeyGroup.System, Reach.SystemOnly))
        put(243, Known("HDMI 1", KeyGroup.System)); put(244, Known("HDMI 2", KeyGroup.System))
        put(245, Known("HDMI 3", KeyGroup.System)); put(246, Known("HDMI 4", KeyGroup.System))

        put(85, Known("Пуск/пауза", KeyGroup.Media)); put(126, Known("Пуск", KeyGroup.Media)); put(127, Known("Пауза", KeyGroup.Media))
        put(86, Known("Стоп", KeyGroup.Media)); put(87, Known("Следующий", KeyGroup.Media)); put(88, Known("Предыдущий", KeyGroup.Media))
        put(89, Known("Перемотка назад", KeyGroup.Media)); put(90, Known("Перемотка вперёд", KeyGroup.Media))
        put(130, Known("Запись", KeyGroup.Media)); put(222, Known("Звуковая дорожка", KeyGroup.Media))
        put(226, Known("Меню диска", KeyGroup.Media)); put(173, Known("Записи (DVR)", KeyGroup.Media))
        put(174, Known("Закладка", KeyGroup.Media))

        put(24, Known("Громче", KeyGroup.Volume)); put(25, Known("Тише", KeyGroup.Volume))
        put(164, Known("Без звука", KeyGroup.Volume)); put(91, Known("Микрофон выкл.", KeyGroup.Volume))
        put(166, Known("Канал +", KeyGroup.Volume)); put(167, Known("Канал −", KeyGroup.Volume))
        put(229, Known("Предыдущий канал", KeyGroup.Volume))

        put(183, Known("Красная", KeyGroup.Color)); put(184, Known("Зелёная", KeyGroup.Color))
        put(185, Known("Жёлтая", KeyGroup.Color)); put(186, Known("Синяя", KeyGroup.Color))

        for (d in 0..9) put(7 + d, Known("Цифра $d", KeyGroup.Digits))

        for (n in 1..8) put(288 + n, Known("Видео-приложение $n", KeyGroup.Apps))
        for (n in 1..4) put(296 + n, Known("Избранное приложение $n", KeyGroup.Apps))
        for (n in 1..4) put(300 + n, Known("Демо-приложение $n", KeyGroup.Apps))
        put(286, Known("Нравится", KeyGroup.Apps)); put(287, Known("Не нравится", KeyGroup.Apps))
        for (n in 1..16) put(187 + n, Known("Кнопка $n", KeyGroup.Apps))
        for (n in 1..12) put(130 + n, Known("F$n", KeyGroup.Apps))
    }

    fun id(keyCode: Int, scanCode: Int): String = if (keyCode != 0) "k$keyCode" else "s$scanCode"

    /** Russian name of a button: from the table, else the system name, else the scan code. */
    fun name(keyCode: Int, scanCode: Int, systemName: String): String =
        known[keyCode]?.name
            ?: systemName.removePrefix("KEYCODE_").takeIf { it.isNotBlank() && keyCode != 0 && !it.all(Char::isDigit) }
                ?.replace('_', ' ')?.lowercase()?.replaceFirstChar { it.uppercase() }
            ?: if (keyCode == 0) "Кнопка без кода (скан $scanCode)" else "Кнопка $keyCode"

    fun name(k: LearnedKey): String = name(k.keyCode, k.scanCode, k.systemName)

    fun group(keyCode: Int): KeyGroup = known[keyCode]?.group ?: if (keyCode == 0) KeyGroup.Apps else KeyGroup.Other

    fun reach(keyCode: Int): Reach = known[keyCode]?.reach ?: Reach.Normal

    /** Keys that move focus or confirm: never consumed outside a learning session (no way to get stuck). */
    fun isNavigation(keyCode: Int): Boolean = group(keyCode) == KeyGroup.Navigation

    /** Adds the press to [list] (new button or update of a known one); the most recent device goes first. */
    fun record(list: List<LearnedKey>, p: KeyPress): List<LearnedKey> {
        val id = id(p.keyCode, p.scanCode)
        val old = list.firstOrNull { it.id == id }
        val dev = p.device.trim()
        val next = if (old == null) LearnedKey(
            keyCode = p.keyCode, scanCode = p.scanCode, systemName = clean(p.systemName), presses = 1,
            firstSeen = p.atMs, lastSeen = p.atMs, canHold = p.held,
            devices = listOfNotNull(dev.takeIf { it.isNotEmpty() }),
        ) else old.copy(
            scanCode = if (old.scanCode == 0) p.scanCode else old.scanCode,
            systemName = old.systemName.ifEmpty { clean(p.systemName) },
            presses = old.presses + 1, lastSeen = maxOf(old.lastSeen, p.atMs), canHold = old.canHold || p.held,
            devices = if (dev.isEmpty()) old.devices else (listOf(dev) + old.devices.filter { it != dev }).take(MAX_DEVICES),
        )
        return if (old == null) list + next else list.map { if (it.id == id) next else it }
    }

    /** Groups in [KeyGroup] order; inside a group by key code (so «Цифра 0…9», «Вверх, Вниз…» read naturally). */
    fun arrange(list: List<LearnedKey>): List<Pair<KeyGroup, List<LearnedKey>>> =
        list.groupBy { group(it.keyCode) }.toSortedMap(compareBy { it.ordinal })
            .map { (g, ks) -> g to ks.sortedWith(compareBy({ it.keyCode }, { it.scanCode })) }

    /** Whether a key-up after [downMs] counts as a hold, given the repeat count the key-down carried. */
    fun isHold(downMs: Long, upMs: Long, repeats: Int): Boolean = repeats > 0 || upMs - downMs >= HOLD_MS

    // Storage: one line per button, fields separated by TAB; device names and system names cannot hold TAB/newline.
    fun encode(list: List<LearnedKey>): String = list.joinToString("\n") { k ->
        listOf(
            k.keyCode, k.scanCode, k.systemName, k.presses, k.firstSeen, k.lastSeen,
            if (k.canHold) 1 else 0, k.devices.joinToString("\u001f") { clean(it) },
        ).joinToString("\t")
    }

    fun decode(s: String?): List<LearnedKey> = s.orEmpty().split('\n').mapNotNull { line ->
        val f = line.split('\t')
        if (f.size < 8) return@mapNotNull null
        runCatching {
            LearnedKey(
                keyCode = f[0].toInt(), scanCode = f[1].toInt(), systemName = f[2], presses = f[3].toInt(),
                firstSeen = f[4].toLong(), lastSeen = f[5].toLong(), canHold = f[6] == "1",
                devices = f[7].split('\u001f').filter { it.isNotEmpty() },
            )
        }.getOrNull()
    }.distinctBy { it.id }

    private fun clean(s: String) = s.replace('\t', ' ').replace('\n', ' ').replace('\u001f', ' ').trim()
}

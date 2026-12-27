package com.togetherly.love

import java.io.File
import java.nio.file.Files

/** Compile with PairPlayback.kt on a local JVM. No Android runtime or test libraries. */
fun main() {
    val root = Files.createTempDirectory("widget-test").toFile()
    val prefs = mutableMapOf(
        "widget_pair_7_group" to "a",
        "widget_pair_9_group" to "b",
        "love_latest_group" to "b",
        "love_a_ready" to "1",
        "love_b_ready" to "1",
    )
    fun playback(id: Int) = PairPlayback.read(id, root, prefs::get)
    fun photo(group: String, side: String, suffix: String): File {
        val key = "love_${group}_${side}_photo_path"
        val url = "pb://media/$suffix/live.gif"
        prefs["love_${group}_${side}_photo_url"] = url
        val file = File(root, "${key}_${Integer.toHexString(url.hashCode())}.gif")
        file.writeBytes(byteArrayOf(1))
        prefs[key] = file.path
        return file
    }
    try {
        check(Integer.toHexString("pb://media/item/replaced.gif".hashCode()) == "acae2baf")
        val mine = photo("a", "my", "aabb")
        val partner = photo("b", "partner", "bbaa")
        prefs["anim_sheet_path"] = partner.path
        prefs["my_photo_path"] = partner.path
        val first = checkNotNull(playback(7))
        check(first.id == 7 && first.mine == mine && first.partner == null)
        check(playback(9)?.partner == partner && playback(9)?.mine == null)
        check(playback(0) == null && playback(-1) == null && playback(99) == null)
        val both = photo("a", "partner", "123")
        check(playback(7)?.partner == both && playback(7)?.mine == mine)
        check(playback(7) != first)
        both.delete()
        prefs.remove("love_a_partner_photo_url")
        check(playback(7) == first)
        prefs["love_a_my_photo_path"] = partner.path
        check(playback(7) == null)
        prefs["love_a_my_photo_path"] = mine.path
        prefs["love_a_ready"] = "0"
        check(playback(7) == null)
        prefs["love_a_ready"] = "1"
        prefs["widget_pair_7_group"] = "b"
        check(playback(7) != first)
        prefs["widget_pair_7_group"] = "a"
        val original = prefs["love_a_my_photo_url"]!!
        for (next in listOf("pb://media/item/replaced.gif", "pb://media/item/still.jpg", "")) {
            prefs["love_a_my_photo_url"] = next
            check(playback(7) == null)
        }
        prefs.remove("love_a_my_photo_url")
        check(playback(7) == null)
        prefs["love_a_my_photo_url"] = original
        check(playback(7) == first)
        val sub = File(root, "sub").apply { mkdir() }
        val nested = File(sub, mine.name).apply { writeBytes(byteArrayOf(2)) }
        prefs["love_a_my_photo_path"] = nested.path
        check(playback(7) == null)
        mine.delete()
        Files.createSymbolicLink(mine.toPath(), nested.toPath())
        prefs["love_a_my_photo_path"] = mine.path
        check(playback(7) == null)
        prefs.clear()
        check(playback(7) == null && playback(9) == null)
        println("PairPlayback OK")
    } finally {
        root.deleteRecursively()
    }
}

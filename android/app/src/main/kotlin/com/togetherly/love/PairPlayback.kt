package com.togetherly.love

import java.io.File

/**
 * A tap addresses one installed widget. No global last-pair or atlas fallback.
 * A clear, a rebind or a new photo invalidates the snapshot during playback.
 */
internal data class PairPlayback(
    val id: Int,
    val group: String,
    val mine: File?,
    val partner: File?,
    private val myUrl: String?,
    private val partnerUrl: String?,
) {
    companion object {
        private val groupName = Regex("[a-zA-Z0-9_-]+")

        fun read(id: Int, root: File, value: (String) -> String?): PairPlayback? {
            if (id <= 0) return null
            val group = value("widget_pair_${id}_group") ?: return null
            if (group == "solo" || !groupName.matches(group)) return null
            val prefix = "love_${group}_"
            if (value("${prefix}ready") != "1") return null

            fun file(side: String): File? {
                val key = "$prefix${side}_photo_path"
                val path = value(key) ?: return null
                val url = value("$prefix${side}_photo_url") ?: return null
                if (!url.startsWith("pb://media/") || !url.endsWith(".gif", ignoreCase = true)) return null
                val candidate = File(path)
                val filename = candidate.name
                val suffix = Integer.toHexString(url.hashCode())
                if (filename != "${key}_$suffix.gif") return null
                return try {
                    val canonical = candidate.canonicalFile
                    if (canonical.parentFile != root.canonicalFile ||
                        canonical.name != filename || !canonical.isFile ||
                        canonical.length() !in 1..2_097_152L) null else canonical
                } catch (_: Exception) {
                    null
                }
            }

            val mine = file("my")
            val partner = file("partner")
            if (mine == null && partner == null) return null
            return PairPlayback(
                id, group, mine, partner,
                value("${prefix}my_photo_url"), value("${prefix}partner_photo_url"),
            )
        }
    }
}

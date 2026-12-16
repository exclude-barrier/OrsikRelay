package io.github.excludebarrier.orsikrelay.domain.device

/** Normalizes Mobile v1 pairing codes before sending them to the bridge. */
object DevicePairCode {
    const val CANONICAL_LENGTH = 24

    private const val MAX_INPUT_LENGTH = 64
    private const val ALPHABET = "ABCDEFGHJKMNPQRSTVWXYZ123456789"

    fun normalize(raw: String): String? {
        if (raw.length > MAX_INPUT_LENGTH) return null

        val code = StringBuilder(CANONICAL_LENGTH)
        for (character in raw) {
            if (character == '-' || character == '_' || character.isPairingWhitespace()) continue
            val canonical = if (character in 'a'..'z') character.uppercaseChar() else character
            if (canonical !in ALPHABET || code.length == CANONICAL_LENGTH) return null
            code.append(canonical)
        }
        return code.toString().takeIf { it.length == CANONICAL_LENGTH }
    }

    // Unicode White_Space, also used by the Rust bridge for separators.
    private fun Char.isPairingWhitespace(): Boolean = when (this) {
        in '\u0009'..'\u000D', ' ', '\u0085', '\u00A0', '\u1680',
        in '\u2000'..'\u200A', '\u2028', '\u2029', '\u202F', '\u205F', '\u3000' -> true
        else -> false
    }
}

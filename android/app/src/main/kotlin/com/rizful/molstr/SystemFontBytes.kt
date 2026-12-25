package com.rizful.molstr

import android.annotation.TargetApi
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.text.TextRunShaper
import android.os.Build

/** Reads the font actually chosen by Android's shaper, not a guessed file path.
 * No font storage permission, reflection, settings-path traversal or network I/O.
 * API < 31 and unsupported collection faces deliberately retain Flutter fallback.
 */
internal object SystemFontBytes {
    private const val MAX_BYTES = 8 * 1024 * 1024

    fun read(typeface: Typeface): ByteArray? {
        if (Build.VERSION.SDK_INT < 31) return null
        return try {
            readShapedFont(typeface)
        } catch (_: Exception) {
            null
        } catch (_: LinkageError) {
            // OEM API inconsistencies must not prevent app startup.
            null
        }
    }

    @TargetApi(31)
    private fun readShapedFont(typeface: Typeface): ByteArray? {
        val paint = Paint().apply {
            this.typeface = typeface
            textSize = 18f
        }
        val glyphs = TextRunShaper.shapeTextRun("A", 0, 1, 0, 1, 0f, 0f, false, paint)
        if (glyphs.glyphCount() == 0) return null
        val font = glyphs.getFont(0)
        // FontLoader has no API for selecting an arbitrary collection face.
        if (font.ttcIndex != 0) return null
        val buffer = font.buffer.asReadOnlyBuffer()
        buffer.clear()
        val length = buffer.remaining()
        if (length < 12 || length > MAX_BYTES) return null
        val bytes = ByteArray(length)
        buffer.get(bytes)
        // Only stand-alone SFNT/OpenType; do not hand a font collection to a
        // loader that could silently choose a different face.
        val sfnt = bytes[0] == 0.toByte() && bytes[1] == 1.toByte() &&
            bytes[2] == 0.toByte() && bytes[3] == 0.toByte()
        val otto = bytes[0] == 'O'.code.toByte() && bytes[1] == 'T'.code.toByte() &&
            bytes[2] == 'T'.code.toByte() && bytes[3] == 'O'.code.toByte()
        return if (sfnt || otto) bytes else null
    }
}

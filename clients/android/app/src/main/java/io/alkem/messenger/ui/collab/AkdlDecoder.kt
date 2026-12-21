package io.alkem.messenger.ui.collab

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

/**
 * Pure-Kotlin AKDL v1 & v2 binary display-list decoder and encoder matching
 * `crates/alkemio-collab/src/board/akdl.rs` byte-for-byte.
 *
 * Wire format:
 * - Header: ASCII `"AKDL"` + little-endian `u16` version (`1` or `2`).
 * - Operations: 1-byte tag, zero padding, ends at EOF.
 * - Geometry numbers: little-endian `f64` (finite; dimensions nonnegative).
 * - Colors: 4 bytes RGBA, decoded to Android ARGB `Int`.
 * - Strings: little-endian `u32` byte length + strict UTF-8 payload.
 * - Version 2 adds tag 12 (`TileFill`) for repeating vector hatch/zigzag patterns.
 */
data class AkdlRect(
    val x: Double,
    val y: Double,
    val width: Double,
    val height: Double,
)

sealed interface AkdlOp {
    data class PathBegin(val fillRule: Int) : AkdlOp
    data class Move(val x: Double, val y: Double) : AkdlOp
    data class Line(val x: Double, val y: Double) : AkdlOp
    data class Quad(val cx: Double, val cy: Double, val x: Double, val y: Double) : AkdlOp
    data class Cubic(
        val c1x: Double,
        val c1y: Double,
        val c2x: Double,
        val c2y: Double,
        val x: Double,
        val y: Double,
    ) : AkdlOp
    data object Close : AkdlOp
    data class Fill(val argb: Int) : AkdlOp
    data class Stroke(
        val argb: Int,
        val width: Double,
        val cap: Int,
        val join: Int,
        val dashes: DoubleArray,
        val phase: Double,
    ) : AkdlOp {
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is Stroke) return false
            return argb == other.argb &&
                width == other.width &&
                cap == other.cap &&
                join == other.join &&
                dashes.contentEquals(other.dashes) &&
                phase == other.phase
        }

        override fun hashCode(): Int {
            var result = argb
            result = 31 * result + width.hashCode()
            result = 31 * result + cap
            result = 31 * result + join
            result = 31 * result + dashes.contentHashCode()
            result = 31 * result + phase.hashCode()
            return result
        }
    }

    data class TextLine(
        val fontId: Int,
        val size: Double,
        val argb: Int,
        val x: Double,
        val baseline: Double,
        val width: Double,
        val align: Int,
        val text: String,
    ) : AkdlOp

    data class Image(
        val fileId: String,
        val dst: AkdlRect,
        val crop: AkdlRect,
        val flipFlags: Int,
    ) : AkdlOp

    data class Placeholder(
        val kind: Int,
        val rect: AkdlRect,
        val label: String,
    ) : AkdlOp

    data class TileFill(
        val argb: Int,
        val size: Double,
        val angleRad: Double,
        val width: Double,
        val edgeY: Double,
        val middleY: Double,
        val zigzag: Boolean,
    ) : AkdlOp
}

class AkdlDecodeException(message: String) : IllegalArgumentException(message)

object AkdlDecoder {
    const val VERSION_1: Int = 1
    const val VERSION_2: Int = 2

    const val FILL_NONZERO: Int = 0
    const val FILL_EVEN_ODD: Int = 1

    const val CAP_BUTT: Int = 0
    const val CAP_ROUND: Int = 1
    const val CAP_SQUARE: Int = 2

    const val JOIN_MITER: Int = 0
    const val JOIN_ROUND: Int = 1
    const val JOIN_BEVEL: Int = 2

    const val ALIGN_LEFT: Int = 0
    const val ALIGN_CENTER: Int = 1
    const val ALIGN_RIGHT: Int = 2

    const val FLIP_HORIZONTAL: Int = 1
    const val FLIP_VERTICAL: Int = 2

    const val PLACEHOLDER_PENDING_IMAGE: Int = 0
    const val PLACEHOLDER_FAILED_IMAGE: Int = 1
    const val PLACEHOLDER_EMBED: Int = 2

    fun rgbaToArgb(r: Int, g: Int, b: Int, a: Int): Int =
        ((a and 0xFF) shl 24) or
            ((r and 0xFF) shl 16) or
            ((g and 0xFF) shl 8) or
            (b and 0xFF)

    fun decode(bytes: ByteArray): List<AkdlOp> {
        if (bytes.size < 6 ||
            bytes[0] != 'A'.code.toByte() ||
            bytes[1] != 'K'.code.toByte() ||
            bytes[2] != 'D'.code.toByte() ||
            bytes[3] != 'L'.code.toByte()
        ) {
            throw AkdlDecodeException("unknown AKDL header")
        }
        val reader = Reader(bytes, 4)
        val version = reader.u16()
        if (version != VERSION_1 && version != VERSION_2) {
            throw AkdlDecodeException("unknown AKDL version: $version")
        }

        val ops = ArrayList<AkdlOp>()
        var hasPath = false
        var hasPoint = false

        while (reader.hasRemaining()) {
            val tag = reader.u8()
            val op: AkdlOp = when (tag) {
                1 -> {
                    hasPath = true
                    hasPoint = false
                    AkdlOp.PathBegin(reader.variant(1))
                }
                2 -> {
                    if (!hasPath) throw AkdlDecodeException("unexpected MOVE without PATH_BEGIN")
                    hasPoint = true
                    AkdlOp.Move(reader.f64(), reader.f64())
                }
                3 -> {
                    if (!hasPoint) throw AkdlDecodeException("unexpected LINE without MOVE")
                    AkdlOp.Line(reader.f64(), reader.f64())
                }
                4 -> {
                    if (!hasPoint) throw AkdlDecodeException("unexpected QUAD without MOVE")
                    AkdlOp.Quad(reader.f64(), reader.f64(), reader.f64(), reader.f64())
                }
                5 -> {
                    if (!hasPoint) throw AkdlDecodeException("unexpected CUBIC without MOVE")
                    AkdlOp.Cubic(
                        reader.f64(),
                        reader.f64(),
                        reader.f64(),
                        reader.f64(),
                        reader.f64(),
                        reader.f64(),
                    )
                }
                6 -> {
                    if (!hasPoint) throw AkdlDecodeException("unexpected CLOSE without MOVE")
                    AkdlOp.Close
                }
                7 -> {
                    if (!hasPoint) throw AkdlDecodeException("unexpected FILL without MOVE")
                    AkdlOp.Fill(reader.rgba())
                }
                8 -> {
                    if (!hasPoint) throw AkdlDecodeException("unexpected STROKE without MOVE")
                    val argb = reader.rgba()
                    val width = reader.nonnegativeF64()
                    val cap = reader.variant(2)
                    val join = reader.variant(2)
                    val dashCount = reader.u32Len()
                    if (dashCount > reader.remaining() / 8) {
                        throw AkdlDecodeException("truncated AKDL dash array")
                    }
                    val dashes = DoubleArray(dashCount) { reader.nonnegativeF64() }
                    val phase = reader.f64()
                    AkdlOp.Stroke(argb, width, cap, join, dashes, phase)
                }
                9 -> {
                    val fontId = reader.u16()
                    val size = reader.nonnegativeF64()
                    val argb = reader.rgba()
                    val x = reader.f64()
                    val baseline = reader.f64()
                    val width = reader.nonnegativeF64()
                    val align = reader.variant(2)
                    val text = reader.utf8String()
                    AkdlOp.TextLine(fontId, size, argb, x, baseline, width, align, text)
                }
                10 -> {
                    val fileId = reader.utf8String()
                    val dst = reader.rect()
                    val crop = reader.rect()
                    val flipFlags = reader.variant(3)
                    AkdlOp.Image(fileId, dst, crop, flipFlags)
                }
                11 -> {
                    val kind = reader.variant(2)
                    val rect = reader.rect()
                    val label = reader.utf8String()
                    AkdlOp.Placeholder(kind, rect, label)
                }
                12 -> {
                    if (version != VERSION_2 || !hasPoint) {
                        throw AkdlDecodeException("unexpected TILE_FILL op")
                    }
                    val argb = reader.rgba()
                    val size = reader.f64()
                    val angleRad = reader.f64()
                    val width = reader.f64()
                    val edgeY = reader.f64()
                    val middleY = reader.f64()
                    val zigzag = reader.variant(1) != 0
                    if (size <= 0.0 ||
                        width <= 0.0 ||
                        width > size ||
                        edgeY < 0.0 || edgeY > size ||
                        middleY < 0.0 || middleY > size
                    ) {
                        throw AkdlDecodeException("invalid AKDL tile geometry")
                    }
                    AkdlOp.TileFill(argb, size, angleRad, width, edgeY, middleY, zigzag)
                }
                else -> throw AkdlDecodeException("unexpected AKDL operation tag: $tag")
            }

            if (op is AkdlOp.TextLine || op is AkdlOp.Image || op is AkdlOp.Placeholder) {
                hasPath = false
                hasPoint = false
            }
            ops.add(op)
        }
        return ops
    }

    private class Reader(
        private val bytes: ByteArray,
        private var pos: Int,
    ) {
        private val utf8Decoder = StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)

        fun hasRemaining(): Boolean = pos < bytes.size
        fun remaining(): Int = bytes.size - pos

        private fun requireBytes(n: Int) {
            if (n < 0 || pos + n > bytes.size) {
                throw AkdlDecodeException("truncated AKDL operation")
            }
        }

        fun u8(): Int {
            requireBytes(1)
            return bytes[pos++].toInt() and 0xFF
        }

        fun variant(maxInclusive: Int): Int {
            val v = u8()
            if (v > maxInclusive) {
                throw AkdlDecodeException("invalid AKDL field: $v")
            }
            return v
        }

        fun u16(): Int {
            requireBytes(2)
            val lo = bytes[pos].toInt() and 0xFF
            val hi = bytes[pos + 1].toInt() and 0xFF
            pos += 2
            return lo or (hi shl 8)
        }

        fun u32Len(): Int {
            requireBytes(4)
            val b0 = bytes[pos].toLong() and 0xFF
            val b1 = bytes[pos + 1].toLong() and 0xFF
            val b2 = bytes[pos + 2].toLong() and 0xFF
            val b3 = bytes[pos + 3].toLong() and 0xFF
            pos += 4
            val v = b0 or (b1 shl 8) or (b2 shl 16) or (b3 shl 24)
            if (v > Int.MAX_VALUE.toLong() || v > remaining().toLong()) {
                throw AkdlDecodeException("truncated AKDL length: $v")
            }
            return v.toInt()
        }

        fun rgba(): Int {
            requireBytes(4)
            val r = bytes[pos].toInt() and 0xFF
            val g = bytes[pos + 1].toInt() and 0xFF
            val b = bytes[pos + 2].toInt() and 0xFF
            val a = bytes[pos + 3].toInt() and 0xFF
            pos += 4
            return rgbaToArgb(r, g, b, a)
        }

        fun f64(): Double {
            requireBytes(8)
            var bits = 0L
            for (i in 0 until 8) {
                bits = bits or ((bytes[pos + i].toLong() and 0xFF) shl (i * 8))
            }
            pos += 8
            val value = Double.fromBits(bits)
            if (!value.isFinite()) {
                throw AkdlDecodeException("non-finite AKDL coordinate")
            }
            return value
        }

        fun nonnegativeF64(): Double {
            val value = f64()
            if (value < 0.0) {
                throw AkdlDecodeException("negative AKDL dimension")
            }
            return value
        }

        fun rect(): AkdlRect {
            val x = f64()
            val y = f64()
            val w = nonnegativeF64()
            val h = nonnegativeF64()
            if (!(x + w).isFinite() || !(y + h).isFinite()) {
                throw AkdlDecodeException("non-finite AKDL rect bounds")
            }
            return AkdlRect(x = x, y = y, width = w, height = h)
        }

        fun utf8String(): String {
            val len = u32Len()
            requireBytes(len)
            val slice = ByteBuffer.wrap(bytes, pos, len)
            pos += len
            return try {
                utf8Decoder.reset()
                utf8Decoder.decode(slice).toString()
            } catch (_: CharacterCodingException) {
                throw AkdlDecodeException("invalid AKDL UTF-8 string")
            }
        }
    }
}

/**
 * Deterministic AKDL v1 & v2 encoder for demo fixtures and round-trip unit tests.
 */
object AkdlEncoder {
    fun encode(ops: List<AkdlOp>): ByteArray {
        val version = if (ops.any { it is AkdlOp.TileFill }) AkdlDecoder.VERSION_2 else AkdlDecoder.VERSION_1
        val out = ByteArrayOutputStream()
        out.write('A'.code)
        out.write('K'.code)
        out.write('D'.code)
        out.write('L'.code)
        writeU16(out, version)
        for (op in ops) {
            when (op) {
                is AkdlOp.PathBegin -> {
                    out.write(1)
                    out.write(op.fillRule)
                }
                is AkdlOp.Move -> {
                    out.write(2)
                    writeF64(out, op.x)
                    writeF64(out, op.y)
                }
                is AkdlOp.Line -> {
                    out.write(3)
                    writeF64(out, op.x)
                    writeF64(out, op.y)
                }
                is AkdlOp.Quad -> {
                    out.write(4)
                    writeF64(out, op.cx)
                    writeF64(out, op.cy)
                    writeF64(out, op.x)
                    writeF64(out, op.y)
                }
                is AkdlOp.Cubic -> {
                    out.write(5)
                    writeF64(out, op.c1x)
                    writeF64(out, op.c1y)
                    writeF64(out, op.c2x)
                    writeF64(out, op.c2y)
                    writeF64(out, op.x)
                    writeF64(out, op.y)
                }
                AkdlOp.Close -> out.write(6)
                is AkdlOp.Fill -> {
                    out.write(7)
                    writeRgba(out, op.argb)
                }
                is AkdlOp.Stroke -> {
                    out.write(8)
                    writeRgba(out, op.argb)
                    writeF64(out, op.width)
                    out.write(op.cap)
                    out.write(op.join)
                    writeU32(out, op.dashes.size)
                    for (d in op.dashes) writeF64(out, d)
                    writeF64(out, op.phase)
                }
                is AkdlOp.TextLine -> {
                    out.write(9)
                    writeU16(out, op.fontId)
                    writeF64(out, op.size)
                    writeRgba(out, op.argb)
                    writeF64(out, op.x)
                    writeF64(out, op.baseline)
                    writeF64(out, op.width)
                    out.write(op.align)
                    writeUtf8(out, op.text)
                }
                is AkdlOp.Image -> {
                    out.write(10)
                    writeUtf8(out, op.fileId)
                    writeRect(out, op.dst)
                    writeRect(out, op.crop)
                    out.write(op.flipFlags)
                }
                is AkdlOp.Placeholder -> {
                    out.write(11)
                    out.write(op.kind)
                    writeRect(out, op.rect)
                    writeUtf8(out, op.label)
                }
                is AkdlOp.TileFill -> {
                    out.write(12)
                    writeRgba(out, op.argb)
                    writeF64(out, op.size)
                    writeF64(out, op.angleRad)
                    writeF64(out, op.width)
                    writeF64(out, op.edgeY)
                    writeF64(out, op.middleY)
                    out.write(if (op.zigzag) 1 else 0)
                }
            }
        }
        return out.toByteArray()
    }

    private fun writeU16(out: ByteArrayOutputStream, value: Int) {
        out.write(value and 0xFF)
        out.write((value ushr 8) and 0xFF)
    }

    private fun writeU32(out: ByteArrayOutputStream, value: Int) {
        out.write(value and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 24) and 0xFF)
    }

    private fun writeRgba(out: ByteArrayOutputStream, argb: Int) {
        out.write((argb ushr 16) and 0xFF)
        out.write((argb ushr 8) and 0xFF)
        out.write(argb and 0xFF)
        out.write((argb ushr 24) and 0xFF)
    }

    private fun writeF64(out: ByteArrayOutputStream, value: Double) {
        val buf = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
        buf.putDouble(value)
        out.write(buf.array())
    }

    private fun writeRect(out: ByteArrayOutputStream, rect: AkdlRect) {
        writeF64(out, rect.x)
        writeF64(out, rect.y)
        writeF64(out, rect.width)
        writeF64(out, rect.height)
    }

    private fun writeUtf8(out: ByteArrayOutputStream, value: String) {
        val bytes = value.toByteArray(StandardCharsets.UTF_8)
        writeU32(out, bytes.size)
        out.write(bytes)
    }
}

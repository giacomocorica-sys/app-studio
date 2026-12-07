package it.corica.app_studio

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import java.nio.ByteBuffer

/**
 * Crea un video MP4 (H.264 + audio AAC) dalle immagini delle diapositive
 * e dall'audio registrato. I fotogrammi hanno durata variabile: le
 * diapositive ferme occupano pochissimo spazio.
 */
class VideoEncoder(
    private val path: String,
    private val width: Int,
    private val height: Int,
    bitrate: Int,
    private val audioPath: String?,
) {
    private val codec: MediaCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
    private val muxer = MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    private var videoTrack = -1
    private var audioTrack = -1
    private var muxing = false
    private var extractor: MediaExtractor? = null
    private var audioFormat: MediaFormat? = null
    private var lastPtsUs = -1L
    private val info = MediaCodec.BufferInfo()

    private val y = ByteArray(width * height)
    private val u = ByteArray(width * height / 4)
    private val v = ByteArray(width * height / 4)

    init {
        val f = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
        f.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
        f.setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
        f.setInteger(MediaFormat.KEY_FRAME_RATE, 30)
        f.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        codec.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        if (audioPath != null && File(audioPath).exists()) {
            val ex = MediaExtractor()
            ex.setDataSource(audioPath)
            for (i in 0 until ex.trackCount) {
                val tf = ex.getTrackFormat(i)
                if ((tf.getString(MediaFormat.KEY_MIME) ?: "").startsWith("audio/")) {
                    ex.selectTrack(i)
                    audioFormat = tf
                    break
                }
            }
            if (audioFormat != null) extractor = ex else ex.release()
        }
    }

    /** rgba = null: ripete l'ultima immagine. */
    fun frame(rgba: ByteArray?, ptsMs: Long) {
        if (rgba != null) toI420(rgba)
        var pts = ptsMs * 1000
        if (pts <= lastPtsUs) pts = lastPtsUs + 1000
        lastPtsUs = pts
        while (true) {
            val idx = codec.dequeueInputBuffer(10_000)
            if (idx >= 0) {
                val img = codec.getInputImage(idx)!!
                writePlane(img.planes[0], y, width, height)
                writePlane(img.planes[1], u, width / 2, height / 2)
                writePlane(img.planes[2], v, width / 2, height / 2)
                codec.queueInputBuffer(idx, 0, width * height * 3 / 2, pts, 0)
                break
            }
            drain(false)
        }
        drain(false)
    }

    fun finish(endMs: Long) {
        frame(null, endMs)
        while (true) {
            val idx = codec.dequeueInputBuffer(10_000)
            if (idx >= 0) {
                codec.queueInputBuffer(idx, 0, 0, lastPtsUs + 1000, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                break
            }
            drain(false)
        }
        drain(true)
        codec.stop()
        codec.release()
        val ex = extractor
        if (muxing && ex != null && audioTrack >= 0) {
            val buf = ByteBuffer.allocate(1 shl 20)
            val ai = MediaCodec.BufferInfo()
            while (true) {
                val n = ex.readSampleData(buf, 0)
                if (n < 0) break
                ai.set(0, n, ex.sampleTime, if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                if (ex.sampleTime > endMs * 1000 + 500_000) break
                muxer.writeSampleData(audioTrack, buf, ai)
                ex.advance()
            }
        }
        ex?.release()
        if (muxing) muxer.stop()
        muxer.release()
    }

    fun cancel() {
        try { codec.stop() } catch (ignored: Exception) {}
        try { codec.release() } catch (ignored: Exception) {}
        try { extractor?.release() } catch (ignored: Exception) {}
        try { if (muxing) muxer.stop() } catch (ignored: Exception) {}
        try { muxer.release() } catch (ignored: Exception) {}
        File(path).delete()
    }

    private fun drain(untilEnd: Boolean) {
        while (true) {
            val idx = codec.dequeueOutputBuffer(info, if (untilEnd) 10_000 else 0)
            if (idx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (!untilEnd) return
                continue
            }
            if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                videoTrack = muxer.addTrack(codec.outputFormat)
                audioFormat?.let { audioTrack = muxer.addTrack(it) }
                muxer.start()
                muxing = true
                continue
            }
            if (idx < 0) continue
            val out = codec.getOutputBuffer(idx)!!
            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
            if (info.size > 0 && muxing) {
                out.position(info.offset)
                out.limit(info.offset + info.size)
                muxer.writeSampleData(videoTrack, out, info)
            }
            codec.releaseOutputBuffer(idx, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    }

    private fun writePlane(p: android.media.Image.Plane, src: ByteArray, w: Int, h: Int) {
        val b = p.buffer
        val rs = p.rowStride
        val ps = p.pixelStride
        for (row in 0 until h) {
            val base = row * rs
            if (ps == 1) {
                b.position(base)
                b.put(src, row * w, w)
            } else {
                for (col in 0 until w) {
                    val pos = base + col * ps
                    if (pos < b.limit()) b.put(pos, src[row * w + col])
                }
            }
        }
    }

    private fun toI420(rgba: ByteArray) {
        var i = 0
        for (row in 0 until height) {
            for (col in 0 until width) {
                val r = rgba[i].toInt() and 0xFF
                val g = rgba[i + 1].toInt() and 0xFF
                val bl = rgba[i + 2].toInt() and 0xFF
                i += 4
                y[row * width + col] = (((66 * r + 129 * g + 25 * bl + 128) shr 8) + 16).coerceIn(0, 255).toByte()
                if (row % 2 == 0 && col % 2 == 0) {
                    val k = (row / 2) * (width / 2) + col / 2
                    u[k] = (((-38 * r - 74 * g + 112 * bl + 128) shr 8) + 128).coerceIn(0, 255).toByte()
                    v[k] = (((112 * r - 94 * g - 18 * bl + 128) shr 8) + 128).coerceIn(0, 255).toByte()
                }
            }
        }
    }
}

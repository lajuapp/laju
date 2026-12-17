package com.laju.mobile

import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/**
 * Shared native ringtone & vibration engine used by both [MainActivity] (foreground)
 * and [LajuPushService] (background / killed state).
 *
 * Ensures a single consistent LAJU ringtone across foreground and background without
 * conflicting with Android's default notification sound.
 */
object LajuRingtonePlayer {
    private const val FLUTTER_PREFS = "FlutterSharedPreferences"
    private const val MESSAGE_SOUND_COOLDOWN_MS = 1500L

    private val ringtoneLock = Any()
    private var currentAudioTrack: AudioTrack? = null
    private var currentSystemRingtone: Ringtone? = null

    @Volatile
    private var isRingtonePlaying: Boolean = false

    @Volatile
    private var isCallRinging: Boolean = false

    @Volatile
    private var callRingSessionId: Long = 0L

    @Volatile
    private var lastMessageAlertAtMs: Long = 0L

    fun stopCurrentRingtone() {
        isRingtonePlaying = false
        isCallRinging = false
        synchronized(ringtoneLock) {
            try {
                currentSystemRingtone?.stop()
            } catch (_: Exception) {}
            currentSystemRingtone = null
            try {
                currentAudioTrack?.apply {
                    if (playState == AudioTrack.PLAYSTATE_PLAYING) {
                        stop()
                    }
                    release()
                }
            } catch (_: Exception) {}
            currentAudioTrack = null
        }
    }

    private fun isDndBlockingNotifications(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                val filter = nm?.currentInterruptionFilter ?: NotificationManager.INTERRUPTION_FILTER_ALL
                if (filter == NotificationManager.INTERRUPTION_FILTER_NONE ||
                    filter == NotificationManager.INTERRUPTION_FILTER_ALARMS
                ) {
                    return true
                }
            } catch (_: Exception) {}
        }
        return false
    }

    private fun getRingerMode(context: Context): Int {
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            am?.ringerMode ?: AudioManager.RINGER_MODE_NORMAL
        } catch (_: Exception) {
            AudioManager.RINGER_MODE_NORMAL
        }
    }

    fun triggerVibrate(context: Context, mode: String, respectRingerMode: Boolean = false) {
        if (mode == "Mati") return
        if (respectRingerMode) {
            if (isDndBlockingNotifications(context)) return
            if (getRingerMode(context) == AudioManager.RINGER_MODE_SILENT) return
        }

        try {
            val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vm.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                when (mode) {
                    "Pendek" -> vibrator.vibrate(VibrationEffect.createOneShot(80, VibrationEffect.DEFAULT_AMPLITUDE))
                    "Panjang" -> vibrator.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 350, 150, 350), -1))
                    "Default" -> vibrator.vibrate(VibrationEffect.createOneShot(220, VibrationEffect.DEFAULT_AMPLITUDE))
                    else -> vibrator.vibrate(VibrationEffect.createOneShot(200, VibrationEffect.DEFAULT_AMPLITUDE))
                }
            } else {
                @Suppress("DEPRECATION")
                when (mode) {
                    "Pendek" -> vibrator.vibrate(80)
                    "Panjang" -> vibrator.vibrate(longArrayOf(0, 350, 150, 350), -1)
                    "Default" -> vibrator.vibrate(220)
                    else -> vibrator.vibrate(200)
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    /**
     * Plays the user's configured LAJU message ringtone & vibration pattern from FlutterSharedPreferences.
     * Respects conversation tones toggle, silent/vibrate ringer modes, DND, burst cooldown, and active call ringing.
     */
    fun playIncomingMessageAlert(context: Context, isGroup: Boolean = false, skipVibrate: Boolean = false) {
        if (isCallRinging) return

        val appCtx = context.applicationContext
        val prefs = appCtx.getSharedPreferences(FLUTTER_PREFS, Context.MODE_PRIVATE)
        val conversationTones = prefs.getBoolean("flutter.notif_conversation_tones", true)
        if (!conversationTones) return

        if (isDndBlockingNotifications(appCtx)) return
        val ringerMode = getRingerMode(appCtx)
        if (ringerMode == AudioManager.RINGER_MODE_SILENT) return

        val now = System.currentTimeMillis()
        synchronized(ringtoneLock) {
            if (now - lastMessageAlertAtMs < MESSAGE_SOUND_COOLDOWN_MS) {
                return
            }
            lastMessageAlertAtMs = now
        }

        val ringtoneKey = if (isGroup) "flutter.notif_group_ringtone" else "flutter.notif_msg_ringtone"
        val vibrateKey = if (isGroup) "flutter.notif_group_vibrate" else "flutter.notif_msg_vibrate"

        val defaultRingtone = if (isGroup) "LAJU Neon Pulse" else "LAJU Quantum Wave"
        val ringtoneName = prefs.getString(ringtoneKey, defaultRingtone) ?: defaultRingtone
        val vibrateMode = prefs.getString(vibrateKey, "Default") ?: "Default"

        if (!skipVibrate) {
            triggerVibrate(appCtx, vibrateMode, respectRingerMode = true)
        }
        if (ringerMode == AudioManager.RINGER_MODE_NORMAL) {
            playRingtoneInternal(appCtx, ringtoneName, respectRingerMode = true, skipCooldown = true)
        }
    }

    fun playRingtone(context: Context, name: String, respectRingerMode: Boolean = false) {
        playRingtoneInternal(context, name, respectRingerMode, skipCooldown = false)
    }

    private fun playRingtoneInternal(
        context: Context,
        name: String,
        respectRingerMode: Boolean,
        skipCooldown: Boolean
    ) {
        if (name.contains("Hening", ignoreCase = true) || name.contains("Mute", ignoreCase = true)) {
            return
        }

        val isCall = name.contains("Panggilan", ignoreCase = true) || name.contains("Call", ignoreCase = true)
        if (!isCall && isCallRinging) {
            // Never let a chat tone cut off an active incoming call ringtone
            return
        }

        val appCtx = context.applicationContext
        if (!isCall && respectRingerMode) {
            if (isDndBlockingNotifications(appCtx)) return
            if (getRingerMode(appCtx) != AudioManager.RINGER_MODE_NORMAL) return
            if (!skipCooldown) {
                val now = System.currentTimeMillis()
                synchronized(ringtoneLock) {
                    if (now - lastMessageAlertAtMs < MESSAGE_SOUND_COOLDOWN_MS) {
                        return
                    }
                    lastMessageAlertAtMs = now
                }
            }
        }

        stopCurrentRingtone()
        isRingtonePlaying = true
        isCallRinging = isCall
        val sessionId = if (isCall) ++callRingSessionId else callRingSessionId

        Thread {
            try {
                if (isCall) {
                    val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                        ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                    val ringtone = RingtoneManager.getRingtone(appCtx, ringtoneUri)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        ringtone?.isLooping = true
                    }
                    synchronized(ringtoneLock) {
                        if (!isRingtonePlaying) {
                            try { ringtone?.stop() } catch (_: Exception) {}
                            return@Thread
                        }
                        currentSystemRingtone = ringtone
                        ringtone?.play()
                    }

                    // Strict safety auto-timeout: kill ringing after 40s automatically if not answered or dismissed
                    Handler(Looper.getMainLooper()).postDelayed({
                        if (isCallRinging && callRingSessionId == sessionId) {
                            stopCurrentRingtone()
                        }
                    }, 40000L)

                    return@Thread
                }

                val sampleRate = 44100
                val pcmData: ShortArray = when {
                    name.contains("Quantum", ignoreCase = true) -> generateArpeggio(sampleRate, doubleArrayOf(523.25, 659.25, 783.99, 1046.50), 0.12)
                    name.contains("Neon", ignoreCase = true) -> generateDualTone(sampleRate, 880.0, 1760.0, 0.32)
                    name.contains("Horizon", ignoreCase = true) -> generateChord(sampleRate, doubleArrayOf(440.0, 554.37, 659.25), 0.65)
                    name.contains("Emerald", ignoreCase = true) -> generateChime(sampleRate, doubleArrayOf(1318.5, 1567.98, 2093.0), 0.50)
                    name.contains("Cyber", ignoreCase = true) -> generateBeep(sampleRate, 987.77, 0.20)
                    name.contains("Aurora", ignoreCase = true) -> generateWarmPad(sampleRate, doubleArrayOf(329.63, 493.88, 659.25), 0.75)
                    name.contains("Celestial", ignoreCase = true) -> generateArpeggio(sampleRate, doubleArrayOf(587.33, 880.0, 1174.66, 1760.0), 0.14)
                    else -> {
                        val notificationUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                        val ringtone = RingtoneManager.getRingtone(appCtx, notificationUri)
                        synchronized(ringtoneLock) {
                            if (!isRingtonePlaying) {
                                try { ringtone?.stop() } catch (_: Exception) {}
                                return@Thread
                            }
                            currentSystemRingtone = ringtone
                            ringtone?.play()
                        }
                        return@Thread
                    }
                }

                val bufferSize = pcmData.size * 2
                val track = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    AudioTrack.Builder()
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                .build()
                        )
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(sampleRate)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                                .build()
                        )
                        .setBufferSizeInBytes(bufferSize)
                        .setTransferMode(AudioTrack.MODE_STATIC)
                        .build()
                } else {
                    @Suppress("DEPRECATION")
                    AudioTrack(
                        AudioManager.STREAM_NOTIFICATION,
                        sampleRate,
                        AudioFormat.CHANNEL_OUT_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        bufferSize,
                        AudioTrack.MODE_STATIC
                    )
                }

                synchronized(ringtoneLock) {
                    if (!isRingtonePlaying) {
                        try { track.release() } catch (_: Exception) {}
                        return@Thread
                    }
                    currentAudioTrack = track
                }
                track.write(pcmData, 0, pcmData.size)
                track.play()
                Thread.sleep((pcmData.size.toDouble() / sampleRate * 1000).toLong() + 100)
                synchronized(ringtoneLock) {
                    if (currentAudioTrack === track) {
                        try { track.release() } catch (_: Exception) {}
                        currentAudioTrack = null
                        isRingtonePlaying = false
                    }
                }
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }.start()
    }

    private fun generateDualTone(sampleRate: Int, f1: Double, f2: Double, durationSec: Double): ShortArray {
        val numSamples = (durationSec * sampleRate).toInt()
        val buffer = ShortArray(numSamples)
        for (i in 0 until numSamples) {
            val t = i.toDouble() / sampleRate
            val env = Math.exp(-4.0 * t / durationSec)
            val s = (Math.sin(2.0 * Math.PI * f1 * t) * 0.6 + Math.sin(2.0 * Math.PI * f2 * t) * 0.4) * env
            buffer[i] = (s * Short.MAX_VALUE * 0.75).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return buffer
    }

    private fun generateArpeggio(sampleRate: Int, freqs: DoubleArray, noteDurationSec: Double): ShortArray {
        val totalSamples = (freqs.size * noteDurationSec * sampleRate).toInt()
        val buffer = ShortArray(totalSamples)
        val noteSamples = (noteDurationSec * sampleRate).toInt()

        for (n in freqs.indices) {
            val f = freqs[n]
            for (i in 0 until noteSamples) {
                val idx = n * noteSamples + i
                if (idx >= totalSamples) break
                val t = i.toDouble() / sampleRate
                val env = Math.exp(-3.0 * t / noteDurationSec)
                val s = (Math.sin(2.0 * Math.PI * f * t) + 0.25 * Math.sin(4.0 * Math.PI * f * t)) * env
                buffer[idx] = (s * Short.MAX_VALUE * 0.7).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
            }
        }
        return buffer
    }

    private fun generateChord(sampleRate: Int, freqs: DoubleArray, durationSec: Double): ShortArray {
        val numSamples = (durationSec * sampleRate).toInt()
        val buffer = ShortArray(numSamples)
        for (i in 0 until numSamples) {
            val t = i.toDouble() / sampleRate
            val env = Math.exp(-2.5 * t / durationSec)
            var s = 0.0
            for (f in freqs) {
                s += Math.sin(2.0 * Math.PI * f * t)
            }
            s = (s / freqs.size) * env
            buffer[i] = (s * Short.MAX_VALUE * 0.75).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return buffer
    }

    private fun generateChime(sampleRate: Int, freqs: DoubleArray, durationSec: Double): ShortArray {
        val numSamples = (durationSec * sampleRate).toInt()
        val buffer = ShortArray(numSamples)
        for (i in 0 until numSamples) {
            val t = i.toDouble() / sampleRate
            val env = Math.exp(-4.5 * t / durationSec)
            var s = 0.0
            for ((idx, f) in freqs.withIndex()) {
                val weight = 1.0 / (idx + 1)
                s += Math.sin(2.0 * Math.PI * f * t) * weight
            }
            s = s * env * 0.8
            buffer[i] = (s * Short.MAX_VALUE).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return buffer
    }

    private fun generateBeep(sampleRate: Int, freq: Double, durationSec: Double): ShortArray {
        val numSamples = (durationSec * sampleRate).toInt()
        val buffer = ShortArray(numSamples)
        for (i in 0 until numSamples) {
            val t = i.toDouble() / sampleRate
            val env = Math.exp(-5.0 * t / durationSec)
            val s = Math.sin(2.0 * Math.PI * freq * t) * env
            buffer[i] = (s * Short.MAX_VALUE * 0.8).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return buffer
    }

    private fun generateWarmPad(sampleRate: Int, freqs: DoubleArray, durationSec: Double): ShortArray {
        val numSamples = (durationSec * sampleRate).toInt()
        val buffer = ShortArray(numSamples)
        for (i in 0 until numSamples) {
            val t = i.toDouble() / sampleRate
            val attack = (t / 0.08).coerceAtMost(1.0)
            val decay = Math.exp(-2.0 * t / durationSec)
            val env = attack * decay
            var s = 0.0
            for (f in freqs) {
                s += Math.sin(2.0 * Math.PI * f * t)
            }
            s = (s / freqs.size) * env
            buffer[i] = (s * Short.MAX_VALUE * 0.75).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return buffer
    }
}

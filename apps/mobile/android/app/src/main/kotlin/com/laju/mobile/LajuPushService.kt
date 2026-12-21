package com.laju.mobile

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

class LajuPushService : Service() {

    companion object {
        const val CHANNEL_CALLS = "laju_calls"
        const val CHANNEL_MESSAGES = "laju_messages_v3"
        const val CHANNEL_BACKGROUND = "laju_sync"
        const val NOTIFICATION_ID_CALL = 9999
        const val NOTIFICATION_ID_SYNC = 9001

        const val ACTION_START = "com.laju.START_PUSH_SERVICE"
        const val ACTION_STOP = "com.laju.STOP_PUSH_SERVICE"
        const val ACTION_DECLINE = "com.laju.DECLINE_CALL"
        const val ACTION_RESTART = "com.laju.RESTART_PUSH_SERVICE"
        const val ACTION_WATCHDOG = "com.laju.PUSH_WATCHDOG"

        const val PREFS_NAME = "laju_push_prefs"
        const val KEY_BASE_URL = "base_url"
        const val KEY_TOKEN = "auth_token"
        const val KEY_LAST_EVENT_TS = "last_event_ts"
        const val KEY_NOTIFIED_IDS = "notified_ids"

        @Volatile
        var activeInstance: LajuPushService? = null

        fun markCallHandledGlobally(context: Context, callId: String) {
            if (callId.isEmpty()) return
            activeInstance?.markCallDone(callId)
            try {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val existing = HashSet(prefs.getStringSet(KEY_NOTIFIED_IDS, emptySet()) ?: emptySet())
                existing.add("call_done_$callId")
                existing.add("call_in_$callId")
                while (existing.size > 180) {
                    val first = existing.iterator().next()
                    existing.remove(first)
                }
                prefs.edit().putStringSet(KEY_NOTIFIED_IDS, existing).apply()
            } catch (_: Exception) {}
        }

        fun startService(context: Context, baseUrl: String, token: String) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val edit = prefs.edit()
                .putString(KEY_BASE_URL, baseUrl)
                .putString(KEY_TOKEN, token)
            if (!prefs.contains(KEY_LAST_EVENT_TS)) {
                edit.putLong(KEY_LAST_EVENT_TS, System.currentTimeMillis() - 15 * 60 * 1000L)
            }
            edit.apply()

            val intent = Intent(context, LajuPushService::class.java).apply {
                action = ACTION_START
                putExtra(KEY_BASE_URL, baseUrl)
                putExtra(KEY_TOKEN, token)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                try {
                    context.startService(intent)
                } catch (e2: Exception) {
                    e2.printStackTrace()
                }
            }

            // Arm 3-minute exact watchdog
            scheduleWatchdog(context)
        }

        fun stopService(context: Context) {
            cancelWatchdog(context)
            // Immediately wipe persisted auth token so watchdog/boot receivers can never reconnect after logout
            try {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.edit().remove(KEY_TOKEN).apply()
            } catch (_: Exception) {}
            val intent = Intent(context, LajuPushService::class.java).apply {
                action = ACTION_STOP
            }
            try {
                context.stopService(intent)
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }

        fun scheduleWatchdog(context: Context) {
            try {
                val am = context.getSystemService(Context.ALARM_SERVICE) as? android.app.AlarmManager ?: return
                val intent = Intent(context, LajuPushReceiver::class.java).apply {
                    action = ACTION_WATCHDOG
                }
                val pi = PendingIntent.getBroadcast(
                    context,
                    2001,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                val intervalMs = 15 * 60 * 1000L // 15 minutes (Doze-friendly battery-saving safety watchdog)
                val triggerAt = System.currentTimeMillis() + intervalMs

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    // Use inexact setAndAllowWhileIdle so Android batches wake-ups with other system alarms
                    am.setAndAllowWhileIdle(android.app.AlarmManager.RTC_WAKEUP, triggerAt, pi)
                } else {
                    am.set(android.app.AlarmManager.RTC_WAKEUP, triggerAt, pi)
                }
            } catch (_: Exception) {}
        }

        fun cancelWatchdog(context: Context) {
            try {
                val am = context.getSystemService(Context.ALARM_SERVICE) as? android.app.AlarmManager ?: return
                val intent = Intent(context, LajuPushReceiver::class.java).apply {
                    action = ACTION_WATCHDOG
                }
                val pi = PendingIntent.getBroadcast(
                    context,
                    2001,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                am.cancel(pi)
            } catch (_: Exception) {}
        }

        /**
         * Returns true if the native SSE push stream is currently alive and recently active,
         * allowing watchdog broadcasts to skip redundant startForegroundService() wake-ups.
         */
        fun isStreamHealthyNow(): Boolean {
            val svc = activeInstance ?: return false
            val now = System.currentTimeMillis()
            return svc.isRunning &&
                svc.streamThread?.isAlive == true &&
                (now - svc.lastStreamActivityMs) < svc.currentHealthyThresholdMs
        }
    }

    @Volatile private var isRunning = false
    @Volatile private var stoppedByUser = false
    @Volatile private var currentToken = ""
    @Volatile private var currentBaseUrl = ""
    @Volatile private var lastStreamActivityMs = 0L
    @Volatile private var currentHealthyThresholdMs = 150_000L
    @Volatile private var lastNetworkHandle: Long? = null
    @Volatile private var activeConnection: HttpURLConnection? = null
    private val streamLock = Any()
    private val streamGeneration = java.util.concurrent.atomic.AtomicLong(0L)
    private var streamThread: Thread? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var callWakeLock: PowerManager.WakeLock? = null
    private var streamWakeLock: PowerManager.WakeLock? = null
    private val notifiedEventIds = java.util.Collections.synchronizedSet( LinkedHashSet<String>() )

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        ensureNotificationChannels()
        dismissForegroundSyncNotification()
        registerNetworkCallback()
        loadNotifiedIds()
    }

    private fun loadNotifiedIds() {
        try {
            val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val saved = prefs.getStringSet(KEY_NOTIFIED_IDS, null)
            if (saved != null) {
                notifiedEventIds.addAll(saved)
            }
        } catch (_: Exception) {}
    }

    private fun isEventAlreadyHandled(eventId: String): Boolean {
        if (eventId.isEmpty()) return false
        synchronized(notifiedEventIds) {
            if (notifiedEventIds.contains(eventId)) return true
        }
        return try {
            val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.getStringSet(KEY_NOTIFIED_IDS, emptySet())?.contains(eventId) == true
        } catch (_: Exception) {
            false
        }
    }

    fun markCallDone(callId: String) {
        if (callId.isEmpty()) return
        markEventNotified("call_done_$callId")
        markEventNotified("call_in_$callId")
    }

    private fun markEventNotified(eventId: String): Boolean {
        if (eventId.isEmpty()) return true
        synchronized(notifiedEventIds) {
            if (notifiedEventIds.contains(eventId)) {
                return false
            }
            notifiedEventIds.add(eventId)
            while (notifiedEventIds.size > 150) {
                val first = notifiedEventIds.iterator().next()
                notifiedEventIds.remove(first)
            }
            try {
                val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.edit().putStringSet(KEY_NOTIFIED_IDS, HashSet(notifiedEventIds)).apply()
            } catch (_: Exception) {}
            return true
        }
    }

    private fun acquireStreamWakeLock(timeoutMs: Long = 10000L) {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            if (streamWakeLock == null) {
                streamWakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "laju:push_stream_wake"
                ).apply {
                    setReferenceCounted(false)
                }
            }
            streamWakeLock?.acquire(timeoutMs)
        } catch (_: Exception) {}
    }

    private fun releaseStreamWakeLock() {
        try {
            if (streamWakeLock?.isHeld == true) {
                streamWakeLock?.release()
            }
        } catch (_: Exception) {}
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action

        if (action == ACTION_DECLINE) {
            val callId = intent.getStringExtra("call_id") ?: ""
            val callerName = intent.getStringExtra("caller_name") ?: "Panggilan"
            releaseCallWakeLock()
            LajuRingtonePlayer.stopCurrentRingtone()
            if (callId.isNotEmpty()) {
                markCallDone(callId)
                declineCallInBackground(callId)
            }
            try {
                val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(NOTIFICATION_ID_CALL)
                nm.cancel(9999)
            } catch (_: Exception) {}

            MainActivity.instance?.let { activity ->
                activity.markCallHandled(callId)
                activity.dispatchCallAction(callId, "decline", callerName = callerName)
            }
            return START_NOT_STICKY
        }

        if (action == ACTION_STOP) {
            stoppedByUser = true
            currentToken = ""
            try {
                val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.edit().remove(KEY_TOKEN).apply()
            } catch (_: Exception) {}
            releaseCallWakeLock()
            releaseStreamWakeLock()
            stopStream()
            cancelWatchdog(applicationContext)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
            } catch (_: Exception) {}
            stopSelf()
            return START_NOT_STICKY
        }

        stoppedByUser = false

        // Satisfy startForeground contract if started via startForegroundService, then immediately dismiss
        // This ensures zero persistent notifications exist in status bar or drawer while idle
        dismissForegroundSyncNotification()

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val intentToken = intent?.getStringExtra(KEY_TOKEN) ?: ""
        val isAuthenticated = flutterPrefs.getBoolean("flutter.laju_is_authenticated", false)
        if (!isAuthenticated && intentToken.isEmpty()) {
            stopStream()
            cancelWatchdog(applicationContext)
            stopSelf()
            return START_NOT_STICKY
        }

        // Always re-arm the 15-minute watchdog on every authenticated service start/wakeup
        scheduleWatchdog(applicationContext)

        val baseUrl = intent?.getStringExtra(KEY_BASE_URL) ?: prefs.getString(KEY_BASE_URL, "") ?: ""
        val flutterToken = flutterPrefs.getString("flutter.laju_auth_token", "") ?: ""
        val savedToken = prefs.getString(KEY_TOKEN, "") ?: ""
        val token = when {
            intentToken.isNotEmpty() -> intentToken
            flutterToken.isNotEmpty() -> flutterToken
            else -> savedToken
        }

        if (baseUrl.isNotEmpty() && token.isNotEmpty()) {
            prefs.edit().putString(KEY_BASE_URL, baseUrl).putString(KEY_TOKEN, token).apply()
            startPushStream(baseUrl, token)
        }

        return START_STICKY
    }

    private fun dismissForegroundSyncNotification() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            val syncChannel = NotificationChannel(
                CHANNEL_BACKGROUND,
                "Layanan Latar Belakang LAJU",
                NotificationManager.IMPORTANCE_MIN
            ).apply {
                description = "Layanan latar belakang senyap"
                setShowBadge(false)
                enableLights(false)
                enableVibration(false)
                setSound(null, null)
            }
            nm.createNotificationChannel(syncChannel)

            val emptyNotif = NotificationCompat.Builder(this, CHANNEL_BACKGROUND)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("")
                .setContentText("")
                .setPriority(NotificationCompat.PRIORITY_MIN)
                .setSilent(true)
                .build()

            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    startForeground(
                        NOTIFICATION_ID_SYNC,
                        emptyNotif,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                    )
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID_SYNC,
                        emptyNotif,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                    )
                } else {
                    startForeground(NOTIFICATION_ID_SYNC, emptyNotif)
                }

                // Immediately remove from notification bar & drawer - 100% clean and silent, zero notification in drawer
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
                nm.cancel(NOTIFICATION_ID_SYNC)
                nm.cancel(9001)
            } catch (_: Exception) {}
        }
    }

    private fun isConnectedToWifi(): Boolean {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val network = cm.activeNetwork ?: return false
            val caps = cm.getNetworkCapabilities(network) ?: return false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        } else {
            @Suppress("DEPRECATION")
            val info = cm.activeNetworkInfo
            @Suppress("DEPRECATION")
            info != null && info.type == ConnectivityManager.TYPE_WIFI
        }
    }

    private fun registerNetworkCallback() {
        if (networkCallback != null) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            networkCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    val handle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) network.networkHandle else network.hashCode().toLong()
                    val prev = lastNetworkHandle
                    lastNetworkHandle = handle
                    // Skip initial callback fired immediately upon registerDefaultNetworkCallback()
                    // to avoid tearing down and double-connecting a freshly established SSE stream.
                    if (prev == null && isRunning && streamThread?.isAlive == true) {
                        return
                    }
                    if (prev != handle) {
                        // Real network transition (Wi-Fi <-> Cellular or recovery after loss)
                        restartStreamImmediately()
                    }
                }

                override fun onLost(network: Network) {
                    val handle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) network.networkHandle else network.hashCode().toLong()
                    if (lastNetworkHandle == handle) {
                        lastNetworkHandle = null
                        interruptCurrentConnection()
                    }
                }
            }
            try {
                cm.registerDefaultNetworkCallback(networkCallback!!)
            } catch (_: Exception) {}
        }
    }

    private fun unregisterNetworkCallback() {
        networkCallback?.let {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                try {
                    cm?.unregisterNetworkCallback(it)
                } catch (_: Exception) {}
            }
        }
        networkCallback = null
    }

    private fun interruptCurrentConnection() {
        try {
            activeConnection?.disconnect()
        } catch (_: Exception) {}
    }

    private fun restartStreamImmediately() {
        if (!isRunning) {
            val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val bUrl = prefs.getString(KEY_BASE_URL, "") ?: ""
            val tok = resolveLatestToken(prefs.getString(KEY_TOKEN, "") ?: "")
            if (bUrl.isNotEmpty() && tok.isNotEmpty()) {
                startPushStream(bUrl, tok)
            }
            return
        }
        lastStreamActivityMs = 0L
        interruptCurrentConnection()
    }

    private fun resolveLatestToken(fallback: String): String {
        return try {
            val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val flutterTok = flutterPrefs.getString("flutter.laju_auth_token", "") ?: ""
            if (flutterTok.isNotEmpty()) flutterTok else fallback
        } catch (_: Exception) {
            fallback
        }
    }

    private fun tryRefreshTokenInBackground(rawBase: String, oldToken: String): String? {
        var conn: HttpURLConnection? = null
        return try {
            val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val isAuthenticated = flutterPrefs.getBoolean("flutter.laju_is_authenticated", true)
            if (!isAuthenticated) return null

            val latestFlutterTok = flutterPrefs.getString("flutter.laju_auth_token", "") ?: ""
            if (latestFlutterTok.isNotEmpty() && latestFlutterTok != oldToken) {
                getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_TOKEN, latestFlutterTok)
                    .apply()
                return latestFlutterTok
            }

            val deviceUuid = flutterPrefs.getString("flutter.laju_local_device_uuid", "") ?: ""
            if (deviceUuid.isEmpty()) return null

            val url = URL("$rawBase/auth/refresh-device")
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                setRequestProperty("Authorization", "Bearer $oldToken")
                setRequestProperty("Content-Type", "application/json")
                connectTimeout = 10000
                readTimeout = 10000
                doOutput = true
                doInput = true
            }
            val bodyJson = JSONObject().apply {
                put("deviceUuid", deviceUuid)
                put("deviceName", "Mobile Device")
            }.toString()
            conn.outputStream.use { os ->
                os.write(bodyJson.toByteArray(Charsets.UTF_8))
                os.flush()
            }

            if (conn.responseCode in 200..201) {
                val respStr = BufferedReader(InputStreamReader(conn.inputStream)).use { it.readText() }
                val respObj = JSONObject(respStr)
                val dataObj = respObj.optJSONObject("data") ?: respObj
                val newTok = dataObj.optString("accessToken", dataObj.optString("token", ""))
                if (newTok.isNotEmpty()) {
                    getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        .edit()
                        .putString(KEY_TOKEN, newTok)
                        .apply()
                    flutterPrefs.edit().putString("flutter.laju_auth_token", newTok).apply()
                    return newTok
                }
            }
            null
        } catch (_: Exception) {
            null
        } finally {
            try { conn?.disconnect() } catch (_: Exception) {}
        }
    }

    private fun ensureNotificationChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager

            // Calls Channel
            val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val callAttrs = AudioAttributes.Builder()
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                .build()

            val callChannel = NotificationChannel(
                CHANNEL_CALLS,
                "Panggilan Masuk LAJU",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Notifikasi panggilan suara dan video masuk"
                setSound(ringtoneUri, callAttrs)
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 800, 400, 800, 400, 800)
                lockscreenVisibility = NotificationCompat.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(callChannel)

            // Clean up legacy channels
            try {
                nm.deleteNotificationChannel("laju_messages")
                nm.deleteNotificationChannel("laju_messages_v2")
            } catch (_: Exception) {}

            // Messages Channel: IMPORTANCE_HIGH + vibration enabled so Android/OEMs always display heads-up & shade notifications,
            // while sound stays null so LAJU's custom ringtone never overlaps with OS default sound.
            val msgChannel = NotificationChannel(
                CHANNEL_MESSAGES,
                "Pesan Masuk LAJU",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Notifikasi pesan baru terenkripsi"
                setSound(null, null)
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 140)
                enableLights(true)
                setShowBadge(true)
                lockscreenVisibility = NotificationCompat.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(msgChannel)
        }
    }

    private fun startPushStream(baseUrl: String, token: String) {
        val myGen: Long
        val effectiveToken = resolveLatestToken(token)
        synchronized(streamLock) {
            val now = System.currentTimeMillis()
            val isStreamHealthy = isRunning &&
                streamThread?.isAlive == true &&
                (now - lastStreamActivityMs) < currentHealthyThresholdMs &&
                effectiveToken == currentToken &&
                baseUrl == currentBaseUrl

            if (isStreamHealthy) return

            stopStreamLocked()
            myGen = streamGeneration.incrementAndGet()
            isRunning = true
            currentToken = effectiveToken
            currentBaseUrl = baseUrl
            lastStreamActivityMs = now

            streamThread = thread(start = true, isDaemon = true) {
                var retryDelay = 2000L

                while (isRunning && streamGeneration.get() == myGen) {
                    var conn: HttpURLConnection? = null
                    var reader: BufferedReader? = null

                    try {
                        acquireStreamWakeLock(12000L)
                        currentToken = resolveLatestToken(currentToken)

                        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        val sinceTs = prefs.getLong(KEY_LAST_EVENT_TS, System.currentTimeMillis() - 15 * 60 * 1000L)

                        val cleanBase = if (baseUrl.endsWith("/")) baseUrl.substring(0, baseUrl.length - 1) else baseUrl
                        val rawBase = if (cleanBase.endsWith("/api/v1")) cleanBase.substring(0, cleanBase.length - 7) else cleanBase
                        // Adaptive heartbeat: 90s on Wi-Fi (loose router NAT, ~40% fewer packets) vs 55s on cellular
                        val onWifi = isConnectedToWifi()
                        val hbSec = if (onWifi) 90 else 55
                        val readTimeoutMs = if (onWifi) 205_000 else 135_000
                        currentHealthyThresholdMs = if (onWifi) 220_000L else 150_000L

                        val streamUrl = "$rawBase/devices/push-stream?since=$sinceTs&hb=$hbSec"
                        val url = URL(streamUrl)

                        conn = (url.openConnection() as HttpURLConnection).apply {
                            requestMethod = "GET"
                            setRequestProperty("Authorization", "Bearer $currentToken")
                            setRequestProperty("Accept", "text/event-stream")
                            setRequestProperty("Cache-Control", "no-cache")
                            connectTimeout = 15000
                            readTimeout = readTimeoutMs
                            doInput = true
                        }
                        if (streamGeneration.get() != myGen) break
                        activeConnection = conn

                        val code = conn.responseCode
                        if (code == 200) {
                            retryDelay = 2000L // Reset exponential backoff on healthy stream
                            lastStreamActivityMs = System.currentTimeMillis()
                            // Release handshake WakeLock immediately; kernel socket wait wakes CPU on incoming bytes
                            releaseStreamWakeLock()
                            reader = BufferedReader(InputStreamReader(conn.inputStream))

                            var line: String? = null
                            // Blocking readLine on kernel socket wait: 0.0% CPU utilization
                            while (isRunning && streamGeneration.get() == myGen && reader.readLine().also { line = it } != null) {
                                lastStreamActivityMs = System.currentTimeMillis()
                                val l = line?.trim() ?: continue
                                if (l.startsWith("data:")) {
                                    acquireStreamWakeLock(6000L)
                                    try {
                                        val dataStr = l.substring(5).trim()
                                        handlePushEvent(dataStr)
                                    } finally {
                                        releaseStreamWakeLock()
                                    }
                                }
                            }
                        } else if (code == 401) {
                            // Attempt background token refresh before giving up
                            val refreshed = tryRefreshTokenInBackground(rawBase, currentToken)
                            if (!refreshed.isNullOrEmpty()) {
                                currentToken = refreshed
                                retryDelay = 1500L
                            } else {
                                val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                                val stillAuth = flutterPrefs.getBoolean("flutter.laju_is_authenticated", true)
                                if (!stillAuth) {
                                    isRunning = false
                                    break
                                }
                                retryDelay = 30000L
                            }
                        } else if (code == 429 || code == 503) {
                            // Server is load-shedding or rate-limiting: back off smoothly
                            retryDelay = retryDelay.coerceAtLeast(5000L)
                        }
                    } catch (_: Exception) {
                        // Normal network timeout / transition handover
                    } finally {
                        try { reader?.close() } catch (_: Exception) {}
                        try { conn?.disconnect() } catch (_: Exception) {}
                        if (activeConnection === conn) {
                            activeConnection = null
                        }
                        releaseStreamWakeLock()
                    }

                    if (isRunning && streamGeneration.get() == myGen) {
                        try {
                            // Exponential backoff + ±30% random jitter prevents thundering-herd OOM on server restarts
                            val jitterRange = (retryDelay * 0.3).toLong().coerceAtLeast(500L)
                            val jitter = kotlin.random.Random.nextLong(-jitterRange, jitterRange + 1L)
                            val sleepMs = (retryDelay + jitter).coerceIn(1000L, 35000L)
                            Thread.sleep(sleepMs)
                            retryDelay = (retryDelay * 2L).coerceAtMost(30000L)
                        } catch (_: Exception) {}
                    }
                }
            }
        }
    }

    private fun stopStream() {
        synchronized(streamLock) {
            stopStreamLocked()
        }
    }

    private fun stopStreamLocked() {
        streamGeneration.incrementAndGet()
        isRunning = false
        interruptCurrentConnection()
        try {
            streamThread?.interrupt()
        } catch (_: Exception) {}
        streamThread = null
    }

    private fun updateLastEventTimestamp(eventTs: Long = 0L) {
        try {
            val now = System.currentTimeMillis()
            val ts = if (eventTs > 0L && eventTs <= now + 60000L) eventTs else now
            val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val prev = prefs.getLong(KEY_LAST_EVENT_TS, 0L)
            if (ts >= prev) {
                prefs.edit().putLong(KEY_LAST_EVENT_TS, ts).apply()
            }
        } catch (_: Exception) {}
    }

    private fun handlePushEvent(jsonStr: String) {
        try {
            val obj = JSONObject(jsonStr)
            val type = obj.optString("type", "")
            val eventTs = obj.optLong("timestamp", System.currentTimeMillis())

            if (type != "CONNECTED") {
                updateLastEventTimestamp(eventTs)
            }

            when (type) {
                "CALL_INCOMING" -> {
                    val callId = obj.optString("callId", "")
                    val callerName = obj.optString("initiatorName", "Kontak")
                    val isVideo = obj.optBoolean("isVideo", false)

                    // Ignore stale CALL_INCOMING events (> 60s old) or calls already handled/declined
                    if (eventTs > 0L && (System.currentTimeMillis() - eventTs) > 60_000L) {
                        return
                    }
                    if (callId.isNotEmpty() && (isEventAlreadyHandled("call_done_$callId") || !markEventNotified("call_in_$callId"))) {
                        return
                    }

                    if (MainActivity.isAppInForeground) {
                        // App is active and open: DO NOT show system heads-up notification from the top (no duplicate!)
                        try {
                            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                            nm.cancel(NOTIFICATION_ID_CALL)
                            nm.cancel(9999)
                        } catch (_: Exception) {}

                        // Directly dispatch to MainActivity to display non-blocking in-app floating banner
                        MainActivity.instance?.let { activity ->
                            activity.dispatchCallAction(callId, "incoming_call", isVideo, callerName, fromSystemIntent = false)
                        }
                    } else {
                        // App is in background or screen is locked:
                        // Acquire WakeLock with a 15-second safety timeout to turn on the screen
                        try {
                            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                            releaseCallWakeLock()
                            callWakeLock = pm?.newWakeLock(
                                PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                                "laju:incoming_call_wake"
                            )?.apply {
                                setReferenceCounted(false)
                                acquire(15000L)
                            }
                        } catch (_: Exception) {}

                        // Show system incoming call notification with fullScreenIntent on lockscreen/background
                        showIncomingCallNotification(callId, callerName, isVideo)
                    }
                }
                "CALL_MISSED" -> {
                    val callId = obj.optString("callId", "")
                    val convId = obj.optString("conversationId", callId)
                    val callerName = obj.optString("initiatorName", "Kontak")
                    val isVideo = obj.optBoolean("isVideo", false)

                    releaseCallWakeLock()
                    try {
                        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                        nm.cancel(NOTIFICATION_ID_CALL)
                    } catch (_: Exception) {}

                    if (callId.isNotEmpty() && !markEventNotified("call_missed_$callId")) {
                        return
                    }

                    if (!MainActivity.isAppInForeground) {
                        val preview = if (isVideo) "📹 Panggilan video tak terjawab" else "📞 Panggilan suara tak terjawab"
                        showMessageNotification(convId.ifEmpty { "missed_$callId" }, callerName, preview)
                    }
                }
                "NEW_MESSAGE" -> {
                    val isSilent = obj.optBoolean("isSilent", false)
                    if (isSilent) return

                    val msgObj = obj.optJSONObject("message")
                    val senderUserId = msgObj?.optString("senderUserId", "") ?: ""
                    val msgId = obj.optString("messageId", msgObj?.optString("id", "") ?: "")

                    val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                    val currentUserId = flutterPrefs.getString("flutter.laju_user_id", "") 
                        ?: getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).getString("current_user_id", "") ?: ""

                    if (currentUserId.isNotEmpty() && senderUserId == currentUserId) {
                        // Silent sync: sender must NOT get a notification banner for their own outgoing messages!
                        return
                    }

                    if (msgId.isNotEmpty() && !markEventNotified("msg_$msgId")) {
                        return
                    }

                    val convId = obj.optString("conversationId", "")
                    val senderName = obj.optString("senderName", "Pesan Baru")
                    val preview = obj.optString("preview", "Pesan baru terenkripsi")
                    val isGroup = obj.optBoolean("isGroup", convId.startsWith("grp-"))

                    val isActiveChat = MainActivity.isAppInForeground &&
                        MainActivity.activeConversationId != null &&
                        (MainActivity.activeConversationId == convId ||
                         (senderUserId.isNotEmpty() && MainActivity.activeConversationId == "conv-$senderUserId"))

                    if (isActiveChat) {
                        // User is currently inside this chat detail:
                        // Suppress system heads-up notification and ringtone completely; live update directly in Flutter
                        MainActivity.instance?.dispatchPushMessage(convId, senderName, preview)
                        return
                    }

                    if (MainActivity.isAppInForeground) {
                        // App is active and open on another screen:
                        // Dispatch to Flutter to display the smooth in-app floating banner (no duplicate Android heads-up notification!)
                        MainActivity.instance?.dispatchPushMessage(convId, senderName, preview)
                        return
                    }

                    // App is in background or device is locked: post silent native banner + play LAJU ringtone once
                    showMessageNotification(convId, senderName, preview, isGroup)
                    MainActivity.instance?.dispatchPushMessage(convId, senderName, preview)
                }
                "MESSAGE_SYNC" -> {
                    val convId = obj.optString("conversationId", "")
                    val senderName = obj.optString("senderName", "")
                    val preview = obj.optString("preview", "")
                    MainActivity.instance?.dispatchPushMessage(convId, senderName, preview)
                }
                "CALL_ENDED", "CALL_REJECTED" -> {
                    val callId = obj.optString("callId", "")
                    if (callId.isNotEmpty()) {
                        markCallDone(callId)
                    }
                    releaseCallWakeLock()
                    val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                    nm.cancel(NOTIFICATION_ID_CALL)
                    nm.cancel(9999)
                    LajuRingtonePlayer.stopCurrentRingtone()
                    MainActivity.instance?.let { activity ->
                        if (callId.isNotEmpty()) {
                            activity.markCallHandled(callId)
                        }
                        activity.stopCallTone()
                        activity.disableShowWhenLocked()
                        activity.dispatchCallAction(
                            callId,
                            if (type == "CALL_REJECTED") "rejected" else "ended"
                        )
                    }
                }
                "SYSTEM_ANNOUNCEMENT" -> {
                    val title = obj.optString("title", "Pengumuman Resmi")
                    val content = obj.optString("content", "")
                    showAnnouncementNotification(title, content)
                }
                "LAJU_VERIFY_OTP" -> {
                    val requestId = obj.optString("requestId", "")
                    if (requestId.isNotEmpty() && !markEventNotified("otp_$requestId")) {
                        return
                    }
                    if (!MainActivity.isAppInForeground) {
                        val appName = obj.optString("appName", "LAJU Verify")
                        val purpose = obj.optString("purpose", "LOGIN")
                        // Never expose raw 6-digit OTP code on lockscreen notification
                        showMessageNotification(
                            "laju_verify",
                            "LAJU Verify • $appName",
                            "Kode verifikasi $purpose baru masuk. Ketuk untuk membuka LAJU Verify.",
                            false
                        )
                    }
                }
                "EXTERNAL_AUTH_CHALLENGE" -> {
                    val requestId = obj.optString("requestId", "")
                    if (requestId.isNotEmpty() && !markEventNotified("chg_$requestId")) {
                        return
                    }
                    if (!MainActivity.isAppInForeground) {
                        val appName = obj.optString("appName", "LAJU Verify")
                        val purpose = obj.optString("purpose", "LOGIN")
                        showMessageNotification(
                            "laju_verify",
                            "LAJU Verify • $appName",
                            "Permintaan persetujuan $purpose baru. Ketuk untuk meninjau.",
                            false
                        )
                    }
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private fun releaseCallWakeLock() {
        try {
            if (callWakeLock?.isHeld == true) {
                callWakeLock?.release()
            }
        } catch (_: Exception) {}
        callWakeLock = null
    }

    private fun showIncomingCallNotification(callId: String, callerName: String, isVideo: Boolean) {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager

        // Fullscreen & Content Intent (Opens Incoming Call UI without auto-answering)
        val incomingCallIntent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("laju_type", "call")
            putExtra("laju_id", callId)
            putExtra("laju_caller_name", callerName)
            putExtra("laju_is_video", isVideo)
            putExtra("laju_action", "incoming_call")
        }
        val incomingCallPendingIntent = PendingIntent.getActivity(
            this,
            100,
            incomingCallIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Answer intent (ONLY triggered when user explicitly taps "Jawab" button on notification)
        val answerIntent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("laju_type", "call")
            putExtra("laju_id", callId)
            putExtra("laju_caller_name", callerName)
            putExtra("laju_is_video", isVideo)
            putExtra("laju_action", "answer")
        }
        val answerPendingIntent = PendingIntent.getActivity(
            this,
            101,
            answerIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Decline intent (Triggered when user taps "Tolak" button on notification)
        val declineIntent = Intent(this, LajuPushService::class.java).apply {
            action = ACTION_DECLINE
            putExtra("call_id", callId)
            putExtra("caller_name", callerName)
        }
        val declinePendingIntent = PendingIntent.getService(
            this,
            102,
            declineIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val title = callerName
        val content = if (isVideo) "Panggilan video masuk..." else "Panggilan suara masuk..."

        val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val callVibrateMode = flutterPrefs.getString("flutter.notif_call_vibrate", "Panjang") ?: "Panjang"
        val callVibratePattern: LongArray? = when (callVibrateMode) {
            "Mati" -> null
            "Pendek" -> longArrayOf(0, 300, 400, 300)
            "Default" -> longArrayOf(0, 500, 400, 500)
            else -> longArrayOf(0, 800, 400, 800, 400, 800)
        }

        val callerPerson = Person.Builder()
            .setName(callerName)
            .setImportant(true)
            .build()

        val builder = NotificationCompat.Builder(this, CHANNEL_CALLS)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(content)
            .setColor(android.graphics.Color.parseColor("#00C896"))
            .setColorized(true)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setSound(ringtoneUri)
            .setFullScreenIntent(incomingCallPendingIntent, true)
            .setContentIntent(incomingCallPendingIntent)
            .setAutoCancel(false)
            .setOngoing(true)
            .setStyle(
                NotificationCompat.CallStyle.forIncomingCall(
                    callerPerson,
                    declinePendingIntent,
                    answerPendingIntent
                )
            )
        if (callVibratePattern != null) {
            builder.setVibrate(callVibratePattern)
        } else {
            builder.setVibrate(longArrayOf(0L))
        }

        nm.notify(NOTIFICATION_ID_CALL, builder.build())
    }

    private fun canPostNotifications(): Boolean {
        if (!NotificationManagerCompat.from(this).areNotificationsEnabled()) {
            return false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        }
        return true
    }

    private fun showMessageNotification(conversationId: String, senderName: String, preview: String, isGroup: Boolean = false) {
        if (!canPostNotifications()) {
            return
        }
        ensureNotificationChannels()
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager

        val intent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("laju_type", "chat")
            putExtra("laju_id", conversationId)
        }
        val notifId = if (conversationId.isNotEmpty()) conversationId.hashCode() else (System.currentTimeMillis() % 100000).toInt()
        val pendingIntent = PendingIntent.getActivity(
            this,
            notifId,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val appLockEnabled = flutterPrefs.getBoolean("flutter.app_lock_enabled", false)
        val showPreview = flutterPrefs.getBoolean("flutter.app_lock_show_preview", false)
        val hidePreview = appLockEnabled && !showPreview
        val displayPreview = if (hidePreview) "Pesan baru terenkripsi" else preview

        val highPriorityKey = if (isGroup) "flutter.notif_group_high_priority" else "flutter.notif_msg_high_priority"
        val highPriority = flutterPrefs.getBoolean(highPriorityKey, true)
        val popupSetting = flutterPrefs.getString("flutter.notif_msg_popup", "Tanpa popup") ?: "Tanpa popup"
        val isScreenOn = try {
            (getSystemService(POWER_SERVICE) as? PowerManager)?.isInteractive ?: true
        } catch (_: Exception) {
            true
        }
        val popupBoost = (popupSetting == "Selalu tampilkan popup") ||
            (popupSetting == "Hanya saat layar mati" && !isScreenOn) ||
            (popupSetting == "Hanya saat layar aktif" && isScreenOn)
        val notifPriority = when {
            popupBoost -> NotificationCompat.PRIORITY_MAX
            highPriority -> NotificationCompat.PRIORITY_HIGH
            else -> NotificationCompat.PRIORITY_DEFAULT
        }

        val vibrateKey = if (isGroup) "flutter.notif_group_vibrate" else "flutter.notif_msg_vibrate"
        val vibrateMode = flutterPrefs.getString(vibrateKey, "Default") ?: "Default"
        val vibratePattern: LongArray = when (vibrateMode) {
            "Mati" -> longArrayOf(0L)
            "Pendek" -> longArrayOf(0, 80)
            "Panjang" -> longArrayOf(0, 350, 150, 350)
            else -> longArrayOf(0, 180)
        }

        val lightKey = if (isGroup) "flutter.notif_group_light" else "flutter.notif_msg_light"
        val lightPref = flutterPrefs.getString(lightKey, "Putih") ?: "Putih"
        val ledColor: Int? = when (lightPref) {
            "Tidak ada" -> null
            "Merah" -> android.graphics.Color.RED
            "Kuning" -> android.graphics.Color.YELLOW
            "Hijau" -> android.graphics.Color.GREEN
            "Sian" -> android.graphics.Color.CYAN
            "Biru" -> android.graphics.Color.BLUE
            "Ungu" -> android.graphics.Color.MAGENTA
            else -> android.graphics.Color.WHITE
        }

        val builder = NotificationCompat.Builder(this, CHANNEL_MESSAGES)
            .setSmallIcon(R.drawable.ic_stat_laju)
            .setColor(android.graphics.Color.parseColor("#00C896"))
            .setContentTitle(senderName)
            .setContentText(displayPreview)
            .setStyle(NotificationCompat.BigTextStyle().bigText(displayPreview))
            .setPriority(notifPriority)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setVisibility(
                if (hidePreview) NotificationCompat.VISIBILITY_PRIVATE else NotificationCompat.VISIBILITY_PUBLIC
            )
            .setWhen(System.currentTimeMillis())
            .setShowWhen(true)
            .setOnlyAlertOnce(false)
            .setSound(null)
            .setVibrate(vibratePattern)
            .setContentIntent(pendingIntent)
            .setAutoCancel(true)

        if (ledColor != null) {
            builder.setLights(ledColor, 500, 1500)
        }

        nm.notify(notifId, builder.build())
        LajuRingtonePlayer.playIncomingMessageAlert(applicationContext, isGroup = isGroup, skipVibrate = true)
    }

    private fun showAnnouncementNotification(title: String, content: String) {
        if (!canPostNotifications()) {
            return
        }
        ensureNotificationChannels()
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager

        val intent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("laju_type", "announcement")
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            System.currentTimeMillis().toInt(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, CHANNEL_MESSAGES)
            .setSmallIcon(R.drawable.ic_stat_laju)
            .setColor(android.graphics.Color.parseColor("#00C896"))
            .setContentTitle("📢 $title")
            .setContentText(content)
            .setStyle(NotificationCompat.BigTextStyle().bigText(content))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setSound(null)
            .setVibrate(longArrayOf(0, 140))
            .setDefaults(NotificationCompat.DEFAULT_LIGHTS)
            .setContentIntent(pendingIntent)
            .setAutoCancel(true)

        val notifId = (System.currentTimeMillis() % 100000).toInt() + 1000
        nm.notify(notifId, builder.build())
        LajuRingtonePlayer.playIncomingMessageAlert(applicationContext, isGroup = false, skipVibrate = true)
    }

    private fun declineCallInBackground(callId: String) {
        thread {
            try {
                val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val baseUrl = prefs.getString(KEY_BASE_URL, "") ?: ""
                var token = resolveLatestToken(prefs.getString(KEY_TOKEN, "") ?: "")
                if (baseUrl.isNotEmpty() && token.isNotEmpty()) {
                    val cleanBase = if (baseUrl.endsWith("/")) baseUrl.substring(0, baseUrl.length - 1) else baseUrl
                    val rawBase = if (cleanBase.endsWith("/api/v1")) cleanBase.substring(0, cleanBase.length - 7) else cleanBase

                    fun sendReject(authTok: String): Int {
                        val url = URL("$rawBase/calls/$callId/reject")
                        val conn = (url.openConnection() as HttpURLConnection).apply {
                            requestMethod = "POST"
                            setRequestProperty("Authorization", "Bearer $authTok")
                            setRequestProperty("Content-Type", "application/json")
                            connectTimeout = 7000
                            readTimeout = 7000
                            doOutput = true
                        }
                        return try {
                            conn.outputStream.use { os ->
                                os.write("{}".toByteArray(Charsets.UTF_8))
                                os.flush()
                            }
                            conn.responseCode
                        } finally {
                            try { conn.disconnect() } catch (_: Exception) {}
                        }
                    }

                    val code = sendReject(token)
                    if (code == 401) {
                        val refreshed = tryRefreshTokenInBackground(rawBase, token)
                        if (!refreshed.isNullOrEmpty()) {
                            token = refreshed
                            sendReject(token)
                        }
                    }
                }
            } catch (_: Exception) {}
        }
    }

    private fun scheduleImmediateRestart() {
        try {
            val flutterPrefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val isAuthenticated = flutterPrefs.getBoolean("flutter.laju_is_authenticated", true)
            if (!isAuthenticated) return

            scheduleWatchdog(applicationContext)

            val restartIntent = Intent(applicationContext, LajuPushReceiver::class.java).apply {
                action = ACTION_RESTART
            }
            val restartPendingIntent = PendingIntent.getBroadcast(
                applicationContext,
                1001,
                restartIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val alarmManager = getSystemService(Context.ALARM_SERVICE) as? android.app.AlarmManager
            val triggerAt = System.currentTimeMillis() + 2000L
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                try {
                    alarmManager?.setExactAndAllowWhileIdle(android.app.AlarmManager.RTC_WAKEUP, triggerAt, restartPendingIntent)
                } catch (_: SecurityException) {
                    alarmManager?.setAndAllowWhileIdle(android.app.AlarmManager.RTC_WAKEUP, triggerAt, restartPendingIntent)
                }
            } else {
                alarmManager?.set(android.app.AlarmManager.RTC_WAKEUP, triggerAt, restartPendingIntent)
            }
        } catch (_: Exception) {}
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        scheduleImmediateRestart()
    }

    override fun onDestroy() {
        if (activeInstance === this) activeInstance = null
        releaseCallWakeLock()
        releaseStreamWakeLock()
        unregisterNetworkCallback()
        stopStream()
        if (!stoppedByUser) {
            scheduleImmediateRestart()
        }
        super.onDestroy()
    }
}

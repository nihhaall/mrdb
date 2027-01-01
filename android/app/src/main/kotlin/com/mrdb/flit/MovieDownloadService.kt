package com.mrdb.flit

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.os.PowerManager
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.PriorityBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt

object MovieDownloadStore {
    private const val FILE_NAME = "mrdb_downloads.json"
    private val lock = Any()

    fun readAll(context: Context): List<JSONObject> {
        synchronized(lock) {
            val file = File(context.filesDir, FILE_NAME)
            if (!file.exists()) return emptyList()
            return try {
                val raw = file.readText()
                if (raw.isBlank()) return emptyList()
                val arr = JSONArray(raw)
                val list = ArrayList<JSONObject>(arr.length())
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i)
                    if (obj != null && obj.optString("id").isNotBlank()) {
                        list.add(obj)
                    }
                }
                list
            } catch (_: Exception) {
                emptyList()
            }
        }
    }

    fun writeAll(context: Context, items: List<JSONObject>) {
        synchronized(lock) {
            val arr = JSONArray()
            for (item in items) {
                arr.put(item)
            }
            val target = File(context.filesDir, FILE_NAME)
            val tmp = File(context.filesDir, "$FILE_NAME.tmp")
            tmp.writeText(arr.toString())
            if (!tmp.renameTo(target)) {
                target.writeText(arr.toString())
                tmp.delete()
            }
        }
    }

    fun upsert(context: Context, record: JSONObject) {
        synchronized(lock) {
            val id = record.optString("id")
            if (id.isBlank()) return
            val existing = readAll(context).toMutableList()
            val idx = existing.indexOfFirst { it.optString("id") == id }
            if (idx >= 0) {
                existing[idx] = record
            } else {
                existing.add(0, record)
            }
            writeAll(context, existing)
        }
    }

    fun findById(context: Context, id: String): JSONObject? {
        synchronized(lock) {
            return readAll(context).firstOrNull { it.optString("id") == id }
                ?.let { JSONObject(it.toString()) }
        }
    }

    fun removeById(context: Context, id: String): JSONObject? {
        synchronized(lock) {
            val existing = readAll(context).toMutableList()
            val idx = existing.indexOfFirst { it.optString("id") == id }
            if (idx < 0) return null
            val removed = existing.removeAt(idx)
            writeAll(context, existing)
            return removed
        }
    }

    fun normalizeStaleStates(context: Context, activeId: String?): Boolean {
        synchronized(lock) {
            val existing = readAll(context).toMutableList()
            var changed = false
            val now = System.currentTimeMillis()
            for (item in existing) {
                val id = item.optString("id")
                val status = item.optString("status")
                if ((status == "downloading" || status == "queued" || status == "waiting_network") &&
                    id != activeId
                ) {
                    item.put("status", "paused")
                    item.put("speedBytesPerSec", 0.0)
                    item.put("activeConnections", 0)
                    item.put("updatedAt", now)
                    changed = true
                }
            }
            if (changed) writeAll(context, existing)
            return changed
        }
    }

    fun toJsonString(context: Context): String {
        val list = readAll(context)
        val arr = JSONArray()
        for (item in list) arr.put(item)
        return arr.toString()
    }
}

class MovieDownloadService : Service() {

    companion object {
        const val ACTION_ENQUEUE = "com.mrdb.flit.action.ENQUEUE_DOWNLOAD"
        const val ACTION_PAUSE = "com.mrdb.flit.action.PAUSE_DOWNLOAD"
        const val ACTION_RESUME = "com.mrdb.flit.action.RESUME_DOWNLOAD"
        const val ACTION_CANCEL = "com.mrdb.flit.action.CANCEL_DOWNLOAD"
        const val ACTION_RETRY = "com.mrdb.flit.action.RETRY_DOWNLOAD"
        const val ACTION_STATE_CHANGED = "com.mrdb.flit.action.DOWNLOAD_STATE_CHANGED"
        const val ACTION_OPEN_DOWNLOADS = "com.mrdb.flit.action.OPEN_DOWNLOADS"

        const val EXTRA_PAYLOAD_JSON = "payload_json"
        const val EXTRA_DOWNLOAD_ID = "download_id"

        private const val PROGRESS_CHANNEL_ID = "mrdb_movie_downloads"
        private const val ALERT_CHANNEL_ID = "mrdb_movie_downloads_alerts"
        private const val FOREGROUND_NOTIFICATION_ID = 89001

        private const val CHUNK_SIZE_BYTES = 4L * 1024L * 1024L // 4 MiB segments -> triggers bot 4-client striping
        private const val MAX_WORKERS = 3
        private const val IO_BUFFER_SIZE = 256 * 1024
        private const val CONNECT_TIMEOUT_MS = 15000
        private const val READ_TIMEOUT_MS = 22000
        private const val MAX_CHUNK_RETRIES = 10

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        var currentActiveId: String? = null
            private set

        fun notificationIdFor(id: String): Int {
            val h = abs(id.hashCode())
            return 89100 + (h % 9000)
        }

        fun enqueue(context: Context, payloadJson: String) {
            val intent = Intent(context, MovieDownloadService::class.java).apply {
                action = ACTION_ENQUEUE
                putExtra(EXTRA_PAYLOAD_JSON, payloadJson)
            }
            ContextCompat.startForegroundService(context, intent)
        }

        fun sendAction(context: Context, action: String, downloadId: String) {
            val intent = Intent(context, MovieDownloadService::class.java).apply {
                this.action = action
                putExtra(EXTRA_DOWNLOAD_ID, downloadId)
            }
            if (action == ACTION_RESUME || action == ACTION_RETRY) {
                ContextCompat.startForegroundService(context, intent)
            } else {
                context.startService(intent)
            }
        }

        fun deleteRecordAndFile(context: Context, id: String, deleteFile: Boolean): Boolean {
            val existing = MovieDownloadStore.findById(context, id) ?: return false
            if (currentActiveId == id) {
                sendAction(context, ACTION_CANCEL, id)
            }
            if (deleteFile) {
                deleteStoredFiles(context, existing)
            }
            MovieDownloadStore.removeById(context, id)
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(notificationIdFor(id))
            } catch (_: Exception) {
            }
            context.sendBroadcast(
                Intent(ACTION_STATE_CHANGED).setPackage(context.packageName)
            )
            return true
        }

        fun clearFinishedRecords(context: Context) {
            val all = MovieDownloadStore.readAll(context)
            val kept = all.filter { item ->
                val st = item.optString("status")
                st == "downloading" ||
                    st == "queued" ||
                    st == "waiting_network" ||
                    st == "paused" ||
                    st == "completed"
            }
            if (kept.size != all.size) {
                MovieDownloadStore.writeAll(context, kept)
                context.sendBroadcast(
                    Intent(ACTION_STATE_CHANGED).setPackage(context.packageName)
                )
            }
        }

        fun deleteStoredFiles(context: Context, record: JSONObject) {
            val contentUriStr = record.optString("contentUri").trim()
            if (contentUriStr.isNotEmpty()) {
                try {
                    context.contentResolver.delete(Uri.parse(contentUriStr), null, null)
                } catch (_: Exception) {
                }
            }
            val filePath = record.optString("filePath").trim()
            if (filePath.isNotEmpty()) {
                try {
                    val f = File(filePath)
                    if (f.exists()) f.delete()
                } catch (_: Exception) {
                }
            }
            val partPath = record.optString("partPath").trim()
            if (partPath.isNotEmpty()) {
                try {
                    val pf = File(partPath)
                    if (pf.exists()) pf.delete()
                } catch (_: Exception) {
                }
            }
        }

        fun sanitizeFileName(rawTitle: String, rawFileName: String, url: String): String {
            val ext = extractExtension(rawFileName).ifEmpty { extractExtension(url) }.ifEmpty { "mkv" }
            val baseSource = rawTitle.trim().ifEmpty { rawFileName.trim() }.ifEmpty { "MRDb_Movie" }
            val withoutExt = baseSource.replace(
                Regex("\\.(mkv|mp4|avi|mov|webm|m4v|ts|flv)$", RegexOption.IGNORE_CASE),
                ""
            )
            val cleaned = withoutExt
                .replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1F]"), " ")
                .replace(Regex("\\s+"), " ")
                .trim()
                .take(120)
                .ifEmpty { "MRDb_Movie" }
            return "$cleaned.$ext"
        }

        private fun extractExtension(name: String): String {
            val clean = name.substringBefore('?').substringBefore('#').trim()
            val dot = clean.lastIndexOf('.')
            if (dot <= 0 || dot >= clean.length - 1) return ""
            val ext = clean.substring(dot + 1).lowercase(Locale.US)
            return if (ext in listOf("mkv", "mp4", "webm", "mov", "avi", "m4v", "ts", "flv")) ext else ""
        }

        /// Mirrors StreamProxyService.normalizeUpstreamUri: turns `/<msg_id>/<name>?hash=<hash>`
        /// into `/<hash><msg_id>` so CDN proxies never block or stall byte-range requests.
        fun normalizeStreamUrl(rawUrl: String): String {
            return try {
                val uri = Uri.parse(rawUrl.trim())
                val segments = uri.pathSegments.filter { it.isNotEmpty() }
                if (segments.size < 2) return rawUrl.trim()
                val first = segments[0].lowercase(Locale.US)
                if (first == "transcode" || first == "watch" || first == "api") {
                    return rawUrl.trim()
                }
                if (!segments[0].all { it.isDigit() }) return rawUrl.trim()
                val hash = uri.getQueryParameter("hash")?.trim().orEmpty()
                if (!Regex("^[A-Za-z0-9_-]{6}$").matches(hash)) return rawUrl.trim()

                val builder = uri.buildUpon().path("/$hash${segments[0]}").clearQuery()
                for (name in uri.queryParameterNames) {
                    if (name == "hash") continue
                    for (v in uri.getQueryParameters(name)) {
                        builder.appendQueryParameter(name, v)
                    }
                }
                builder.build().toString()
            } catch (_: Exception) {
                rawUrl.trim()
            }
        }

        fun publicFolderLabel(): String = "Downloads/MRDb"
    }

    private val workerExecutor = Executors.newSingleThreadExecutor()
    private val segmentPool = Executors.newFixedThreadPool(MAX_WORKERS)
    private val workerLoopActive = AtomicBoolean(false)
    @Volatile
    private var stopReasonForCurrent: String? = null // "pause", "cancel", or "network_lost"
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var inForeground = false
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        ensureChannels()
        registerNetworkCallback()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Keep downloading in foreground service even when user swipes MRDb from Recents.
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        isRunning = false
        currentActiveId = null
        unregisterNetworkCallback()
        releaseLocks()
        segmentPool.shutdownNow()
        workerExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels()
        if (intent == null) {
            val pending = MovieDownloadStore.readAll(this)
                .firstOrNull {
                    val s = it.optString("status")
                    s == "downloading" || s == "queued" || s == "waiting_network"
                }
            if (pending != null) {
                promoteForeground(buildStatusNotification(pending, active = true))
                if (isNetworkAvailable()) {
                    requeueWaitingNetworkItems()
                    kickWorker()
                }
            } else {
                stopSelf()
            }
            return START_STICKY
        }

        when (intent.action) {
            ACTION_ENQUEUE -> {
                val raw = intent.getStringExtra(EXTRA_PAYLOAD_JSON)
                if (!raw.isNullOrBlank()) handleEnqueue(raw)
            }
            ACTION_PAUSE -> {
                val id = intent.getStringExtra(EXTRA_DOWNLOAD_ID).orEmpty()
                if (id.isNotBlank()) handlePause(id)
            }
            ACTION_RESUME, ACTION_RETRY -> {
                val id = intent.getStringExtra(EXTRA_DOWNLOAD_ID).orEmpty()
                if (id.isNotBlank()) handleResume(id)
            }
            ACTION_CANCEL -> {
                val id = intent.getStringExtra(EXTRA_DOWNLOAD_ID).orEmpty()
                if (id.isNotBlank()) handleCancel(id)
            }
        }
        return START_STICKY
    }

    private fun isNetworkAvailable(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val net = cm.activeNetwork ?: return false
            val caps = cm.getNetworkCapabilities(net) ?: return false
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        } catch (_: Exception) {
            true
        }
    }

    private fun registerNetworkCallback() {
        unregisterNetworkCallback()
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    onNetworkBecameAvailable()
                }

                override fun onCapabilitiesChanged(
                    network: Network,
                    networkCapabilities: NetworkCapabilities
                ) {
                    if (networkCapabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                        onNetworkBecameAvailable()
                    }
                }

                override fun onLost(network: Network) {
                    if (!isNetworkAvailable() && currentActiveId != null) {
                        stopReasonForCurrent = "network_lost"
                    }
                }
            }
            cm.registerDefaultNetworkCallback(cb)
            networkCallback = cb
        } catch (_: Exception) {
        }
    }

    private fun unregisterNetworkCallback() {
        val cb = networkCallback ?: return
        networkCallback = null
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            cm.unregisterNetworkCallback(cb)
        } catch (_: Exception) {
        }
    }

    private fun onNetworkBecameAvailable() {
        val resumedAny = requeueWaitingNetworkItems()
        if (resumedAny) {
            broadcastUpdate()
            kickWorker()
        }
    }

    private fun requeueWaitingNetworkItems(): Boolean {
        val all = MovieDownloadStore.readAll(this)
        var changed = false
        val now = System.currentTimeMillis()
        for (item in all) {
            if (item.optString("status") == "waiting_network") {
                item.put("status", "queued")
                item.put("errorMessage", "")
                item.put("updatedAt", now)
                changed = true
            }
        }
        if (changed) {
            MovieDownloadStore.writeAll(this, all)
        }
        return changed
    }

    private fun handleEnqueue(payloadJson: String) {
        try {
            val payload = JSONObject(payloadJson)
            val id = payload.optString("id").trim()
            val url = payload.optString("url").trim()
            if (id.isBlank() || url.isBlank()) return

            val existing = MovieDownloadStore.findById(this, id)
            if (existing != null) {
                val status = existing.optString("status")
                if (status == "downloading" || status == "queued") {
                    promoteForeground(buildStatusNotification(existing, active = true))
                    kickWorker()
                    return
                }
                if (status == "completed") {
                    val fp = existing.optString("filePath")
                    if (fp.isNotBlank() && File(fp).exists()) {
                        broadcastUpdate()
                        return
                    }
                }
                existing.put("url", url)
                existing.put("status", "queued")
                existing.put("errorMessage", "")
                existing.put("activeConnections", 0)
                existing.put("updatedAt", System.currentTimeMillis())
                MovieDownloadStore.upsert(this, existing)
                promoteForeground(buildStatusNotification(existing, active = true))
                broadcastUpdate()
                kickWorker()
                return
            }

            val title = payload.optString("title").trim().ifEmpty { "Movie" }
            val rawFileName = payload.optString("fileName").trim()
            val safeFileName = sanitizeFileName(title, rawFileName, url)
            val now = System.currentTimeMillis()
            val record = JSONObject().apply {
                put("id", id)
                put("title", title)
                put("fileName", safeFileName)
                put("url", url)
                put("thumbUrl", payload.optString("thumbUrl").trim())
                put("quality", payload.optString("quality").trim())
                put("language", payload.optString("language").trim())
                put("progressKey", payload.optString("progressKey").trim())
                put(
                    "disabledAudioIndices",
                    payload.optJSONArray("disabledAudioIndices") ?: JSONArray()
                )
                put("status", "queued")
                put("receivedBytes", 0L)
                put("contiguousBytes", 0L)
                put("totalBytes", payload.optLong("totalBytes", 0L).coerceAtLeast(0L))
                put("speedBytesPerSec", 0.0)
                put("activeConnections", 0)
                put("filePath", "")
                put("contentUri", "")
                put("partPath", "")
                put("relativePath", "Download/MRDb/$safeFileName")
                put("errorMessage", "")
                put("createdAt", now)
                put("updatedAt", now)
            }
            MovieDownloadStore.upsert(this, record)
            promoteForeground(buildStatusNotification(record, active = true))
            broadcastUpdate()
            kickWorker()
        } catch (_: Exception) {
        }
    }

    private fun handlePause(id: String) {
        if (currentActiveId == id) {
            stopReasonForCurrent = "pause"
            return
        }
        val rec = MovieDownloadStore.findById(this, id) ?: return
        val status = rec.optString("status")
        if (status == "queued" || status == "downloading" || status == "waiting_network") {
            rec.put("status", "paused")
            rec.put("speedBytesPerSec", 0.0)
            rec.put("activeConnections", 0)
            rec.put("updatedAt", System.currentTimeMillis())
            MovieDownloadStore.upsert(this, rec)
            showAlertNotification(rec)
            broadcastUpdate()
            stopIfIdle()
        }
    }

    private fun handleResume(id: String) {
        val rec = MovieDownloadStore.findById(this, id) ?: return
        val status = rec.optString("status")
        if (status == "completed") {
            broadcastUpdate()
            return
        }
        rec.put("status", "queued")
        rec.put("errorMessage", "")
        rec.put("speedBytesPerSec", 0.0)
        rec.put("activeConnections", 0)
        rec.put("updatedAt", System.currentTimeMillis())
        MovieDownloadStore.upsert(this, rec)
        cancelAlertNotification(id)
        promoteForeground(buildStatusNotification(rec, active = true))
        broadcastUpdate()
        kickWorker()
    }

    private fun handleCancel(id: String) {
        if (currentActiveId == id) {
            stopReasonForCurrent = "cancel"
            return
        }
        val rec = MovieDownloadStore.findById(this, id) ?: return
        deleteStoredFiles(this, rec)
        MovieDownloadStore.removeById(this, id)
        cancelAlertNotification(id)
        broadcastUpdate()
        stopIfIdle()
    }

    private fun kickWorker() {
        if (!workerLoopActive.compareAndSet(false, true)) return
        workerExecutor.execute {
            try {
                acquireLocks()
                while (true) {
                    val next = pickNextQueuedRecord() ?: break
                    val id = next.optString("id")
                    currentActiveId = id
                    stopReasonForCurrent = null
                    runDownload(next)
                    currentActiveId = null
                    stopReasonForCurrent = null
                }
            } finally {
                currentActiveId = null
                stopReasonForCurrent = null
                releaseLocks()
                workerLoopActive.set(false)
                if (pickNextQueuedRecord() != null) {
                    kickWorker()
                } else {
                    stopIfIdle()
                }
            }
        }
    }

    private fun pickNextQueuedRecord(): JSONObject? {
        val all = MovieDownloadStore.readAll(this)
        return all.firstOrNull { it.optString("status") == "downloading" }
            ?: all.firstOrNull { it.optString("status") == "queued" }
    }

    private fun stopIfIdle() {
        val all = MovieDownloadStore.readAll(this)
        val waitingNet = all.firstOrNull { it.optString("status") == "waiting_network" }
        if (waitingNet != null && currentActiveId == null) {
            promoteForeground(buildStatusNotification(waitingNet, active = true))
            return
        }
        val hasPending = all.any {
            val s = it.optString("status")
            s == "downloading" || s == "queued" || s == "waiting_network"
        }
        if (!hasPending && currentActiveId == null) {
            if (inForeground) {
                ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
                inForeground = false
            }
            stopSelf()
        }
    }

    private data class UpstreamProbe(
        val resolvedUrl: String,
        val totalBytes: Long,
        val supportsRanges: Boolean,
    )

    private fun openFollowingRedirects(
        urlStr: String,
        method: String = "GET",
        rangeHeader: String? = null,
    ): Pair<HttpURLConnection, String> {
        var currentUrl = urlStr
        var redirects = 0
        while (true) {
            val conn = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("User-Agent", "MRDb/2.0 (Android)")
                setRequestProperty("Accept", "*/*")
                setRequestProperty("Connection", "keep-alive")
                if (!rangeHeader.isNullOrBlank()) {
                    setRequestProperty("Range", rangeHeader)
                }
            }
            conn.connect()
            val code = conn.responseCode
            if (code in 300..399) {
                val loc = conn.getHeaderField("Location")?.trim()
                conn.disconnect()
                if (loc.isNullOrEmpty() || redirects >= 6) {
                    throw IllegalStateException("Too many redirects (HTTP $code)")
                }
                currentUrl = URL(URL(currentUrl), loc).toString()
                redirects++
                continue
            }
            return conn to currentUrl
        }
    }

    private fun probeUpstream(rawUrl: String): UpstreamProbe {
        val normalized = normalizeStreamUrl(rawUrl)
        // First try fast GET Range: bytes=0-0 (returns Content-Range + Accept-Ranges reliably in 1 RTT)
        var lastError: Exception? = null
        for (attempt in 0 until 3) {
            var conn: HttpURLConnection? = null
            try {
                val (opened, resolved) = openFollowingRedirects(
                    normalized,
                    method = "GET",
                    rangeHeader = "bytes=0-0"
                )
                conn = opened
                val code = conn.responseCode
                if (code == HttpURLConnection.HTTP_PARTIAL) {
                    val crTotal = parseTotalFromContentRange(conn.getHeaderField("Content-Range"))
                    val total = if (crTotal > 0) crTotal else conn.contentLengthLongCompat()
                    try {
                        conn.inputStream.close()
                    } catch (_: Exception) {
                    }
                    return UpstreamProbe(resolved, total.coerceAtLeast(0L), supportsRanges = true)
                }
                if (code in 200..299) {
                    val acceptRanges = (conn.getHeaderField("Accept-Ranges") ?: "").lowercase(Locale.US)
                    val len = conn.contentLengthLongCompat()
                    try {
                        conn.inputStream.close()
                    } catch (_: Exception) {
                    }
                    return UpstreamProbe(
                        resolvedUrl = resolved,
                        totalBytes = len.coerceAtLeast(0L),
                        supportsRanges = acceptRanges == "bytes",
                    )
                }
                if (code in 500..599 || code == 429) {
                    conn.disconnect()
                    Thread.sleep(400L * (attempt + 1))
                    continue
                }
                throw IllegalStateException("Server returned HTTP $code")
            } catch (e: Exception) {
                lastError = e
                if (!isNetworkAvailable()) throw e
                if (attempt < 2) {
                    try {
                        Thread.sleep(500L * (attempt + 1))
                    } catch (_: InterruptedException) {
                        throw e
                    }
                }
            } finally {
                try {
                    conn?.disconnect()
                } catch (_: Exception) {
                }
            }
        }
        throw lastError ?: IllegalStateException("Could not reach server")
    }

    private fun runDownload(initialRecord: JSONObject) {
        val id = initialRecord.optString("id")
        val rawUrl = initialRecord.optString("url")
        val targetFileName = initialRecord.optString("fileName")
            .ifBlank { sanitizeFileName(initialRecord.optString("title"), "", rawUrl) }

        val record = JSONObject(initialRecord.toString()).apply {
            put("status", "downloading")
            put("errorMessage", "")
            put("activeConnections", 1)
            put("updatedAt", System.currentTimeMillis())
        }
        MovieDownloadStore.upsert(this, record)
        promoteForeground(buildStatusNotification(record, active = true))
        broadcastUpdate()

        if (!isNetworkAvailable()) {
            markWaitingForNetwork(record)
            return
        }

        try {
            val probe = probeUpstream(rawUrl)
            val totalBytes = probe.totalBytes
            if (totalBytes > 0L) {
                record.put("totalBytes", totalBytes)
            }

            val partFile = preparePartFile(record, targetFileName)

            val useMultiSegment = probe.supportsRanges && totalBytes >= CHUNK_SIZE_BYTES
            val finished = if (useMultiSegment) {
                downloadMultiSegment(record, probe.resolvedUrl, totalBytes, partFile)
            } else {
                downloadSingleResilient(record, probe.resolvedUrl, totalBytes, probe.supportsRanges, partFile)
            }

            if (!finished) {
                return
            }

            // Move/publish to public Downloads/MRDb folder
            record.put("speedBytesPerSec", 0.0)
            record.put("activeConnections", 0)
            MovieDownloadStore.upsert(this, record)

            val finalized = finalizePartFileToPublicDownloads(partFile, targetFileName)
            val now = System.currentTimeMillis()
            val finalSize = if (totalBytes > 0L) totalBytes else record.optLong("receivedBytes", 0L)
            record.put("status", "completed")
            record.put("receivedBytes", finalSize)
            record.put("contiguousBytes", finalSize)
            record.put("totalBytes", finalSize)
            record.put("speedBytesPerSec", 0.0)
            record.put("activeConnections", 0)
            record.remove("chunkOffsets")
            record.put("filePath", finalized.filePath)
            record.put("contentUri", finalized.contentUri)
            record.put("partPath", "")
            record.put("fileName", finalized.actualFileName)
            record.put("relativePath", "Download/MRDb/${finalized.actualFileName}")
            record.put("errorMessage", "")
            record.put("updatedAt", now)
            MovieDownloadStore.upsert(this, record)
            showAlertNotification(record)
            broadcastUpdate()
        } catch (e: Exception) {
            handleDownloadFailure(record, id, e)
        }
    }

    private fun preparePartFile(record: JSONObject, targetFileName: String): File {
        val dir = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            @Suppress("DEPRECATION")
            File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                "MRDb"
            )
        } else {
            File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir, "MRDb_part")
        }
        if (!dir.exists()) dir.mkdirs()

        val existingPartPath = record.optString("partPath").trim()
        val partFile = if (existingPartPath.isNotEmpty() && File(existingPartPath).exists()) {
            File(existingPartPath)
        } else {
            File(dir, "${record.optString("id")}_$targetFileName.part")
        }
        record.put("partPath", partFile.absolutePath)
        MovieDownloadStore.upsert(this, record)
        return partFile
    }

    private fun downloadMultiSegment(
        record: JSONObject,
        resolvedUrl: String,
        totalBytes: Long,
        partFile: File,
    ): Boolean {
        val id = record.optString("id")
        val totalChunks = ((totalBytes + CHUNK_SIZE_BYTES - 1L) / CHUNK_SIZE_BYTES).toInt()
        val chunkWritten = LongArray(totalChunks)

        // Restore persisted per-chunk progress if totalBytes matches
        val savedTotal = record.optLong("totalBytes", 0L)
        val savedOffsets = record.optJSONArray("chunkOffsets")
        if (partFile.exists() && savedTotal == totalBytes && savedOffsets != null && savedOffsets.length() == totalChunks) {
            for (i in 0 until totalChunks) {
                val chunkLen = chunkLengthAt(i, totalBytes)
                chunkWritten[i] = savedOffsets.optLong(i, 0L).coerceIn(0L, chunkLen)
            }
        }

        val initialReceived = AtomicLong(chunkWritten.sum())
        record.put("contiguousBytes", computeContiguousBytes(chunkWritten, totalBytes))
        val pendingQueue = PriorityBlockingQueue<Int>()
        for (i in 0 until totalChunks) {
            if (chunkWritten[i] < chunkLengthAt(i, totalBytes)) {
                pendingQueue.add(i)
            }
        }

        if (pendingQueue.isEmpty()) {
            record.put("receivedBytes", totalBytes)
            record.put("contiguousBytes", totalBytes)
            return true
        }

        val workerTarget = if (totalBytes >= 24L * 1024L * 1024L) MAX_WORKERS else 2
        val activeWorkerCount = AtomicInteger(workerTarget)
        val throttleLimit = AtomicInteger(workerTarget)
        val retriesPerChunk = ConcurrentHashMap<Int, Int>()
        val fatalError = AtomicReference<Exception?>(null)
        val abortFlag = AtomicBoolean(false)

        RandomAccessFile(partFile, "rw").use { raf ->
            if (raf.length() < totalBytes) {
                raf.setLength(totalBytes)
            }
            val fileChannel = raf.channel

            val futures = ArrayList<Future<*>>(workerTarget)
            for (workerId in 0 until workerTarget) {
                val future = segmentPool.submit {
                    val buf = ByteArray(IO_BUFFER_SIZE)
                    while (!abortFlag.get() && stopReasonForCurrent == null) {
                        if (workerId >= throttleLimit.get()) {
                            try {
                                Thread.sleep(250)
                            } catch (_: InterruptedException) {
                                break
                            }
                            if (workerId >= throttleLimit.get()) continue
                        }

                        val chunkIdx = pendingQueue.poll() ?: break
                        val chunkStart = chunkIdx.toLong() * CHUNK_SIZE_BYTES
                        val chunkLen = chunkLengthAt(chunkIdx, totalBytes)
                        val already = synchronized(chunkWritten) { chunkWritten[chunkIdx] }
                        if (already >= chunkLen) continue

                        val reqStart = chunkStart + already
                        val reqEnd = chunkStart + chunkLen - 1L
                        var conn: HttpURLConnection? = null
                        try {
                            val (opened, _) = openFollowingRedirects(
                                resolvedUrl,
                                method = "GET",
                                rangeHeader = "bytes=$reqStart-$reqEnd"
                            )
                            conn = opened
                            val code = conn.responseCode
                            if (code == 429 || code in 500..599) {
                                conn.disconnect()
                                // Adaptive congestion backoff
                                throttleLimit.updateAndGet { cur -> maxOf(1, cur - 1) }
                                if (!handleChunkRetry(
                                        chunkIdx,
                                        retriesPerChunk,
                                        pendingQueue,
                                        IllegalStateException("HTTP $code")
                                    )
                                ) {
                                    fatalError.compareAndSet(null, IllegalStateException("Server returned HTTP $code"))
                                    abortFlag.set(true)
                                    break
                                }
                                continue
                            }
                            if (code != HttpURLConnection.HTTP_PARTIAL &&
                                !(code in 200..299 && reqStart == 0L)
                            ) {
                                throw IllegalStateException("Unexpected HTTP $code")
                            }

                            var offsetInChunk = already
                            var writePos = reqStart
                            conn.inputStream.use { stream ->
                                while (!abortFlag.get() && stopReasonForCurrent == null && offsetInChunk < chunkLen) {
                                    val toRead = min(buf.size.toLong(), chunkLen - offsetInChunk).toInt()
                                    val read = stream.read(buf, 0, toRead)
                                    if (read == -1) break
                                    if (read > 0) {
                                        val byteBuf = ByteBuffer.wrap(buf, 0, read)
                                        var pos = writePos
                                        while (byteBuf.hasRemaining()) {
                                            val written = fileChannel.write(byteBuf, pos)
                                            pos += written
                                        }
                                        writePos += read
                                        offsetInChunk += read
                                        synchronized(chunkWritten) {
                                            chunkWritten[chunkIdx] = offsetInChunk
                                        }
                                        initialReceived.addAndGet(read.toLong())
                                    }
                                }
                            }

                            if (offsetInChunk < chunkLen && stopReasonForCurrent == null && !abortFlag.get()) {
                                // Incomplete chunk due to upstream premature EOF -> retry remaining bytes!
                                if (!handleChunkRetry(
                                        chunkIdx,
                                        retriesPerChunk,
                                        pendingQueue,
                                        IllegalStateException("Stream ended early")
                                    )
                                ) {
                                    fatalError.compareAndSet(null, IllegalStateException("Stream ended early"))
                                    abortFlag.set(true)
                                }
                            } else if (offsetInChunk >= chunkLen) {
                                // Healthy chunk completed -> gradually restore concurrency up to target
                                throttleLimit.updateAndGet { cur -> min(workerTarget, cur + 1) }
                            }
                        } catch (e: Exception) {
                            if (stopReasonForCurrent != null || abortFlag.get()) break
                            if (!isNetworkAvailable()) {
                                stopReasonForCurrent = "network_lost"
                                break
                            }
                            if (!handleChunkRetry(chunkIdx, retriesPerChunk, pendingQueue, e)) {
                                fatalError.compareAndSet(null, e)
                                abortFlag.set(true)
                                break
                            }
                        } finally {
                            try {
                                conn?.disconnect()
                            } catch (_: Exception) {
                            }
                        }
                    }
                    activeWorkerCount.decrementAndGet()
                }
                futures.add(future)
            }

            // Coordinator telemetry + notification loop
            var lastTickTime = System.currentTimeMillis()
            var lastTickBytes = initialReceived.get()
            var emaSpeed = 0.0
            var persistCounter = 0

            while (true) {
                val allDone = futures.all { it.isDone }
                val reason = stopReasonForCurrent
                if (reason != null || fatalError.get() != null) {
                    abortFlag.set(true)
                }

                val now = System.currentTimeMillis()
                val elapsed = (now - lastTickTime).coerceAtLeast(1L)
                val currentBytes = initialReceived.get().coerceIn(0L, totalBytes)
                if (elapsed >= 450L) {
                    val delta = (currentBytes - lastTickBytes).coerceAtLeast(0L)
                    val instantSpeed = (delta * 1000.0) / elapsed.toDouble()
                    emaSpeed = if (emaSpeed <= 0.0) instantSpeed else (0.35 * instantSpeed + 0.65 * emaSpeed)
                    lastTickTime = now
                    lastTickBytes = currentBytes

                    record.put("receivedBytes", currentBytes)
                    record.put("contiguousBytes", computeContiguousBytes(chunkWritten, totalBytes))
                    record.put("totalBytes", totalBytes)
                    record.put("speedBytesPerSec", emaSpeed)
                    record.put("activeConnections", throttleLimit.get().coerceAtLeast(1))
                    record.put("updatedAt", now)
                    persistCounter++
                    if (persistCounter % 2 == 0 || allDone || reason != null) {
                        record.put("chunkOffsets", snapshotOffsetsArray(chunkWritten))
                        MovieDownloadStore.upsert(this, record)
                    }
                    promoteForeground(buildStatusNotification(record, active = true))
                    broadcastUpdate()
                }

                if (allDone) break
                try {
                    Thread.sleep(300)
                } catch (_: InterruptedException) {
                    abortFlag.set(true)
                    break
                }
            }

            try {
                fileChannel.force(true)
            } catch (_: Exception) {
            }

            val finalBytes = initialReceived.get().coerceIn(0L, totalBytes)
            record.put("receivedBytes", finalBytes)
            record.put("contiguousBytes", computeContiguousBytes(chunkWritten, totalBytes))
            record.put("chunkOffsets", snapshotOffsetsArray(chunkWritten))

            val reason = stopReasonForCurrent
            if (reason == "cancel") {
                deleteStoredFiles(this, record)
                MovieDownloadStore.removeById(this, id)
                cancelAlertNotification(id)
                broadcastUpdate()
                return false
            }
            if (reason == "pause") {
                record.put("status", "paused")
                record.put("speedBytesPerSec", 0.0)
                record.put("activeConnections", 0)
                record.put("updatedAt", System.currentTimeMillis())
                MovieDownloadStore.upsert(this, record)
                showAlertNotification(record)
                broadcastUpdate()
                return false
            }
            if (reason == "network_lost") {
                markWaitingForNetwork(record)
                return false
            }
            val err = fatalError.get()
            if (err != null) {
                throw err
            }
            return finalBytes >= totalBytes
        }
    }

    private fun handleChunkRetry(
        chunkIdx: Int,
        retriesPerChunk: ConcurrentHashMap<Int, Int>,
        pendingQueue: PriorityBlockingQueue<Int>,
        error: Exception,
    ): Boolean {
        val nextAttempt = (retriesPerChunk[chunkIdx] ?: 0) + 1
        if (nextAttempt > MAX_CHUNK_RETRIES) return false
        retriesPerChunk[chunkIdx] = nextAttempt
        val delayMs = min(8000L, 450L * (1L shl min(4, nextAttempt - 1)))
        try {
            Thread.sleep(delayMs)
        } catch (_: InterruptedException) {
            return false
        }
        if (stopReasonForCurrent != null) return false
        pendingQueue.add(chunkIdx)
        return true
    }

    private fun computeContiguousBytes(chunkWritten: LongArray, totalBytes: Long): Long {
        var contiguous = 0L
        for (i in chunkWritten.indices) {
            val chunkLen = chunkLengthAt(i, totalBytes)
            val written = synchronized(chunkWritten) { chunkWritten[i] }.coerceIn(0L, chunkLen)
            contiguous += written
            if (written < chunkLen) break
        }
        return contiguous.coerceIn(0L, totalBytes)
    }

    private fun snapshotOffsetsArray(chunkWritten: LongArray): JSONArray {
        val arr = JSONArray()
        synchronized(chunkWritten) {
            for (v in chunkWritten) arr.put(v)
        }
        return arr
    }

    private fun chunkLengthAt(chunkIdx: Int, totalBytes: Long): Long {
        val start = chunkIdx.toLong() * CHUNK_SIZE_BYTES
        return min(CHUNK_SIZE_BYTES, totalBytes - start)
    }

    private fun downloadSingleResilient(
        record: JSONObject,
        resolvedUrl: String,
        knownTotalBytes: Long,
        supportsRanges: Boolean,
        partFile: File,
    ): Boolean {
        val id = record.optString("id")
        var totalBytes = knownTotalBytes
        var received = if (supportsRanges && partFile.exists()) partFile.length().coerceAtLeast(0L) else 0L
        var attempt = 0
        val buf = ByteArray(IO_BUFFER_SIZE)
        var emaSpeed = 0.0

        while (true) {
            val reason = stopReasonForCurrent
            if (reason == "cancel") {
                deleteStoredFiles(this, record)
                MovieDownloadStore.removeById(this, id)
                cancelAlertNotification(id)
                broadcastUpdate()
                return false
            }
            if (reason == "pause") {
                record.put("status", "paused")
                record.put("receivedBytes", received)
                record.put("contiguousBytes", received)
                record.put("speedBytesPerSec", 0.0)
                record.put("activeConnections", 0)
                record.put("updatedAt", System.currentTimeMillis())
                MovieDownloadStore.upsert(this, record)
                showAlertNotification(record)
                broadcastUpdate()
                return false
            }
            if (reason == "network_lost" || !isNetworkAvailable()) {
                record.put("receivedBytes", received)
                record.put("contiguousBytes", received)
                markWaitingForNetwork(record)
                return false
            }

            var conn: HttpURLConnection? = null
            try {
                val rangeHdr = if (supportsRanges && received > 0L) "bytes=$received-" else null
                val (opened, _) = openFollowingRedirects(resolvedUrl, "GET", rangeHdr)
                conn = opened
                val code = conn.responseCode
                if (code == 416 && received > 0L) {
                    if (totalBytes > 0L && received >= totalBytes) return true
                    received = 0L
                    if (partFile.exists()) partFile.delete()
                    continue
                }
                if (code == 429 || code in 500..599) {
                    throw IllegalStateException("Server returned HTTP $code")
                }
                if (code !in 200..299) {
                    throw IllegalStateException("Server returned HTTP $code")
                }
                val isPartial = code == HttpURLConnection.HTTP_PARTIAL
                if (!isPartial && received > 0L) {
                    received = 0L
                    if (partFile.exists()) partFile.delete()
                }
                val len = conn.contentLengthLongCompat()
                val crTotal = parseTotalFromContentRange(conn.getHeaderField("Content-Range"))
                if (crTotal > 0L) totalBytes = crTotal
                else if (isPartial && len > 0L) totalBytes = received + len
                else if (len > 0L) totalBytes = len
                if (totalBytes > 0L) record.put("totalBytes", totalBytes)

                var lastTick = System.currentTimeMillis()
                var lastBytes = received
                var lastNotify = 0L

                FileOutputStream(partFile, received > 0L && isPartial).use { out ->
                    conn.inputStream.use { stream ->
                        while (true) {
                            val r = stopReasonForCurrent
                            if (r != null) {
                                out.flush()
                                break
                            }
                            val read = stream.read(buf)
                            if (read == -1) break
                            if (read > 0) {
                                out.write(buf, 0, read)
                                received += read
                                val now = System.currentTimeMillis()
                                val elapsed = (now - lastTick).coerceAtLeast(1L)
                                if (elapsed >= 500L) {
                                    val inst = ((received - lastBytes) * 1000.0) / elapsed.toDouble()
                                    emaSpeed = if (emaSpeed <= 0.0) inst else (0.35 * inst + 0.65 * emaSpeed)
                                    lastTick = now
                                    lastBytes = received
                                }
                                if (now - lastNotify >= 550L) {
                                    lastNotify = now
                                    record.put("receivedBytes", received)
                                    record.put("contiguousBytes", received)
                                    if (totalBytes > 0L) record.put("totalBytes", totalBytes)
                                    record.put("speedBytesPerSec", emaSpeed)
                                    record.put("activeConnections", 1)
                                    record.put("updatedAt", now)
                                    MovieDownloadStore.upsert(this, record)
                                    promoteForeground(buildStatusNotification(record, active = true))
                                    broadcastUpdate()
                                }
                            }
                        }
                        out.flush()
                    }
                }

                if (stopReasonForCurrent != null) continue
                if (totalBytes <= 0L || received >= totalBytes) {
                    record.put("receivedBytes", received)
                    return true
                }
                throw IllegalStateException("Connection dropped early")
            } catch (e: Exception) {
                if (stopReasonForCurrent != null) continue
                if (!isNetworkAvailable()) {
                    record.put("receivedBytes", received)
                    record.put("contiguousBytes", received)
                    markWaitingForNetwork(record)
                    return false
                }
                attempt++
                if (attempt > MAX_CHUNK_RETRIES) throw e
                Thread.sleep(min(8000L, 500L * attempt))
            } finally {
                try {
                    conn?.disconnect()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun markWaitingForNetwork(record: JSONObject) {
        record.put("status", "waiting_network")
        record.put("speedBytesPerSec", 0.0)
        record.put("activeConnections", 0)
        record.put("errorMessage", "Waiting for internet connection...")
        record.put("updatedAt", System.currentTimeMillis())
        MovieDownloadStore.upsert(this, record)
        promoteForeground(buildStatusNotification(record, active = true))
        broadcastUpdate()
    }

    private fun handleDownloadFailure(record: JSONObject, id: String, e: Exception) {
        val reason = stopReasonForCurrent
        if (reason == "cancel") {
            deleteStoredFiles(this, record)
            MovieDownloadStore.removeById(this, id)
            cancelAlertNotification(id)
        } else if (reason == "pause") {
            record.put("status", "paused")
            record.put("speedBytesPerSec", 0.0)
            record.put("activeConnections", 0)
            record.put("updatedAt", System.currentTimeMillis())
            MovieDownloadStore.upsert(this, record)
            showAlertNotification(record)
        } else if (reason == "network_lost" || !isNetworkAvailable()) {
            markWaitingForNetwork(record)
            return
        } else {
            record.put("status", "failed")
            record.put("speedBytesPerSec", 0.0)
            record.put("activeConnections", 0)
            record.put("errorMessage", e.message ?: "Download failed")
            record.put("updatedAt", System.currentTimeMillis())
            MovieDownloadStore.upsert(this, record)
            showAlertNotification(record)
        }
        broadcastUpdate()
    }

    private data class FinalizedOutput(
        val filePath: String,
        val contentUri: String,
        val actualFileName: String,
    )

    private fun finalizePartFileToPublicDownloads(
        partFile: File,
        targetFileName: String
    ): FinalizedOutput {
        val mimeType = guessMimeType(targetFileName)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, targetFileName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/MRDb")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            if (uri != null) {
                contentResolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(partFile).use { input ->
                        input.copyTo(out, IO_BUFFER_SIZE)
                    }
                }
                contentResolver.update(
                    uri,
                    ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) },
                    null,
                    null
                )
                partFile.delete()
                val info = queryMediaStoreInfo(uri, targetFileName)
                if (info.filePath.isNotEmpty()) {
                    MediaScannerConnection.scanFile(this, arrayOf(info.filePath), null, null)
                }
                return info
            }
        }

        val dir = partFile.parentFile ?: filesDir
        var finalFile = File(dir, targetFileName)
        var counter = 1
        while (finalFile.exists()) {
            val dot = targetFileName.lastIndexOf('.')
            val candidate = if (dot > 0) {
                "${targetFileName.substring(0, dot)} ($counter)${targetFileName.substring(dot)}"
            } else {
                "$targetFileName ($counter)"
            }
            finalFile = File(dir, candidate)
            counter++
        }
        if (!partFile.renameTo(finalFile)) {
            partFile.copyTo(finalFile, overwrite = true)
            partFile.delete()
        }
        MediaScannerConnection.scanFile(this, arrayOf(finalFile.absolutePath), null, null)
        return FinalizedOutput(
            filePath = finalFile.absolutePath,
            contentUri = "",
            actualFileName = finalFile.name,
        )
    }

    private fun queryMediaStoreInfo(uri: Uri, fallbackName: String): FinalizedOutput {
        var displayName = fallbackName
        var dataPath = ""
        try {
            val projection = arrayOf(
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.DATA,
            )
            contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                    val dataIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                    if (nameIdx >= 0) {
                        displayName = cursor.getString(nameIdx)?.takeIf { it.isNotBlank() } ?: fallbackName
                    }
                    if (dataIdx >= 0) {
                        dataPath = cursor.getString(dataIdx)?.trim().orEmpty()
                    }
                }
            }
        } catch (_: Exception) {
        }
        if (dataPath.isEmpty()) {
            @Suppress("DEPRECATION")
            val candidate = File(
                File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                    "MRDb"
                ),
                displayName
            )
            if (candidate.exists()) {
                dataPath = candidate.absolutePath
            }
        }
        return FinalizedOutput(
            filePath = dataPath,
            contentUri = uri.toString(),
            actualFileName = displayName,
        )
    }

    private fun guessMimeType(fileName: String): String {
        val ext = fileName.substringAfterLast('.', "").lowercase(Locale.US)
        if (ext == "mkv") return "video/x-matroska"
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "video/*"
    }

    private fun parseTotalFromContentRange(header: String?): Long {
        if (header.isNullOrBlank()) return -1L
        val slash = header.lastIndexOf('/')
        if (slash < 0 || slash >= header.length - 1) return -1L
        return header.substring(slash + 1).trim().toLongOrNull() ?: -1L
    }

    private fun HttpURLConnection.contentLengthLongCompat(): Long {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            contentLengthLong
        } else {
            contentLength.toLong()
        }
    }

    private fun ensureChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(PROGRESS_CHANNEL_ID) == null) {
            val ch = NotificationChannel(
                PROGRESS_CHANNEL_ID,
                "Movie Downloads",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Live progress for background movie downloads"
                setShowBadge(false)
            }
            nm.createNotificationChannel(ch)
        }
        if (nm.getNotificationChannel(ALERT_CHANNEL_ID) == null) {
            val ch = NotificationChannel(
                ALERT_CHANNEL_ID,
                "Download Status",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "Completed, paused, and failed movie download alerts"
            }
            nm.createNotificationChannel(ch)
        }
    }

    private fun promoteForeground(notification: Notification) {
        if (!inForeground) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ServiceCompat.startForeground(
                    this,
                    FOREGROUND_NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                )
            } else {
                startForeground(FOREGROUND_NOTIFICATION_ID, notification)
            }
            inForeground = true
        } else {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(FOREGROUND_NOTIFICATION_ID, notification)
        }
    }

    private fun buildStatusNotification(record: JSONObject, active: Boolean): Notification {
        val id = record.optString("id")
        val status = record.optString("status")
        val title = record.optString("title").ifBlank { record.optString("fileName") }
        val received = record.optLong("receivedBytes", 0L).coerceAtLeast(0L)
        val total = record.optLong("totalBytes", 0L).coerceAtLeast(0L)
        val speed = record.optDouble("speedBytesPerSec", 0.0)
        val conns = record.optInt("activeConnections", 1)
        val hasTotal = total > 0L
        val pct = if (hasTotal) ((received.toDouble() / total.toDouble()) * 100.0).roundToInt().coerceIn(0, 100) else 0

        val openIntent = PendingIntent.getActivity(
            this,
            id.hashCode(),
            Intent(this, MainActivity::class.java).apply {
                action = ACTION_OPEN_DOWNLOADS
                putExtra("open_downloads", true)
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, PROGRESS_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(openIntent)
            .setOnlyAlertOnce(true)
            .setOngoing(active)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)

        if (status == "waiting_network") {
            val subText = if (hasTotal) "${formatBytes(received)} / ${formatBytes(total)}" else null
            builder.setContentTitle("Waiting for internet • $title")
                .setContentText("Will auto-resume at $pct% once connected")
                .setProgress(100, pct, !hasTotal)
            if (subText != null) builder.setSubText(subText)
        } else {
            val turboSuffix = if (conns > 1) " (${conns}x)" else ""
            val notifTitle = if (hasTotal) "Downloading $title • $pct%$turboSuffix" else "Downloading $title"
            val body = buildProgressBody(received, total, speed)
            val subText = if (hasTotal) "${formatBytes(received)} / ${formatBytes(total)}" else null
            builder.setContentTitle(notifTitle)
                .setContentText(body)
                .setProgress(100, pct, !hasTotal)
            if (subText != null) builder.setSubText(subText)
        }

        builder.addAction(0, "Pause", actionPendingIntent(ACTION_PAUSE, id, 1))
        builder.addAction(0, "Cancel", actionPendingIntent(ACTION_CANCEL, id, 2))
        return builder.build()
    }

    private fun showAlertNotification(record: JSONObject) {
        val id = record.optString("id")
        val status = record.optString("status")
        val title = record.optString("title").ifBlank { record.optString("fileName") }
        val received = record.optLong("receivedBytes", 0L).coerceAtLeast(0L)
        val total = record.optLong("totalBytes", 0L).coerceAtLeast(0L)

        val openIntent = PendingIntent.getActivity(
            this,
            id.hashCode() + 7,
            Intent(this, MainActivity::class.java).apply {
                action = ACTION_OPEN_DOWNLOADS
                putExtra("open_downloads", true)
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, ALERT_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(openIntent)
            .setAutoCancel(status == "completed")
            .setOngoing(false)

        when (status) {
            "completed" -> {
                val sizeLabel = formatBytes(if (total > 0) total else received)
                builder.setContentTitle("$title Downloaded")
                    .setContentText("$sizeLabel • Saved to ${publicFolderLabel()} • Tap to watch")
            }
            "paused" -> {
                val progressText = if (total > 0) {
                    val pct = ((received.toDouble() / total.toDouble()) * 100.0).roundToInt().coerceIn(0, 100)
                    "$pct% • ${formatBytes(received)} / ${formatBytes(total)}"
                } else {
                    "${formatBytes(received)} downloaded"
                }
                builder.setContentTitle("Paused • $title")
                    .setContentText(progressText)
                    .addAction(0, "Resume", actionPendingIntent(ACTION_RESUME, id, 3))
                    .addAction(0, "Cancel", actionPendingIntent(ACTION_CANCEL, id, 4))
            }
            "failed" -> {
                val err = record.optString("errorMessage").ifBlank { "Connection interrupted" }
                builder.setContentTitle("Download Failed • $title")
                    .setContentText(err)
                    .addAction(0, "Retry", actionPendingIntent(ACTION_RETRY, id, 5))
                    .addAction(0, "Cancel", actionPendingIntent(ACTION_CANCEL, id, 6))
            }
            else -> return
        }

        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(notificationIdFor(id), builder.build())
    }

    private fun cancelAlertNotification(id: String) {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(notificationIdFor(id))
        } catch (_: Exception) {
        }
    }

    private fun actionPendingIntent(action: String, id: String, salt: Int): PendingIntent {
        val intent = Intent(this, MovieDownloadService::class.java).apply {
            this.action = action
            putExtra(EXTRA_DOWNLOAD_ID, id)
        }
        val requestCode = abs(id.hashCode() * 31 + salt)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        return if ((action == ACTION_RESUME || action == ACTION_RETRY) &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
        ) {
            PendingIntent.getForegroundService(this, requestCode, intent, flags)
        } else {
            PendingIntent.getService(this, requestCode, intent, flags)
        }
    }

    private fun buildProgressBody(received: Long, total: Long, speed: Double): String {
        val speedPart = if (speed > 512) " • ${formatBytes(speed.roundToInt().toLong())}/s" else ""
        if (total > 0) {
            val remaining = (total - received).coerceAtLeast(0L)
            val etaPart = if (speed > 2048 && remaining > 0) {
                val secs = (remaining / speed).roundToInt().coerceAtLeast(1)
                " • ${formatEta(secs)}"
            } else {
                ""
            }
            return "${formatBytes(remaining)} left of ${formatBytes(total)}$speedPart$etaPart"
        }
        return if (received > 0) {
            "${formatBytes(received)} downloaded$speedPart"
        } else {
            "Connecting..."
        }
    }

    private fun formatEta(totalSeconds: Int): String {
        val hrs = totalSeconds / 3600
        val mins = (totalSeconds % 3600) / 60
        val secs = totalSeconds % 60
        return when {
            hrs > 0 -> "${hrs}h ${mins}m left"
            mins > 0 -> "${mins}m ${secs}s left"
            else -> "${secs}s left"
        }
    }

    private fun formatBytes(bytes: Long): String {
        if (bytes <= 0L) return "0 B"
        val units = arrayOf("B", "KB", "MB", "GB", "TB")
        var v = bytes.toDouble()
        var idx = 0
        while (v >= 1024.0 && idx < units.size - 1) {
            v /= 1024.0
            idx++
        }
        return if (idx == 0) {
            "${v.roundToInt()} B"
        } else if (v >= 100.0) {
            String.format(Locale.US, "%.0f %s", v, units[idx])
        } else {
            String.format(Locale.US, "%.1f %s", v, units[idx])
        }
    }

    private fun broadcastUpdate() {
        sendBroadcast(
            Intent(ACTION_STATE_CHANGED).setPackage(packageName)
        )
    }

    private fun acquireLocks() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "mrdb:movie_download_wake").apply {
                    setReferenceCounted(false)
                }
            }
            if (wakeLock?.isHeld == false) wakeLock?.acquire(6 * 60 * 60 * 1000L)
        } catch (_: Exception) {
        }
        try {
            if (wifiLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm.createWifiLock(mode, "mrdb:movie_download_wifi").apply {
                    setReferenceCounted(false)
                }
            }
            if (wifiLock?.isHeld == false) wifiLock?.acquire()
        } catch (_: Exception) {
        }
    }

    private fun releaseLocks() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Exception) {
        }
    }
}

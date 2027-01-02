package cc.binmt.mt_forum

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "cc.binmt.mt_forum/native"

    /** 通知权限是异步回调，先把 Result 存下来等系统回话。 */
    private var notificationPermissionResult: MethodChannel.Result? = null

    /** 留着给 onNewIntent 用：点通知时 Flutter 已经活着，要主动把路由递过去。 */
    private var channel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        this.channel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val intent = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, text)
                    }
                    startActivity(Intent.createChooser(intent, "分享"))
                    result.success(true)
                }
                "saveImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name") ?: "mt_forum.jpg"
                    if (bytes == null) {
                        result.error("no-bytes", "缺少图片数据", null)
                    } else {
                        Executors.newSingleThreadExecutor().execute {
                            val ok = runCatching { saveToGallery(bytes, name) }.getOrDefault(false)
                            runOnUiThread { result.success(ok) }
                        }
                    }
                }
                // 检测更新时要按 CPU 架构挑安装包，Dart 侧拿不到 ABI。
                // 向指定验证 WebView 注入原生触摸事件自动拖动滑块（isTrusted=true）。
                "dragWebViewSlider" -> {
                    val marker = call.argument<String>("marker").orEmpty()
                    val startX = call.argument<Number>("startX")?.toFloat() ?: 0f
                    val startY = call.argument<Number>("startY")?.toFloat() ?: 0f
                    val distance = call.argument<Number>("distance")?.toFloat() ?: 0f
                    val scale = call.argument<Number>("scale")?.toFloat() ?: 1f
                    if (marker.isBlank() || distance <= 0f) {
                        result.success(false)
                    } else {
                        dispatchSliderDrag(marker, startX, startY, distance, scale, result)
                    }
                }
                "supportedAbi" -> {
                    result.success(Build.SUPPORTED_ABIS.firstOrNull() ?: "")
                }
                "openDownloadedFile" -> {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name") ?: path?.let { File(it).name }
                    if (path.isNullOrBlank() || name.isNullOrBlank()) {
                        result.error("invalid-file", "文件路径无效", null)
                    } else {
                        runCatching { openDownloadedFile(path, name) }
                            .onSuccess { result.success(true) }
                            .onFailure { error ->
                                result.error("open-file-failed", error.message ?: "没有找到可打开此文件的应用", null)
                            }
                    }
                }
                // ---- MCP 后台保活 ----
                "mcpKeepAliveStart" -> {
                    val port = call.argument<Int>("port") ?: 8642
                    val accepted = runCatching { McpKeepAliveService.start(this, port) }.isSuccess
                    if (!accepted) {
                        result.success(false)
                    } else {
                        // startForegroundService 只是把 Intent 递过去，服务有没有
                        // 真的挂上前台要等 onStartCommand 跑完才知道。这里等一小会
                        // 再回话，Dart 侧的「保活已生效」才是真的，而不是「已发出」。
                        Handler(Looper.getMainLooper()).postDelayed({
                            runCatching { result.success(McpKeepAliveService.running) }
                        }, 400)
                    }
                }
                "mcpKeepAliveStop" -> {
                    runCatching { McpKeepAliveService.stop(this) }
                    result.success(true)
                }
                "mcpKeepAliveRunning" -> result.success(McpKeepAliveService.running)
                "notificationPermission" -> result.success(hasNotificationPermission())
                "requestNotificationPermission" -> requestNotificationPermission(result)
                "isIgnoringBatteryOptimizations" -> result.success(isIgnoringBatteryOptimizations())
                "requestIgnoreBatteryOptimizations" -> {
                    requestIgnoreBatteryOptimizations()
                    result.success(true)
                }
                // ---- 消息通知 ----
                "showMessageNotification" -> {
                    val id = call.argument<Int>("id") ?: 1
                    val title = call.argument<String>("title").orEmpty()
                    val body = call.argument<String>("body").orEmpty()
                    val route = call.argument<String>("route").orEmpty()
                    result.success(MessageNotifications.show(this, id, title, body, route))
                }
                "cancelMessageNotification" -> {
                    MessageNotifications.cancel(this, call.argument<Int>("id") ?: 0)
                    result.success(true)
                }
                "cancelAllMessageNotifications" -> {
                    MessageNotifications.cancelAll(this)
                    result.success(true)
                }
                "messageNotificationPermission" -> result.success(MessageNotifications.canPost(this))
                "openNotificationSettings" -> {
                    // Android 13 起用户拒绝过一次就不再弹系统框，只能把人送到
                    // 应用的通知设置页自己开。
                    val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        }
                    } else {
                        Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")
                        )
                    }
                    runCatching { startActivity(intent) }
                    result.success(true)
                }
                "startMessageWatch" -> {
                    val accepted = runCatching { MessageWatchService.start(this) }.isSuccess
                    if (!accepted) {
                        result.success(false)
                    } else {
                        // 和 MCP 保活一样：startForegroundService 只是把 Intent
                        // 递过去，服务真挂上前台要等 onStartCommand 回来。
                        Handler(Looper.getMainLooper()).postDelayed({
                            runCatching { result.success(MessageWatchService.running) }
                        }, 400)
                    }
                }
                "stopMessageWatch" -> {
                    runCatching { MessageWatchService.stop(this) }
                    result.success(true)
                }
                "messageWatchRunning" -> result.success(MessageWatchService.running)
                "consumeNotificationRoute" -> {
                    val route = intent?.getStringExtra(MessageNotifications.EXTRA_ROUTE)
                    intent?.removeExtra(MessageNotifications.EXTRA_ROUTE)
                    result.success(route)
                }
                else -> result.notImplemented()
            }
        }
    }

    // ---------------------------------------------------------- MCP 保活

    /**
     * 点通知回到已打开的 App：singleTask 下不会重建 Activity，只走这里。
     * Flutter 引擎还活着就直接把路由递过去；引擎已经销毁时（极少数 ROM）
     * 路由留在 intent 里，Dart 冷启动会自己取。
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val route = intent.getStringExtra(MessageNotifications.EXTRA_ROUTE) ?: return
        val active = channel ?: return
        intent.removeExtra(MessageNotifications.EXTRA_ROUTE)
        active.invokeMethod("onNotificationTap", route)
    }

    private fun collectWebViews(view: View, out: MutableList<WebView>) {
        if (view is WebView) out.add(view)
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                collectWebViews(view.getChildAt(i), out)
            }
        }
    }

    /**
     * 在 [marker] 对应的 WebView 上用 MotionEvent 模拟一次接近真人的滑块拖动。
     *
     * 与 JS dispatchEvent 不同，走 Android 输入管线的 MotionEvent 在 WebView 内
     * 触发的事件 isTrusted=true，可以通过阿里云验证码的前端校验。
     */
    private fun dispatchSliderDrag(
        marker: String,
        startX: Float,
        startY: Float,
        distance: Float,
        scale: Float,
        result: MethodChannel.Result,
    ) {
        val target: WebView? = runCatching {
            val list = mutableListOf<WebView>()
            collectWebViews(window.decorView, list)
            list.lastOrNull { it.url?.contains(marker) == true }
        }.getOrNull()

        if (target == null) {
            result.success(false)
            return
        }

        var replied = false
        runCatching {
            val sf = if (scale.isFinite() && scale > 0f) scale else 1f
            val sx = startX * sf
            val sy = startY * sf
            val distPx = distance * sf
            val random = java.util.Random()
            val handler = Handler(Looper.getMainLooper())
            val downTime = SystemClock.uptimeMillis()

            runCatching { target.requestFocus() }

            fun fire(action: Int, x: Float, y: Float) {
                runCatching {
                    val ev = MotionEvent.obtain(downTime, SystemClock.uptimeMillis(), action, x, y, 0)
                    try {
                        target.dispatchTouchEvent(ev)
                    } finally {
                        ev.recycle()
                    }
                }
            }

            // 预先排好整条手势时间线（相对按下时刻的偏移毫秒）。
            val events = mutableListOf<Triple<Long, Int, Pair<Float, Float>>>()
            events.add(Triple(0L, MotionEvent.ACTION_DOWN, Pair(sx, sy)))

            var elapsed = 140L + random.nextInt(120)
            val steps = 38
            val span = distPx * (1.0 - 0.01 * random.nextInt(4))
            for (i in 1..steps) {
                val t = i.toDouble() / steps
                val ease = 1.0 - Math.pow(1.0 - t, 2.3)
                val jitterX = (random.nextDouble() - 0.5) * 1.8 * sf
                val jitterY = (random.nextDouble() - 0.5) * 2.6 * sf
                val x = (sx + span * ease + jitterX).toFloat()
                val y = (sy + jitterY).toFloat()
                events.add(Triple(elapsed, MotionEvent.ACTION_MOVE, Pair(x, y)))
                elapsed += (20 + random.nextInt(28)).toLong()
            }
            // 轻微过头再回正，模拟手指惯性修正。
            for (i in 1..2) {
                elapsed += (30 + random.nextInt(30)).toLong()
                val over = distPx + (2 + random.nextInt(4)) * sf
                events.add(Triple(elapsed, MotionEvent.ACTION_MOVE, Pair(sx + over.toFloat(), (sy + (random.nextDouble() - 0.5) * 1.6).toFloat())))
            }
            for (i in 1..2) {
                elapsed += (40 + random.nextInt(40)).toLong()
                val settle = distPx - (0.5 + random.nextDouble() * 1.5) * sf
                events.add(Triple(elapsed, MotionEvent.ACTION_MOVE, Pair((sx + settle).toFloat(), (sy + (random.nextDouble() - 0.5)).toFloat())))
            }
            elapsed += (200 + random.nextInt(240)).toLong()
            events.add(Triple(elapsed, MotionEvent.ACTION_UP, Pair((sx + distPx - 0.5 * sf).toFloat(), sy.toFloat())))

            var finished = false
            for (item in events) {
                handler.postDelayed({
                    if (!finished) fire(item.second, item.third.first, item.third.second)
                }, item.first)
            }
            handler.postDelayed({
                finished = true
                if (!replied) {
                    replied = true
                    runCatching { result.success(true) }
                }
            }, elapsed + 80)
        }.onFailure {
            if (!replied) {
                replied = true
                runCatching { result.success(false) }
            }
        }
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (hasNotificationPermission() || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            result.success(true)
            return
        }
        // 上一次还没回话就先按拒绝收尾，避免 Result 泄漏。
        notificationPermissionResult?.success(false)
        notificationPermissionResult = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1201)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != 1201) return
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        notificationPermissionResult?.success(granted)
        notificationPermissionResult = null
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val power = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return true
        return power.isIgnoringBatteryOptimizations(packageName)
    }

    private fun requestIgnoreBatteryOptimizations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || isIgnoringBatteryOptimizations()) return
        // 有的 ROM 不认直接弹窗的 action，那就退到电池优化列表让用户自己勾。
        val direct = Intent(
            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
            Uri.parse("package:$packageName")
        )
        runCatching { startActivity(direct) }.onFailure {
            runCatching { startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }
        }
    }

    private fun openDownloadedFile(path: String, name: String) {        val source = File(path)
        if (!source.isFile) throw IllegalArgumentException("文件不存在")
        // FileProvider only exposes a temporary copy under cache/opened_downloads.
        val openDir = File(cacheDir, "opened_downloads").apply { mkdirs() }
        val safeName = name.substringAfterLast('/')
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
            .ifBlank { "download" }
        val sharedFile = File(openDir, safeName)
        source.copyTo(sharedFile, overwrite = true)
        val contentUri: Uri = FileProvider.getUriForFile(
            this,
            "${applicationContext.packageName}.fileprovider",
            sharedFile
        )
        val extension = safeName.substringAfterLast('.', "").lowercase()
        val mimeType = when (extension) {
            "apk" -> "application/vnd.android.package-archive"
            "zip" -> "application/zip"
            "rar" -> "application/vnd.rar"
            "7z" -> "application/x-7z-compressed"
            "tar" -> "application/x-tar"
            "gz" -> "application/gzip"
            "pdf" -> "application/pdf"
            "txt", "log" -> "text/plain"
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "gif" -> "image/gif"
            "webp" -> "image/webp"
            "mp4" -> "video/mp4"
            "mp3" -> "audio/mpeg"
            "doc" -> "application/msword"
            "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            "xls" -> "application/vnd.ms-excel"
            "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            else -> "*/*"
        }
        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(contentUri, mimeType)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            clipData = android.content.ClipData.newUri(contentResolver, safeName, contentUri)
        }
        if (extension == "apk") {
            // Hand APKs directly to Android's package installer, not a browser or chooser.
            startActivity(viewIntent)
        } else {
            // Archives and other files ask Android which installed app should handle them.
            startActivity(Intent.createChooser(viewIntent, "选择打开方式"))
        }
    }

    private fun saveToGallery(bytes: ByteArray, name: String): Boolean {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/MT论坛")
            }
        }
        val collection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        } else {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        }
        val uri = contentResolver.insert(collection, values) ?: return false
        return runCatching {
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) } != null
        }.getOrDefault(false)
    }
}

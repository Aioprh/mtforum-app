package cc.binmt.mt_forum

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat

/**
 * 消息提醒的后台保活。
 *
 * 轮询本身在 Dart 里跑（复用登录 Cookie 与论坛解析），这里只负责让进程
 * 在退到后台后继续活着：挂一条低优先级常驻通知，再按住一颗 partial wake
 * lock，锁屏后 CPU 不会立刻休眠，五分钟一次的检查才真的跑得起来。
 *
 * 和 [McpKeepAliveService] 是两个独立服务：用户可以只开消息提醒、不开 MCP，
 * 也可以两个都开，通知栏各占一行，互不影响。
 */
class MessageWatchService : Service() {
    companion object {
        private const val CHANNEL_ID = "mt_forum_watch"
        private const val NOTIFICATION_ID = 8643
        private const val ACTION_START = "cc.binmt.mt_forum.MESSAGE_WATCH_START"
        private const val ACTION_STOP = "cc.binmt.mt_forum.MESSAGE_WATCH_STOP"
        private const val LOCK_TAG = "mtforum:watch"

        /** 给 MethodChannel 查询用：服务是否还在跑。 */
        @Volatile
        var running: Boolean = false
            private set

        fun start(context: Context) {
            val intent = Intent(context, MessageWatchService::class.java).apply {
                action = ACTION_START
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, MessageWatchService::class.java))
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        // startForegroundService 之后必须马上挂通知，否则系统按 ANR 处理。
        promoteToForeground()
        return START_STICKY
    }

    /**
     * 从最近任务划掉 App 时 Flutter 引擎已销毁，Dart 里的定时器也跟着没了。
     * 留着「消息提醒已开启」的通知只会骗人，直接把服务收掉。
     */
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        running = false
        runCatching { wakeLock?.takeIf { it.isHeld }?.release() }
        wakeLock = null
        super.onDestroy()
    }

    private fun promoteToForeground() {
        val ok = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    NOTIFICATION_ID,
                    buildNotification(),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                )
            } else {
                startForeground(NOTIFICATION_ID, buildNotification())
            }
        }.isSuccess
        if (!ok) {
            running = false
            stopSelf()
            return
        }
        running = true
        acquireWakeLock()
    }

    /**
     * 只按住 CPU，不碰 Wi-Fi 锁：轮询是几分钟一次的小请求，网卡跟着请求
     * 临时唤醒就够，长期按住 Wi-Fi 反而明显费电。
     */
    private fun acquireWakeLock() {
        if (wakeLock != null) return
        wakeLock = runCatching {
            (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, LOCK_TAG)
                .apply {
                    setReferenceCounted(false)
                    acquire()
                }
        }.getOrNull()
    }

    private fun buildNotification(): Notification {
        ensureChannel()
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_mcp)
            .setContentTitle("消息提醒已开启")
            .setContentText("有新私信或回复时会在通知栏提醒")
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .setSilent(true)
            .setShowWhen(false)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .build()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "消息提醒后台服务",
            NotificationManager.IMPORTANCE_MIN
        ).apply {
            description = "开启消息提醒时显示的常驻通知"
            setShowBadge(false)
            enableLights(false)
            enableVibration(false)
        }
        manager.createNotificationChannel(channel)
    }
}

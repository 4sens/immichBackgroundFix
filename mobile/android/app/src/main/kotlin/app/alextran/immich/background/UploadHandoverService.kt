package app.alextran.immich.background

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
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import app.alextran.immich.MainActivity
import app.alextran.immich.R
import java.util.concurrent.TimeUnit

private const val TAG = "UploadHandoverService"

class UploadHandoverService : Service() {
  private var wakeLock: PowerManager.WakeLock? = null

  companion object {
    private const val NOTIFICATION_CHANNEL_ID = "immich::background_worker::notif"
    private const val NOTIFICATION_ID = 101
    private val WAKE_LOCK_TIMEOUT_MS = TimeUnit.HOURS.toMillis(6)

    private var instance: UploadHandoverService? = null
    private var isStartPending = false
    private var isStopPending = false
    private var title = ""
    private var body = ""
    private var progressPercent: Int? = null

    fun start(ctx: Context, title: String, body: String): Boolean {
      this.title = title
      this.body = body
      progressPercent = null
      isStopPending = false

      instance?.let {
        it.showNotification()
        return true
      }

      return try {
        ContextCompat.startForegroundService(ctx, Intent(ctx, UploadHandoverService::class.java))
        isStartPending = true
        Log.i(TAG, "Handing running uploads over to the foreground service")
        true
      } catch (error: Exception) {
        Log.w(TAG, "Could not start the upload foreground service", error)
        false
      }
    }

    fun update(title: String, body: String, progressPercent: Int?) {
      this.title = title
      this.body = body
      this.progressPercent = progressPercent
      instance?.showNotification()
    }

    fun stop() {
      val service = instance
      if (service != null) {
        service.finish()
      } else if (isStartPending) {
        isStopPending = true
      }
    }
  }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onCreate() {
    super.onCreate()
    instance = this
    val notificationManager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
    notificationManager.createNotificationChannel(
      NotificationChannel(
        NOTIFICATION_CHANNEL_ID,
        getString(R.string.background_worker_notification_channel_name),
        NotificationManager.IMPORTANCE_LOW
      )
    )
    val powerManager = getSystemService(POWER_SERVICE) as PowerManager
    wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "immich:UploadHandover").apply {
      setReferenceCounted(false)
      acquire(WAKE_LOCK_TIMEOUT_MS)
    }
  }

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    isStartPending = false
    try {
      ServiceCompat.startForeground(
        this,
        NOTIFICATION_ID,
        buildNotification(),
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
      )
    } catch (error: Exception) {
      Log.w(TAG, "Could not promote the upload handover to a foreground service", error)
      finish()
      return START_NOT_STICKY
    }

    if (isStopPending) {
      finish()
    }
    return START_NOT_STICKY
  }

  override fun onTimeout(startId: Int, fgsType: Int) {
    Log.w(TAG, "Foreground service time limit reached, stopping the upload handover")
    finish()
  }

  override fun onDestroy() {
    if (instance === this) {
      instance = null
    }
    wakeLock?.takeIf { it.isHeld }?.release()
    wakeLock = null
    super.onDestroy()
  }

  private fun finish() {
    isStopPending = false
    ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
    stopSelf()
  }

  private fun showNotification() {
    val notificationManager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
    notificationManager.notify(NOTIFICATION_ID, buildNotification())
  }

  private fun buildNotification(): Notification {
    val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
      ?: Intent(this, MainActivity::class.java)
    val openApp = PendingIntent.getActivity(
      this,
      0,
      launchIntent,
      PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )
    val progress = progressPercent
    return NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
      .setSmallIcon(R.drawable.notification_icon)
      .setContentTitle(title)
      .setContentText(body)
      .setContentIntent(openApp)
      .setOngoing(true)
      .setOnlyAlertOnce(true)
      .setSilent(true)
      .setCategory(NotificationCompat.CATEGORY_PROGRESS)
      .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
      .setProgress(100, progress ?: 0, progress == null)
      .build()
  }
}

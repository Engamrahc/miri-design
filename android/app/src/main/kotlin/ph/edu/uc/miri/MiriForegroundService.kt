package ph.edu.uc.miri

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

class MiriForegroundService : Service() {

    private val channelId = "miri_fgs_channel"

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = NotificationCompat.Builder(this, channelId)
            .setContentTitle("MIRI Agent Active")
            .setContentText("Ambient tracking and companion overlay are running.")
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()

        // PILOT-A3: a START_STICKY restart happens with MIRI in the
        // background. On Android 12+ startForeground() can then throw
        // ForegroundServiceStartNotAllowedException (on targetSdk 35 / Android
        // 15+ the SYSTEM_ALERT_WINDOW exemption needs a VISIBLE overlay). An
        // uncaught throw here is a "MIRI keeps stopping" dialog. Catch the
        // generic Exception so no API-31 class is referenced, stop cleanly,
        // and do not ask to be restarted again; MainActivity starts the
        // service the next time the student opens MIRI.
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    1001,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                )
            } else {
                startForeground(1001, notification)
            }
        } catch (e: Exception) {
            android.util.Log.w("MiriFGS", "startForeground refused: ${e.message}")
            stopSelf()
            return START_NOT_STICKY
        }

        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "MIRI Background Process",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps the MIRI ambient companion alive."
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(channel)
        }
    }
}

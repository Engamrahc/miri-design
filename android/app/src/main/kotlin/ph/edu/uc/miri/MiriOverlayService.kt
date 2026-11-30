package ph.edu.uc.miri

import android.animation.AnimatorSet
import android.animation.ObjectAnimator
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.widget.LinearLayout
import android.widget.TextView

/**
 * MIRI-NUDGE-01 — transient drift nudge.
 *
 * WHAT CHANGED AND WHY
 * The previous MiriOverlayService was an always-on floating buddy. It was
 * removed because a permanent window over every app is itself a distraction —
 * the exact thing this app exists to reduce. This replaces it with the opposite
 * shape: nothing on screen by default, a small bubble that appears only when
 * MIRI has something to say, then leaves on its own.
 *
 * Modelled on a heads-up notification, not a chat head. There is no persistent
 * bubble to drag, no window to forget about, and nothing to dismiss manually —
 * [DEFAULT_DURATION_MS] and it is gone.
 *
 * RULES ENFORCED HERE (the Dart side enforces when to CALL this):
 *   • one window at a time — a second nudge replaces the text and resets the timer
 *   • auto-dismiss after the requested duration, hard capped at MAX_DURATION_MS
 *   • tap opens MIRI and dismisses
 *   • swipe up dismisses
 *   • FLAG_NOT_FOCUSABLE — never steals input from the app underneath
 */
class MiriOverlayService : Service() {

    companion object {
        const val ACTION_SHOW    = "ph.edu.uc.miri.NUDGE_SHOW"
        const val ACTION_DISMISS = "ph.edu.uc.miri.NUDGE_DISMISS"

        const val EXTRA_MESSAGE  = "message"
        const val EXTRA_EMOTION  = "emotion"
        const val EXTRA_DURATION = "durationMs"

        private const val DEFAULT_DURATION_MS = 6_000L
        private const val MAX_DURATION_MS     = 12_000L
    }

    private var windowManager: WindowManager? = null
    private var bubble: View? = null
    private var faceView: MiriFaceView? = null
    private var textView: TextView? = null
    private var params: WindowManager.LayoutParams? = null

    private val handler = Handler(Looper.getMainLooper())
    private val dismissRunnable = Runnable { dismiss() }

    override fun onCreate() {
        super.onCreate()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_DISMISS -> {
                dismiss()
                return START_NOT_STICKY
            }
            else -> {
                val message = intent?.getStringExtra(EXTRA_MESSAGE)
                    ?: "You scheduled deep work right now."
                val emotion = intent?.getStringExtra(EXTRA_EMOTION) ?: "concerned"
                val duration = (intent?.getLongExtra(EXTRA_DURATION, DEFAULT_DURATION_MS)
                    ?: DEFAULT_DURATION_MS).coerceIn(2_000L, MAX_DURATION_MS)

                show(message, emotion, duration)
            }
        }
        // NOT sticky: if the OS kills us there is nothing to restore. A nudge
        // that reappears an hour later out of context is worse than no nudge.
        return START_NOT_STICKY
    }

    private fun show(message: String, emotion: String, durationMs: Long) {
        val color = MiriFaceView.State.from(emotion).colorHex

        // Already up → swap contents, restart the clock, skip the animation.
        val existing = bubble
        if (existing != null) {
            faceView?.state = MiriFaceView.State.from(emotion)
            faceView?.crying = emotion.contains("cry", ignoreCase = true) // PILOT-FACE-10
            textView?.text = message
            applyChrome(existing, color)
            handler.removeCallbacks(dismissRunnable)
            handler.postDelayed(dismissRunnable, durationMs)
            return
        }

        val metrics = resources.displayMetrics
        fun dp(v: Float) =
            TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, metrics).toInt()

        // MIRI-FACE-01: the same face the Buddy tab paints, not an emoji.
        val face_ = MiriFaceView(this).apply {
            state = MiriFaceView.State.from(emotion)
            crying = emotion.contains("cry", ignoreCase = true) // PILOT-FACE-10
            layoutParams = LinearLayout.LayoutParams(dp(44f), dp(44f))
        }

        val text_ = TextView(this).apply {
            text = message
            textSize = 13.5f
            maxLines = 2
            setTextColor(Color.parseColor("#E6EDF3"))
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
                .apply { marginStart = dp(10f) }
        }

        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12f), dp(10f), dp(16f), dp(10f))
            addView(face_)
            addView(text_)
        }

        applyChrome(row, color)

        val lp = WindowManager.LayoutParams(
            dp(300f),
            WindowManager.LayoutParams.WRAP_CONTENT,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else
                WindowManager.LayoutParams.TYPE_PHONE,
            // NOT_FOCUSABLE keeps every keystroke and tap going to the app
            // underneath. NOT_TOUCH_MODAL means only taps ON the bubble reach us.
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = dp(48f)
        }

        try {
            windowManager?.addView(row, lp)
        } catch (e: Exception) {
            // No SYSTEM_ALERT_WINDOW grant, or OEM refusal. Silent by design:
            // the notification path already covered this nudge.
            stopSelf()
            return
        }

        bubble = row
        faceView = face_
        textView = text_
        params = lp

        attachGestures(row)
        animateIn(row, dp(24f).toFloat())

        handler.removeCallbacks(dismissRunnable)
        handler.postDelayed(dismissRunnable, durationMs)
    }

    private fun applyChrome(view: View, color: String) {
        view.background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, 22f, resources.displayMetrics
            )
            setColor(Color.parseColor("#161B22"))
            setStroke(3, Color.parseColor(color))
        }
        view.elevation = 12f
    }

    private fun attachGestures(view: View) {
        var downY = 0f
        var downX = 0f

        view.setOnTouchListener { _, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    downY = event.rawY
                    true
                }
                MotionEvent.ACTION_UP -> {
                    val dx = event.rawX - downX
                    val dy = event.rawY - downY

                    if (dy < -40f) {
                        dismiss()                       // swipe up = dismiss
                    } else if (kotlin.math.abs(dx) < 12f && kotlin.math.abs(dy) < 12f) {
                        openMiri()                      // tap = open the app
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun animateIn(view: View, dropPx: Float) {
        view.alpha = 0f
        view.translationY = -dropPx
        AnimatorSet().apply {
            playTogether(
                ObjectAnimator.ofFloat(view, "alpha", 0f, 1f),
                ObjectAnimator.ofFloat(view, "translationY", -dropPx, 0f)
            )
            duration = 260
            interpolator = DecelerateInterpolator()
            start()
        }
    }

    private fun openMiri() {
        try {
            val launch = packageManager.getLaunchIntentForPackage(packageName)?.apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            if (launch != null) startActivity(launch)
        } catch (e: Exception) {
            // Nothing useful to do — still dismiss below.
        }
        dismiss()
    }

    private fun dismiss() {
        handler.removeCallbacks(dismissRunnable)
        val view = bubble ?: run { stopSelf(); return }

        val out = ObjectAnimator.ofFloat(view, "alpha", view.alpha, 0f).apply {
            duration = 180
        }
        out.addListener(object : android.animation.AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: android.animation.Animator) {
                removeNow()
            }
        })
        out.start()
    }

    private fun removeNow() {
        bubble?.let {
            try {
                if (it.isAttachedToWindow) windowManager?.removeView(it)
            } catch (e: Exception) {
            }
        }
        bubble = null
        faceView = null
        textView = null
        params = null
        stopSelf()
    }

    override fun onDestroy() {
        handler.removeCallbacks(dismissRunnable)
        bubble?.let {
            try {
                if (it.isAttachedToWindow) windowManager?.removeView(it)
            } catch (e: Exception) {
            }
        }
        bubble = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
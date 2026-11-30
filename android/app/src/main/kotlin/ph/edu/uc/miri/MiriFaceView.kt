package ph.edu.uc.miri

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.View

/**
 * MIRI-FACE-01 — MIRI's face, drawn natively.
 *
 * WHY THIS EXISTS
 * The nudge bubble used to show an emoji. That made three different MIRIs: a
 * BMO-style painted face in the Buddy tab, an emoji in the overlay, and a
 * colour on the ESP32. This class ports _BuddyFacePainter (buddy_tab.dart) to
 * Kotlin so the bubble draws the SAME face, from the same geometry, in the same
 * four states.
 *
 * THE FOUR STATES
 * One state per ML class. No sixth "idle" or "neutral" -- if the model has
 * four outputs, the companion has four faces, and the ESP32 gets four
 * indices.
 *
 *   local#  state          colour   face
 *   0       DEEP_WORK      green    arc (happy) eyes, smile
 *   1       SHALLOW_WORK   cyan     dot eyes, flat mouth
 *   2       DISTRACTED     red      wide eyes, open mouth
 *   3       AT_RISK        amber    dot eyes, frown
 *
 * MIRI-FACE-02: this table used to list DISTRACTED as amber/dot-eyes-frown
 * and AT_RISK as red/wide-eyes-open-mouth. That matched neither the
 * colorHex values nor the geometry branches below. Verified against
 * BuddyEmotion and MiriFace.esp32Index in miri_face.dart before touching
 * anything: DISTRACTED == old alert (red, strongest intervention), AT_RISK
 * == old concerned (amber). The code was correct; only this table was
 * backwards.
 *
 * NOTE: the `index` field on State below is a LOCAL draw index for this
 * view only -- it is NOT the ESP32 wire byte (nothing here ever reads it).
 * The real wire contract is MiriFace.esp32Index in Dart (0-5, sent over
 * BLE); keep the two mappings in step by MEANING (same state = same
 * colour/severity), not by number.
 *
 * Keep this enum, MiriFace in miri_face.dart, and the ESP32 firmware in
 * step.
 */
class MiriFaceView(context: Context) : View(context) {

    enum class State(val index: Int, val colorHex: String) {
        DEEP_WORK(0, "#16A34A"),
        SHALLOW_WORK(1, "#0891B2"),
        DISTRACTED(2, "#DC2626"),
        AT_RISK(3, "#D97706");

        companion object {
            /** Accepts the enum name, the Dart id, or the ESP32 index as text. */
            fun from(raw: String?): State {
                val s = (raw ?: "").trim().lowercase().replace("_", "").replace(" ", "")
                return when (s) {
                    // MIRI-FACE-03: keep in step with MiriFace.fromLabel in
                    // miri_face.dart. 'focused' is the legacy six-state name
                    // for index 1 = SHALLOW_WORK (cyan), not DEEP_WORK.
                    "deepwork", "0", "proud"                 -> DEEP_WORK
                    "shallowwork", "1", "focused", "neutral" -> SHALLOW_WORK
                    "distracted", "alert"               -> DISTRACTED
                    "atrisk", "concerned"               -> AT_RISK
                    else                                -> DISTRACTED
                }
            }
        }
    }

    var state: State = State.DISTRACTED
        set(value) {
            field = value
            invalidate()
        }

    /** PILOT-FACE-10: sustained Distracted -> tears ("distracted_crying"). */
    var crying: Boolean = false
        set(value) {
            field = value
            invalidate()
        }

    private val glintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        alpha = 215
        style = Paint.Style.FILL
    }
    private val tearPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#60A5FA")
        style = Paint.Style.FILL
    }

    private val bodyPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#161B22")
        style = Paint.Style.FILL
    }
    private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
    }
    private val facePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val featureFill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val featureStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }

    private val rect = RectF()
    private val mouthPath = Path()

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)

        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        val accent = Color.parseColor(state.colorHex)
        val cx = w * 0.5f

        // ── body: rounded square with a glowing border ────────────────────
        rect.set(w * 0.06f, h * 0.06f, w * 0.94f, h * 0.94f)
        canvas.drawRoundRect(rect, w * 0.22f, w * 0.22f, bodyPaint)

        borderPaint.color = accent
        borderPaint.strokeWidth = w * 0.055f
        canvas.drawRoundRect(rect, w * 0.22f, w * 0.22f, borderPaint)

        // ── inner face panel ─────────────────────────────────────────────
        facePaint.color = accent
        facePaint.alpha = 36                       // ~0.14 opacity
        rect.set(w * 0.20f, h * 0.22f, w * 0.80f, h * 0.70f)
        canvas.drawRoundRect(rect, w * 0.12f, w * 0.12f, facePaint)

        featureFill.color = accent
        featureStroke.color = accent
        featureStroke.strokeWidth = w * 0.055f

        // ── eyes ─────────────────────────────────────────────────────────
        val eyeY = h * 0.42f
        val eyeDx = w * 0.15f
        val eyeR = if (state == State.DISTRACTED) w * 0.075f else w * 0.058f

        if (state == State.DEEP_WORK) {
            // happy arcs — the only state that "smiles" with its eyes
            for (dx in floatArrayOf(-eyeDx, eyeDx)) {
                rect.set(cx + dx - eyeR, eyeY - eyeR, cx + dx + eyeR, eyeY + eyeR)
                canvas.drawArc(rect, 195f, 150f, false, featureStroke)
            }
        } else {
            for (dx in floatArrayOf(-eyeDx, eyeDx)) {
                canvas.drawCircle(cx + dx, eyeY, eyeR, featureFill)
                // PILOT-FACE-10: eye glint, same as the Buddy tab face.
                canvas.drawCircle(cx + dx - eyeR * 0.35f, eyeY - eyeR * 0.35f, eyeR * 0.28f, glintPaint)
            }
            if (crying) {
                for (dx in floatArrayOf(-eyeDx, eyeDx)) {
                    val tx = cx + dx + (if (dx < 0f) -eyeR * 0.6f else eyeR * 0.6f)
                    canvas.drawCircle(tx, eyeY + eyeR * 2.0f, w * 0.035f, tearPaint)
                    canvas.drawCircle(tx, eyeY + eyeR * 3.4f, w * 0.028f, tearPaint)
                }
            }
        }

        // ── mouth ────────────────────────────────────────────────────────
        val mouthY = h * 0.58f
        val half = w * 0.13f

        if (state == State.DISTRACTED) {
            canvas.drawCircle(cx, mouthY + h * 0.02f, w * 0.055f, featureStroke)
        } else {
            val curve = when (state) {
                State.DEEP_WORK    ->  0.085f
                State.SHALLOW_WORK ->  0.010f
                State.DISTRACTED   ->  0f
                State.AT_RISK      -> -0.055f
            } * h

            mouthPath.reset()
            mouthPath.moveTo(cx - half, mouthY)
            mouthPath.quadTo(cx, mouthY + curve, cx + half, mouthY)
            canvas.drawPath(mouthPath, featureStroke)
        }
    }
}
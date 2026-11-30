/* ============================================================================
   MIRI_Phase_C_Landscape.ino  —  MIRI Buddy Phase C firmware
   Target : ESP32-S3-DevKitC-1 (N8R8)  |  Arduino ESP32 core 2.0.x
   Wiring : MIRI-HW-007 Rev A (locked pin map, Section 4)
   Rev    : 3.2 - DEFENSE (Nov 28 2026) MIRI-HW-32:
             + 4-slot emotion queue: fast state changes (accelerated demo,
               step-by-step recovery) are never dropped, always in order
             + when a newer state is already queued, the long arm gesture
               is skipped so the Buddy keeps pace with the app
             + face shows the thesis state name under the mouth
               (DEEP WORK / SHALLOW / AT-RISK / DISTRACTED / FREE TIME)
             + no battery sense line -> reports 255 ("unknown"), not 100%
             + boot self-test now really tests each arm (was the head 3x)
             Opcodes and the 0x01 emotion table are unchanged.
   Rev    : 3.1 - EXHIBIT (Nov 2026) MIRI-HW-31:
             + boots with a cute "hel-lo!" + arm wave
             + says "bye-bye!" + waves when the app / phone Bluetooth drops
             + new reaction 0x06 id 10 = HEHE (app face tapped) with giggle
             + head touch giggles and reports to the app at once (telemetry)
             + NEUTRAL is "Free time": calm silver, no vibration
             + eyes stay centred (no look-around), no drawn hand: hello /
               bye-bye show pink blush cheeks and the real arms wave
             Opcodes and the 0x01 emotion table are unchanged.
   Rev    : 3.0 - TEAM TEST ROUND (Oct 2026): MIRI's voice + new moves
             + babble voice on the buzzer (reactions + emotion changes)
             + yawn when falling asleep, wake-up hop, waving WELCOME BACK
             + sob / grin / worried sounds when a face gets stronger
             Opcodes unchanged; 0x06 now also accepts id 7 (welcome back).
   Rev    : 2.9 final - PILOT FEEDBACK (Sept 2026), screen + reactions only:
             + final: 0x03 [ms] = vibration pulse (bare 0x03 still = ALERT)
             + colours match the app's MiriFacePalette (eye-colour states)
             + boot logo, link dot (app connected / lost), status view
             + session clock view (new opcode 0x05), reactions (new 0x06)
             + stronger faces by hold time: grin / worried / crying
             + idle life: blink, look-around, drifting z
             Opcodes 0x00-0x04 and the 0x01 emotion table are unchanged.
   Rev    : 2.7  — GENTLE HEAD NOD + INDIVIDUAL SERVO TESTS + SERVO RELIABILITY
             + head center fixed at 90°, gentle +/-20° nod
             + individual servo startup diagnostics
             + wider servo pulse range for common MG90S-class servos
   Rev    : 2.6  —  SEQUENCED ALERT MOTION + NON-BLOCKING TOUCH RESET + STATE ACTUATORS
             + touch can stop an active reaction and return to NEUTRAL
             + both arm servos are commanded together
   ============================================================================ */
#include <Arduino.h>
#include <SPI.h>
#include <Adafruit_GFX.h>
#include <Adafruit_ILI9341.h>
#include <Adafruit_NeoPixel.h>
#include <ESP32Servo.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>

/* ---------------------------------------------------------------- PIN MAP
   HW-007 Section 4 Pinout definition                                       */
#define TFT_SCK    12
#define TFT_MOSI   11
#define TFT_MISO   13
#define TFT_CS     10
#define TFT_DC      9
#define TFT_RST    14
#define TFT_LED     8

#define SERVO_HEAD  4
#define SERVO_ARM_L 1
#define SERVO_ARM_R 2

#define RING_PIN    5
#define TOUCH_PIN   6
#define BUZZ_PIN    7
#define VIBE_PIN   21
#define BATT_ADC_PIN   -1
#define BATT_DIV_RATIO 2.0f

/* ------------------------------------------------------------ LEDC CHANNELS */
#define BUZZ_CH   4
#define VIBE_CH   6
#define VIBE_FREQ 10000
#define VIBE_RES  8

/* --------------------------------------------------------------- BEHAVIOUR */
#define RUN_SELFTEST      1
#define RING_BRIGHT_IDLE  90
#define RING_BRIGHT_MOTION 45
#define SERVO_STAGGER_MS  120
#define TELEMETRY_MS      2000
#define TOUCH_DEBOUNCE_MS 250
#define TOUCH_HOLD_MS      25
#define TOUCH_RESET_EMOTION EMO_FOCUSED
#define VIBE_DUTY_ON      200   // BUGFIX: real PWM duty (0-255), not boolean

/* STATE FEEDBACK SCALE (byte = BuddyEmotion.esp32Index in the app)
   0 PROUD     = Deep Work    : green, no vibration
   1 FOCUSED   = Shallow Work : cyan / blue ring, no vibration
   2 NEUTRAL   = Free time    : calm silver, no vibration
   3 CONCERNED = At-Risk      : amber, medium vibration (duty 170)
   4 ALERT     = Distracted   : red flash + continuous alarm + max vibration
                                (duty 255) until TTP223 touch or next state */
#define VIBE_DUTY_SHALLOW 100
#define VIBE_DUTY_AT_RISK 170
#define VIBE_DUTY_ALERT   255

#define VIBE_DUR_SHALLOW  500
#define VIBE_DUR_AT_RISK  800

#define ALERT_BEEP_ON_MS  180
#define ALERT_BEEP_OFF_MS 120
#define ALERT_FLASH_MS    250

/* Head is mounted horizontally: 90 = straight/centered look-ahead.
   All nod motion stays within +/-20 deg of center so it reads as a
   gentle nod rather than a wide pan. */
#define HEAD_CENTER   100
#define HEAD_NOD_DEG  10
#define HEAD_NOD_PAUSE_MS 260
#define SERVO_MIN_US  600
#define SERVO_MAX_US  2400
#define SERVO_SETTLE_MS 180

/* ------------------------------------------------------------------ GLOBALS */
SPIClass fspi(FSPI);
Adafruit_ILI9341 tft(&fspi, TFT_DC, TFT_CS, TFT_RST);
Adafruit_NeoPixel ring(8, RING_PIN, NEO_GRB + NEO_KHZ800);
Servo servoHead, servoArmL, servoArmR;

/* Emotion indices MUST match BuddyEmotion.esp32Index in the Flutter app. */
enum Emotion : uint8_t {
  EMO_PROUD     = 0,
  EMO_FOCUSED   = 1,
  EMO_NEUTRAL   = 2,
  EMO_CONCERNED = 3,
  EMO_ALERT     = 4,
  EMO_IDLE      = 5
};

static const char* EMO_NAME[6] = {
  "PROUD", "FOCUSED", "NEUTRAL", "CONCERNED", "ALERT", "IDLE"
};

/* PILOT-HW rev 2.9 types. Declared up here so the Arduino IDE's generated
   function prototypes can see them. */
enum ViewId : uint8_t { VIEW_FACE, VIEW_TIMER, VIEW_STATUS };
enum EyeShape : uint8_t { EYE_ARC, EYE_DOT, EYE_WIDE, EYE_LINE, EYE_SAD };

struct Look {
  EyeShape eye;
  float mouth;        // fraction of SCR_H, + smile / - frown
  bool openMouth;
  bool grin;
  bool tears;
  bool sparkles;
  bool brows;         // worried brows (inner ends raised)
  bool sleepy;        // drifting z
  bool drift;         // slow look-around
  bool yawn;          // 3.0: big O mouth that opens and closes
  bool wave;          // 3.0: waving hand
};

/* 3.0: one babble syllable = a pitch glide on the buzzer (f0 -> f1 Hz over
   ms). f0 == 0 is a rest. Declared up here for the IDE's prototypes. */
struct Syl { uint16_t f0; uint16_t f1; uint16_t ms; };


/* 3.2: emotion commands are QUEUED, not overwritten. A single pending slot
   dropped intermediate states whenever two arrived during one gesture
   (e.g. AT-RISK -> SHALLOW -> DEEP during a step-by-step recovery). The BLE
   callback runs on the BLE task, loop() on the Arduino task, so both ends
   of the ring buffer are guarded by a spinlock. Holds 3 commands; if a
   4th arrives before loop() catches up, the oldest is dropped. */
#define EMO_QUEUE_LEN 4
volatile uint8_t emoQ[EMO_QUEUE_LEN];
volatile uint8_t emoHead = 0, emoTail = 0;
portMUX_TYPE emoMux = portMUX_INITIALIZER_UNLOCKED;

void enqueueEmotion(uint8_t e) {
  portENTER_CRITICAL(&emoMux);
  uint8_t next = (emoTail + 1) % EMO_QUEUE_LEN;
  if (next == emoHead) emoHead = (emoHead + 1) % EMO_QUEUE_LEN;  // full: drop oldest
  emoQ[emoTail] = e;
  emoTail = next;
  portEXIT_CRITICAL(&emoMux);
}

int dequeueEmotion() {
  int e = -1;
  portENTER_CRITICAL(&emoMux);
  if (emoHead != emoTail) {
    e = emoQ[emoHead];
    emoHead = (emoHead + 1) % EMO_QUEUE_LEN;
  }
  portEXIT_CRITICAL(&emoMux);
  return e;
}

bool hasQueuedEmotion() {
  portENTER_CRITICAL(&emoMux);
  bool has = (emoHead != emoTail);
  portEXIT_CRITICAL(&emoMux);
  return has;
}

void clearEmotionQueue() {
  portENTER_CRITICAL(&emoMux);
  emoHead = emoTail;
  portEXIT_CRITICAL(&emoMux);
}
volatile bool     pendingAlert   = false;
volatile int16_t  pendingServoId = -1;
volatile uint8_t  pendingServoDeg = 90;
volatile bool     pendingRaw     = false;
volatile uint16_t pendingVibeMs  = 0;      // PILOT-HW final: 0x03 vibration pulse
volatile uint8_t  rawR = 0, rawG = 0, rawB = 0;

Emotion currentEmotion = EMO_IDLE;
bool    bleConnected   = false;
uint8_t petEventFlag   = 0;
uint32_t lastTelemetry = 0;
BLECharacteristic* telChar = nullptr;

/* Persistent ALERT feedback.  Once DISTRACTED/ALERT is entered, these
   actuators stay active until the TTP223 is touched. */
bool alertModeActive = false;
uint32_t alertFlashAt = 0;
uint32_t alertBeepAt = 0;
bool alertLedOn = false;
bool alertBeepOn = false;

/* Touch-stop control.  The old firmware only read the touch pad after a
   complete blocking reaction, so touches were missed.  These flags are
   checked from the interruptible waits used by servos, vibration, LEDs,
   and buzzer sequences. */
volatile bool touchResetRequested = false;
bool touchAbortEnabled = false;
bool touchWaitingRelease = false;
void serviceAlertFeedback();
void ringFill(uint8_t r, uint8_t g, uint8_t b, uint8_t bright);
uint32_t lastTouchAccepted = 0;
uint32_t touchHighSince = 0;

bool pollTouchStop() {
  if (!touchAbortEnabled) return false;

  bool high = (digitalRead(TOUCH_PIN) == HIGH);

  // After a reset, require the user to release the TTP223 before another
  // touch can be accepted. This is non-blocking, so BLE continues running.
  if (touchWaitingRelease) {
    if (!high) {
      touchWaitingRelease = false;
      touchHighSince = 0;
      Serial.println("[TOUCH] released - ready for next touch");
    }
    return touchResetRequested;
  }
  uint32_t now = millis();

  if (!high) {
    touchHighSince = 0;
    return touchResetRequested;
  }

  if (touchHighSince == 0) touchHighSince = now;

  if (!touchResetRequested &&
      (now - touchHighSince >= TOUCH_HOLD_MS) &&
      (now - lastTouchAccepted >= TOUCH_DEBOUNCE_MS)) {
    lastTouchAccepted = now;
    touchResetRequested = true;
    petEventFlag = 1;
    Serial.println("[TOUCH] stop requested -> returning to FOCUSED (Shallow Work)");
  }
  return touchResetRequested;
}

bool waitInterruptible(uint32_t ms) {
  uint32_t start = millis();
  while (millis() - start < ms) {
    if (pollTouchStop()) return false;
    if (alertModeActive) serviceAlertFeedback();
    delay(5);
  }
  return !touchResetRequested;
}

/* ============================================================== ACTUATORS */
void setVibration(uint8_t duty) {
  ledcWrite(VIBE_CH, duty);
  Serial.printf("[VIBRO] duty=%u\n", duty);
}

void buzz(uint16_t freq, uint16_t ms) {
  if (freq == 0) {
    ledcWrite(BUZZ_CH, 0);
    waitInterruptible(ms);
    return;
  }
  ledcSetup(BUZZ_CH, freq, 10);
  ledcAttachPin(BUZZ_PIN, BUZZ_CH);
  ledcWrite(BUZZ_CH, 512);
  waitInterruptible(ms);
  ledcWrite(BUZZ_CH, 0);
}

/* ===================================================== 3.0: MIRI'S VOICE
   Pilot feedback asked for MIRI to "talk in its own language". These are
   original babble phrases: each syllable is a quick pitch glide, so the
   buzzer sounds chatty instead of beepy. Touch still interrupts. */
void babble(const Syl* s, int n) {
  ledcAttachPin(BUZZ_PIN, BUZZ_CH);
  for (int i = 0; i < n && !touchResetRequested; i++) {
    if (s[i].f0 == 0) { ledcWriteTone(BUZZ_CH, 0); waitInterruptible(s[i].ms); continue; }
    int steps = s[i].ms / 12; if (steps < 1) steps = 1;
    for (int k = 0; k < steps && !touchResetRequested; k++) {
      int32_t f = (int32_t)s[i].f0 + ((int32_t)s[i].f1 - (int32_t)s[i].f0) * k / steps;
      ledcWriteTone(BUZZ_CH, (uint32_t)f);
      waitInterruptible(12);
    }
  }
  ledcWriteTone(BUZZ_CH, 0);
}
#define BABBLE(arr) babble(arr, sizeof(arr) / sizeof(arr[0]))

// 3.1: cuter two-syllable "hel-LO!" with a little lift at the end.
static const Syl PH_HELLO[]     = {{880,1180,120},{0,0,35},{1250,1650,150},{1650,1500,90},{0,0,40},{1800,2100,70}};
// 3.1: "bye-bye!" - two falling, sing-song syllables and a soft tail.
static const Syl PH_BYE[]       = {{1500,1150,170},{0,0,70},{1350,950,230},{0,0,60},{1000,1150,90},{1150,900,160}};
// 3.1: giggle for petting / app tap - quick bouncy trill.
static const Syl PH_GIGGLE[]    = {{1600,1900,55},{0,0,25},{1500,1800,55},{0,0,25},{1700,2000,55},{0,0,25},{1900,2300,90}};
static const Syl PH_LETSGO[]    = {{1000,1100,80},{0,0,25},{1100,1250,80},{0,0,25},{1300,1900,160}};
static const Syl PH_NAILED[]    = {{1200,1350,80},{0,0,25},{1350,1500,80},{0,0,25},{1500,2200,220}};
static const Syl PH_STOPPED[]   = {{1200,1000,160},{0,0,40},{1000,650,300}};
static const Syl PH_BREAK[]     = {{1300,900,280},{0,0,50},{1000,1050,120}};
static const Syl PH_RESUMED[]   = {{1000,1400,90},{0,0,30},{1300,1700,110}};
static const Syl PH_LOST[]      = {{1100,1100,110},{0,0,60},{900,800,180},{0,0,40},{1000,1400,140}};
static const Syl PH_WELCOME[]   = {{950,1250,90},{1250,1050,110},{0,0,50},{1000,1300,90},{1300,1600,150}};
static const Syl PH_YAWN[]      = {{1400,700,700},{700,550,250}};
static const Syl PH_WAKE[]      = {{700,1800,140},{0,0,30},{1700,2000,80}};
static const Syl PH_PROUD[]     = {{1200,1700,200}};
static const Syl PH_FOCUSED[]   = {{1000,1000,80},{0,0,30},{1100,1250,120}};
static const Syl PH_NEUTRAL[]   = {{1050,1000,140}};
static const Syl PH_CONCERNED[] = {{900,820,160},{0,0,50},{820,1100,160}};
static const Syl PH_SOB[]       = {{1200,950,140},{0,0,40},{1150,900,130},{0,0,40},{1100,700,220}};
static const Syl PH_GRIN[]      = {{1300,1400,80},{0,0,30},{1450,1600,100}};
static const Syl PH_WORRIED[]   = {{1000,850,160},{0,0,60},{950,780,200}};

void moveServo(Servo& s, int pin, int deg, int settleMs = 220) {
  if (!s.attached()) {
    s.setPeriodHertz(50);
    s.attach(pin, SERVO_MIN_US, SERVO_MAX_US);
  }
  s.write(constrain(deg, 0, 180));
  waitInterruptible(settleMs);
}

/* Command BOTH arm servos before waiting.  This makes their motion start
   together instead of finishing the left arm before commanding the right. */
void moveArmsSync(int leftDeg, int rightDeg, int settleMs = 250) {
  if (!servoArmL.attached()) {
    servoArmL.setPeriodHertz(50);
    servoArmL.attach(SERVO_ARM_L, SERVO_MIN_US, SERVO_MAX_US);
  }
  if (!servoArmR.attached()) {
    servoArmR.setPeriodHertz(50);
    servoArmR.attach(SERVO_ARM_R, SERVO_MIN_US, SERVO_MAX_US);
  }
  servoArmL.write(constrain(leftDeg, 0, 180));
  servoArmR.write(constrain(rightDeg, 0, 180));
  waitInterruptible(settleMs);
}

/* 3.2: tests the servo on the pin it is given. 3.1 attached every servo
   object to SERVO_HEAD, so the "LEFT" and "RIGHT" arm tests nodded the head
   again and the arms were never checked at boot. */
void servoTestOne(Servo& s, int pin, const char* name, int testDeg) {
  int center = (pin == SERVO_HEAD) ? HEAD_CENTER : 90;
  Serial.printf("[SERVO TEST] %s: %d -> %d -> %d\n", name, center, testDeg, center);
  if (!s.attached()) {
    s.setPeriodHertz(50);
    s.attach(pin, SERVO_MIN_US, SERVO_MAX_US);
  }
  s.write(center);
  delay(300);
  s.write(constrain(testDeg, 0, 180));
  delay(500);
  s.write(center);
  delay(400);
}

void releaseServos() {
  if (servoHead.attached()) servoHead.detach();
  if (servoArmL.attached()) servoArmL.detach();
  if (servoArmR.attached()) servoArmR.detach();
}

/* All three servos move ONE AT A TIME.  This deliberately avoids the
   simultaneous startup-current spike of two/three servos.  The order is
   always HEAD -> LEFT ARM -> RIGHT ARM. */
bool moveAllServosSequential(int headDeg, int leftDeg, int rightDeg,
                             int headPause = 500, int armPause = 600) {
  moveServo(servoHead, SERVO_HEAD, headDeg, headPause);
  if (touchResetRequested) return false;

  moveServo(servoArmL, SERVO_ARM_L, leftDeg, armPause);
  if (touchResetRequested) return false;

  moveServo(servoArmR, SERVO_ARM_R, rightDeg, armPause);
  return !touchResetRequested;
}

/* Sequential return to the neutral pose: HEAD -> LEFT -> RIGHT. */
bool centerAllServosSequential(int pauseMs = 500) {
  return moveAllServosSequential(HEAD_CENTER, 90, 90, pauseMs, pauseMs);
}

/* Blocking vibration pulse for SHALLOW/AT-RISK.  ALERT is persistent
   and is handled by serviceAlertFeedback() instead of this function. */
void vibratePulse(uint16_t durationMs, uint8_t duty) {
  if (durationMs == 0) return;
  setVibration(duty);
  waitInterruptible(durationMs);
  setVibration(0);
}

void vibrateForEmotion(Emotion e) {
  switch (e) {
    case EMO_PROUD:
    case EMO_FOCUSED:   // DEEP WORK (PROUD) / SHALLOW WORK (FOCUSED): quiet
      setVibration(0);
      break;
    case EMO_NEUTRAL:   // 3.1: FREE TIME - MIRI stays calm, no vibration
      setVibration(0);
      break;
    case EMO_CONCERNED: // AT-RISK: stronger vibration pulse
      vibratePulse(VIBE_DUR_AT_RISK, VIBE_DUTY_AT_RISK);
      break;
    case EMO_ALERT:     // DISTRACTED: persistent vibration
      setVibration(VIBE_DUTY_ALERT);
      break;
    case EMO_IDLE:
      setVibration(0);
      break;
  }
}

/* Persistent DISTRACTED feedback.  This is deliberately non-blocking so
   BLE commands and the TTP223 can still be processed while ALERT is active. */
void startAlertFeedback() {
  alertModeActive = true;
  alertFlashAt = millis();
  alertBeepAt = millis();
  alertLedOn = false;
  alertBeepOn = false;
  setVibration(VIBE_DUTY_ALERT);
  ledcWrite(BUZZ_CH, 0);
  ringFill(0, 0, 0, 0);
}

void stopAlertFeedback() {
  alertModeActive = false;
  alertLedOn = false;
  alertBeepOn = false;
  ledcWrite(BUZZ_CH, 0);
  setVibration(0);
  ringFill(0, 0, 0, 0);
}

void serviceAlertFeedback() {
  if (!alertModeActive || currentEmotion != EMO_ALERT) return;

  uint32_t now = millis();

  // Red LED continuously flashes while DISTRACTED.
  if (now - alertFlashAt >= ALERT_FLASH_MS) {
    alertFlashAt = now;
    alertLedOn = !alertLedOn;
    if (alertLedOn) ringFill(255, 0, 0, RING_BRIGHT_IDLE);
    else ringFill(0, 0, 0, 0);
  }

  // Continuous repeating alarm sound while DISTRACTED.
  if (alertBeepOn) {
    if (now - alertBeepAt >= ALERT_BEEP_ON_MS) {
      alertBeepOn = false;
      alertBeepAt = now;
      ledcWrite(BUZZ_CH, 0);
    }
  } else {
    if (now - alertBeepAt >= ALERT_BEEP_OFF_MS) {
      alertBeepOn = true;
      alertBeepAt = now;
      ledcSetup(BUZZ_CH, 1760, 10);
      ledcAttachPin(BUZZ_PIN, BUZZ_CH);
      ledcWrite(BUZZ_CH, 512);
    }
  }

  // Keep the strongest vibration continuously ON.
  ledcWrite(VIBE_CH, VIBE_DUTY_ALERT);
}

/* Gentle nod: moves head to HEAD_CENTER + deltaDeg (clamped to
   +/-HEAD_NOD_DEG) then eases back to straight-ahead center. */
void nodHead(int deltaDeg, int settleMs = HEAD_NOD_PAUSE_MS) {
  int amt = constrain(deltaDeg, -HEAD_NOD_DEG, HEAD_NOD_DEG);
  // Horizontal-mounted head servo: 90° is straight ahead.
  // Use only a gentle +/-20° tilt and always return to center.
  moveServo(servoHead, SERVO_HEAD, HEAD_CENTER + amt, settleMs);
  if (!touchResetRequested) moveServo(servoHead, SERVO_HEAD, HEAD_CENTER, settleMs);
}

/* ------------------------------------------------------------- LED RING */
void ringFill(uint8_t r, uint8_t g, uint8_t b, uint8_t bright) {
  ring.setBrightness(bright);
  for (int i = 0; i < 8; i++) ring.setPixelColor(i, ring.Color(r, g, b));
  ring.show();
}

void ringLatch(uint8_t r, uint8_t g, uint8_t b, uint8_t bright) {
  for (int k = 0; k < 3; k++) { ringFill(r, g, b, bright); if (!waitInterruptible(8)) break; }
}

void ringSpin(uint8_t r, uint8_t g, uint8_t b, uint8_t loops, uint16_t stepMs) {
  ring.setBrightness(RING_BRIGHT_MOTION);
  for (uint8_t l = 0; l < loops; l++) {
    for (int i = 0; i < 8; i++) {
      ring.clear();
      ring.setPixelColor(i, ring.Color(r, g, b));
      ring.setPixelColor((i + 7) % 8, ring.Color(r / 4, g / 4, b / 4));
      ring.show();
      if (!waitInterruptible(stepMs)) return;
    }
  }
}

void ringPulse(uint8_t r, uint8_t g, uint8_t b, uint8_t times) {
  for (uint8_t t = 0; t < times; t++) {
    for (int v = 20; v <= RING_BRIGHT_IDLE; v += 10) { ringFill(r, g, b, v); if (!waitInterruptible(12)) return; }
    for (int v = RING_BRIGHT_IDLE; v >= 20; v -= 10) { ringFill(r, g, b, v); if (!waitInterruptible(12)) return; }
  }
}

/* ================================================================== FACE
   320x240 landscape face rendering.
   Pixel-accurate translation of Flutter `_BuddyFacePainter` (`buddy_avatar.dart`).

   NOTE: eye geometry constants (eyeY / eyeDx / eyeR) are shared between
   drawFace() and drawEyesBlink(). They MUST stay identical between the two
   functions, or blinking will clear/redraw eyes at the wrong coordinates
   and leave ghost artifacts on screen. See EYE_Y / EYE_DX / EYE_R below.
*/
#define SCR_W 320
#define SCR_H 240

// Shared eye-position constants (BUGFIX: previously drawFace() used
// 0.32/0.20/0.08 while drawEyesBlink() used 0.40/0.15/0.05 — mismatched,
// causing blink artifacts. Now both functions use these single definitions.)
#define EYE_Y_FRAC   0.32f
#define EYE_DX_FRAC  0.20f
#define EYE_R_FRAC       0.08f
#define EYE_R_ALERT_FRAC 0.062f

// PILOT-HW rev 2.9: colours = the app's MiriFacePalette (RGB565), so the
// robot and the Buddy tab show the same colour for the same state.
#define COLOR_BODY_BG   0x10E4  // #161B22 dark navy body
#define COLOR_GREEN     0x1509  // #16A34A  PROUD
#define COLOR_CYAN      0x0C96  // #0891B2  FOCUSED / NEUTRAL
#define COLOR_AMBER     0xDBA0  // #D97706  CONCERNED
#define COLOR_RED       0xD924  // #DC2626  ALERT
#define COLOR_GRAY      0x9517  // #94A3B8  IDLE
#define COLOR_CALM      0xCEBC  // #CBD5E1  NEUTRAL / Free time (3.1)
#define COLOR_TEAR      0x653F  // #60A5FA
#define COLOR_TEAR_DIM  0x19CB  // #1E3A5F  tear streak
#define COLOR_YELLOW    0xFE62  // #FACC15  sparkles / completed
#define COLOR_TEAL      0x2EB7  // #2DD4BF  break
#define COLOR_SKY       0x3DFF  // #38BDF8  hello
#define COLOR_LIME      0xA726  // #A3E635  logo / timer
#define COLOR_DIM       0x320A  // #334155  bar background
#define COLOR_PROUD     COLOR_GREEN
#define COLOR_FOCUSED   COLOR_CYAN
#define COLOR_NEUTRAL   COLOR_CALM   // 3.1: cyan now only means Shallow Work
#define COLOR_CONCERNED COLOR_AMBER
#define COLOR_ALERT     COLOR_RED
#define COLOR_IDLE      COLOR_GRAY

uint16_t getEmotionColor(Emotion e) {
  switch (e) {
    case EMO_PROUD:     return COLOR_PROUD;
    case EMO_FOCUSED:   return COLOR_FOCUSED;
    case EMO_NEUTRAL:   return COLOR_NEUTRAL;
    case EMO_CONCERNED: return COLOR_CONCERNED;
    case EMO_ALERT:     return COLOR_ALERT;
    case EMO_IDLE:      return COLOR_IDLE;
    default:            return COLOR_NEUTRAL;
  }
}

/* Helper: Color blending to simulate Flutter alpha transparency (0.12 overlay) */
uint16_t blendAlpha12(uint16_t fgCol) {
  uint8_t r = ((fgCol >> 11) & 0x1F) * 0.12f + ((COLOR_BODY_BG >> 11) & 0x1F) * 0.88f;
  uint8_t g = ((fgCol >> 5) & 0x3F) * 0.12f + ((COLOR_BODY_BG >> 5) & 0x3F) * 0.88f;
  uint8_t b = (fgCol & 0x1F) * 0.12f + (COLOR_BODY_BG & 0x1F) * 0.88f;
  return (r << 11) | (g << 5) | b;
}

/* Quadratic Bezier curve drawing with configurable thickness */
void drawQuadraticBezierThick(int x0, int y0, int x1, int y1, int x2, int y2, uint16_t col, int thickness) {
  for (float t = 0; t <= 1.0f; t += 0.01f) {
    float mt = 1.0f - t;
    int x = (int)(mt * mt * x0 + 2 * mt * t * x1 + t * t * x2);
    int y = (int)(mt * mt * y0 + 2 * mt * t * y1 + t * t * y2);
    tft.fillCircle(x, y, thickness / 2, col);
  }
}

/* ================================================================ FACE ENGINE
   PILOT-HW rev 2.9 (pilot feedback, Sept 2026). Everything below replaces the
   old drawFace()/drawEyesBlink() pair.

   * Colours now use the app's MiriFacePalette, so the robot and the Buddy tab
     show the same colour for the same state (eye-colour feedback).
   * Expression INTENSITY comes from how long the current emotion has held
     (same thresholds as the app): PROUD 20 min -> grin + sparkles,
     CONCERNED 5 min -> worried brows, ALERT 10 min -> crying.
   * Idle life: blink, slow look-around, drifting "z" while IDLE.
   * Reactions (opcode 0x06, plus local link events) show for 3-4 s, then the
     emotion face returns. They never change currentEmotion.
   * Views: FACE -> TIMER (only while a session clock is set, opcode 0x05)
     -> STATUS -> FACE. ALERT and reactions always keep the FACE on screen.
   * Link dot, top-right: green = app connected, red = link lost,
     grey = not connected since boot.

   The 0x01 emotion table (indices 0-5, TC-U31) is unchanged. */

// Set to 1 for a bench test: the minute thresholds below become seconds.
#define FAST_TEST 0
#if FAST_TEST
  #define THRESH_UNIT_MS 1000UL
#else
  #define THRESH_UNIT_MS 60000UL
#endif
#define GRIN_AFTER_MS   (20UL * THRESH_UNIT_MS)
#define WORRY_AFTER_MS  (5UL * THRESH_UNIT_MS)
#define CRY_AFTER_MS    (10UL * THRESH_UNIT_MS)

#define VIEW_FACE_MS    10000UL
#define VIEW_TIMER_MS    6000UL
#define VIEW_STATUS_MS   4000UL
#define ANIM_STEP_MS      120UL
#define LOOK_STEP_MS     2500UL

#define EYE_Y       (SCR_H * EYE_Y_FRAC)
#define EYE_DX      (SCR_W * EYE_DX_FRAC)
#define EYE_R       (SCR_W * EYE_R_FRAC)
#define EYE_R_WIDE  (SCR_W * 0.09f)
#define STROKE_W    ((int)(SCR_W * 0.022f))
#define MOUTH_Y     (SCR_H * 0.72f)
#define MOUTH_HALF  (SCR_W * 0.16f)

// Reaction ids = MiriReaction.index in the Flutter app.
#define RX_STARTED    0
#define RX_COMPLETED  1
#define RX_ENDED      2
#define RX_BREAK      3
#define RX_RESUMED    4
#define RX_HELLO      5
#define RX_LINK_LOST  6
#define RX_WELCOME    7   // 3.0: = MiriReaction.welcomeBack in the app
#define RX_YAWN       8   // 3.0: local only
#define RX_WAKE       9   // 3.0: local only
#define RX_PET       10   // 3.1: app face tapped (0x06 id 10) / head petted

static const char* RX_CAPTION[11] = {
  "LET'S GO!", "NAILED IT!", "STOPPED EARLY", "BREAK TIME",
  "BACK TO IT", "HELLO!", "BYE BYE!", "WELCOME BACK!", "*YAWN*", "I'M UP!",
  "HEHE!"
};
/* 3.2: the screen names the thesis classes, so the panel can read the
   classifier's state on the hardware itself. */
static const char* STATE_LABEL[6] = {
  "DEEP WORK", "SHALLOW", "FREE TIME", "AT-RISK", "DISTRACTED", "RESTING"
};

static Look mkLook(EyeShape e, float mouth, bool openMouth = false,
                   bool grin = false, bool tears = false, bool sparkles = false,
                   bool brows = false, bool sleepy = false, bool drift = false) {
  Look L;
  L.eye = e; L.mouth = mouth; L.openMouth = openMouth; L.grin = grin;
  L.tears = tears; L.sparkles = sparkles; L.brows = brows;
  L.sleepy = sleepy; L.drift = drift;
  L.yawn = false; L.wave = false;
  return L;
}

// ---- state ------------------------------------------------------------------
uint32_t emotionSince = 0;
ViewId   currentView = VIEW_FACE;
uint32_t viewSince = 0;
bool     faceStrong = false;
int      eyeShift = 0;
uint8_t  lookStep = 0;
uint32_t nextLookAt = 0;
uint32_t nextAnimAt = 0;
uint8_t  animPhase = 0;
int      tearPrevY[2] = { -1, -1 };
int      zPrevX = -1, zPrevY = -1;

// Session clock (opcode 0x05). Counted locally between syncs.
volatile bool    pendingTimer = false;
volatile uint8_t rxTimer[7];
uint8_t  tMode = 0, tRound = 0, tRounds = 0;   // 0 none,1 countdown,2 countup,3 focus,4 break,5 done
uint16_t tSecs = 0, tLen = 0;
uint32_t tRxAt = 0;
int      lastSecShown = -1;
char     lastTimerLabel[16] = "";

// Reactions (opcode 0x06) and link events from the BLE callbacks.
volatile int16_t pendingReaction = -1;
volatile uint8_t linkEvent = 0;     // 1 = connected, 2 = lost
int8_t   activeReaction = -1;
uint32_t reactionUntil = 0;
bool     everConnected = false;

uint8_t readBatteryPercent();       // defined in the BLE section

// ---- small drawing helpers ----------------------------------------------------
void drawCentered(const char* s, int y, uint8_t size, uint16_t fg, uint16_t bg) {
  int w = (int)strlen(s) * 6 * size - size;
  tft.setTextSize(size);
  tft.setTextColor(fg, bg);
  tft.setCursor((SCR_W - w) / 2, y);
  tft.print(s);
}

void thickLine(float x0, float y0, float x1, float y1, int w, uint16_t col) {
  float len = sqrtf((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
  int steps = (int)len + 1;
  for (int i = 0; i <= steps; i++) {
    float t = (float)i / steps;
    tft.fillCircle((int)(x0 + (x1 - x0) * t), (int)(y0 + (y1 - y0) * t), w / 2, col);
  }
}

void drawStar(int cx, int cy, int r, uint16_t col) {
  int k = r / 3 + 1;
  tft.fillTriangle(cx - k, cy, cx + k, cy, cx, cy - r, col);
  tft.fillTriangle(cx - k, cy, cx + k, cy, cx, cy + r, col);
  tft.fillTriangle(cx, cy - k, cx, cy + k, cx - r, cy, col);
  tft.fillTriangle(cx, cy - k, cx, cy + k, cx + r, cy, col);
}

void drawLogoMark(int x, int y, int s) {
  int rad = (int)(s * 0.28f);
  tft.fillRoundRect(x, y, s, s, rad, COLOR_BODY_BG);
  int bw = max(2, (int)(s * 0.06f));
  for (int i = 0; i < bw; i++) tft.drawRoundRect(x + i, y + i, s - 2 * i, s - 2 * i, rad - i, COLOR_LIME);
  int er = max(2, (int)(s * 0.075f));
  tft.fillCircle(x + (int)(s * 0.34f), y + (int)(s * 0.42f), er, COLOR_LIME);
  tft.fillCircle(x + (int)(s * 0.66f), y + (int)(s * 0.42f), er, COLOR_LIME);
  drawQuadraticBezierThick(x + (int)(s * 0.34f), y + (int)(s * 0.63f),
                           x + (int)(s * 0.50f), y + (int)(s * 0.80f),
                           x + (int)(s * 0.66f), y + (int)(s * 0.63f),
                           COLOR_LIME, max(3, (int)(s * 0.07f)));
}

void drawBootLogo() {
  tft.fillScreen(ILI9341_BLACK);
  drawLogoMark((SCR_W - 110) / 2, 30, 110);
  drawCentered("MIRI", 158, 5, ILI9341_WHITE, ILI9341_BLACK);
  drawCentered("focus buddy  fw 3.2", 214, 1, COLOR_GRAY, ILI9341_BLACK);
}

void drawLinkDot() {
  uint16_t c = bleConnected ? COLOR_GREEN : (everConnected ? COLOR_RED : COLOR_GRAY);
  tft.fillCircle(SCR_W - 14, 12, 6, ILI9341_BLACK);
  if (bleConnected) {
    tft.fillCircle(SCR_W - 14, 12, 5, c);
  } else {
    tft.drawCircle(SCR_W - 14, 12, 5, c);
    tft.drawCircle(SCR_W - 14, 12, 4, c);
  }
}

// ---- looks ---------------------------------------------------------------------
bool strongNow(Emotion e) {
  uint32_t held = millis() - emotionSince;
  switch (e) {
    case EMO_PROUD:     return held >= GRIN_AFTER_MS;
    case EMO_CONCERNED: return held >= WORRY_AFTER_MS;
    case EMO_ALERT:     return held >= CRY_AFTER_MS;
    default:            return false;
  }
}

Look lookForEmotion(Emotion e, bool strong) {
  switch (e) {
    case EMO_PROUD:
      return strong ? mkLook(EYE_ARC, 0, false, true, false, true)
                    : mkLook(EYE_ARC, 0.085f);
    case EMO_FOCUSED:   return mkLook(EYE_DOT, 0.035f, false, false, false, false, false, false, true);
    case EMO_NEUTRAL:   return mkLook(EYE_DOT, 0.0f, false, false, false, false, false, false, true);
    case EMO_CONCERNED:
      return strong ? mkLook(EYE_DOT, -0.06f, false, false, false, false, true)
                    : mkLook(EYE_DOT, -0.045f);
    case EMO_ALERT:
      return strong ? mkLook(EYE_SAD, -0.07f, false, false, true, false, true)
                    : mkLook(EYE_WIDE, 0, true);
    case EMO_IDLE:
    default:            return mkLook(EYE_LINE, 0.012f, false, false, false, false, false, true);
  }
}

Look lookForReaction(int r) {
  switch (r) {
    case RX_STARTED:   return mkLook(EYE_DOT, 0.05f);
    case RX_COMPLETED: return mkLook(EYE_ARC, 0, false, true, false, true);
    case RX_ENDED:     return mkLook(EYE_SAD, -0.05f, false, false, true, false, true);
    case RX_BREAK:     return mkLook(EYE_ARC, 0.04f);
    case RX_RESUMED:   return mkLook(EYE_DOT, 0.05f);
    case RX_HELLO:     { Look L = mkLook(EYE_ARC, 0.07f, false, false, false, true); L.wave = true; return L; }
    case RX_PET:       return mkLook(EYE_ARC, 0.09f, false, true, false, true);
    case RX_WELCOME:   { Look L = mkLook(EYE_ARC, 0.07f); L.wave = true; return L; }
    case RX_YAWN:      { Look L = mkLook(EYE_LINE, 0, false, false, false, false, false, true); L.yawn = true; return L; }
    case RX_WAKE:      return mkLook(EYE_WIDE, 0.05f);
    case RX_LINK_LOST: { Look L = mkLook(EYE_ARC, 0.03f); L.wave = true; return L; }  // 3.1: bye-bye wave
    default:           return mkLook(EYE_WIDE, 0, true, false, false, false, true);
  }
}

uint16_t reactionEyeColor(int r) {
  switch (r) {
    case RX_STARTED:   return COLOR_GREEN;
    case RX_COMPLETED: return COLOR_YELLOW;
    case RX_ENDED:     return COLOR_TEAR;
    case RX_BREAK:     return COLOR_TEAL;
    case RX_RESUMED:   return COLOR_GREEN;
    case RX_HELLO:     return COLOR_SKY;
    case RX_WELCOME:   return COLOR_SKY;
    case RX_WAKE:      return COLOR_YELLOW;
    case RX_PET:       return COLOR_YELLOW;
    case RX_LINK_LOST: return COLOR_SKY;
    default:           return COLOR_GRAY;
  }
}

Look currentLook() {
  if (activeReaction >= 0) return lookForReaction(activeReaction);
  return lookForEmotion(currentEmotion, faceStrong);
}

uint16_t currentEyeColor() {
  if (activeReaction >= 0) return reactionEyeColor(activeReaction);
  return getEmotionColor(currentEmotion);
}

// ---- face parts ------------------------------------------------------------------
void drawTearStreaks() {
  float cx = SCR_W * 0.5f;
  for (int s = -1; s <= 1; s += 2) {
    int tx = (int)(cx + s * EYE_DX + s * EYE_R * 0.6f);
    tft.fillRect(tx - 2, (int)(EYE_Y + EYE_R + 2), 5, 52, COLOR_TEAR_DIM);
  }
}

void clearEyes() {
  float cx = SCR_W * 0.5f;
  for (int s = -1; s <= 1; s += 2) {
    int x = (int)(cx + s * EYE_DX - EYE_R_WIDE - 14);
    int y = (int)(EYE_Y - EYE_R_WIDE - 6);
    tft.fillRect(x, y, (int)((EYE_R_WIDE + 14) * 2), (int)((EYE_R_WIDE + 6) * 2), ILI9341_BLACK);
  }
}

void drawEyes(const Look& L, uint16_t col, bool open, int shift) {
  float cx = SCR_W * 0.5f;
  float r = (L.eye == EYE_WIDE) ? EYE_R_WIDE : EYE_R;
  clearEyes();
  if (L.tears) drawTearStreaks();
  for (int s = -1; s <= 1; s += 2) {
    int ex = (int)(cx + s * EYE_DX) + shift;
    int ey = (int)EYE_Y;
    if (!open || L.eye == EYE_LINE) {
      tft.fillRect(ex - (int)r, ey - STROKE_W / 2, (int)(r * 2), STROKE_W, col);
      continue;
    }
    switch (L.eye) {
      case EYE_ARC:
        for (float a = 3.4f; a <= 5.8f; a += 0.08f) {
          tft.fillCircle(ex + (int)(r * cosf(a)), ey + (int)(r * sinf(a)), STROKE_W / 2, col);
        }
        break;
      case EYE_SAD:
        // Heavy upper lid: a circle with its top third cut off.
        tft.fillCircle(ex, ey, (int)r, col);
        tft.fillRect(ex - (int)r - 1, ey - (int)r - 1, (int)(r * 2) + 2, (int)(r * 0.65f), ILI9341_BLACK);
        tft.fillCircle(ex - (int)(r * 0.35f), ey - (int)(r * 0.05f), (int)(r * 0.24f), ILI9341_WHITE);
        break;
      default:
        tft.fillCircle(ex, ey, (int)r, col);
        tft.fillCircle(ex - (int)(r * 0.35f), ey - (int)(r * 0.35f), (int)(r * 0.28f), ILI9341_WHITE);
        break;
    }
  }
}

void drawBrows(const Look& L, uint16_t col) {
  if (!L.brows) return;
  float cx = SCR_W * 0.5f;
  float r = (L.eye == EYE_WIDE) ? EYE_R_WIDE : EYE_R;
  for (int s = -1; s <= 1; s += 2) {
    float ex = cx + s * EYE_DX;
    // Inner end (toward the centre) higher than the outer end = worried.
    thickLine(ex + s * r * 1.2f, EYE_Y - r * 1.55f, ex - s * r * 1.0f, EYE_Y - r * 2.2f, STROKE_W, col);
  }
}

/* 3.0: yawning mouth, an upright O of radius r (8..30). */
void drawYawnMouth(int r, uint16_t col) {
  int cx = SCR_W / 2, my = (int)(MOUTH_Y + SCR_H * 0.02f);
  tft.fillRect(cx - 44, my - 40, 88, 80, ILI9341_BLACK);
  int rx = 14 + r / 3, ry = r;
  tft.fillRoundRect(cx - rx, my - ry, rx * 2, ry * 2, rx, col);
  if (rx > 6 && ry > 6) tft.fillRoundRect(cx - rx + 5, my - ry + 5, rx * 2 - 10, ry * 2 - 10, rx - 5, 0x0841);
}

/* 3.0: a small hand waving at the right of the face. */
int handPrevX = -1, handPrevY = -1;
/* 3.1: no drawn hand any more (the real arms wave instead, see waveArm).
   Hello / welcome / bye-bye get soft pink blush cheeks under the eyes,
   centred and symmetric. Name kept so the existing call sites still work. */
#define COLOR_BLUSH 0xFD5A   // #F9A8D4
void drawWaveHand(uint8_t phase, uint16_t col) {
  (void)phase; (void)col;
  int cx = SCR_W / 2;
  int y  = (int)(EYE_Y + EYE_R + 14);
  int dx = (int)(EYE_DX + EYE_R * 0.4f);
  tft.fillRoundRect(cx - dx - 17, y - 6, 34, 12, 6, COLOR_BLUSH);
  tft.fillRoundRect(cx + dx - 17, y - 6, 34, 12, 6, COLOR_BLUSH);
}

void drawMouth(const Look& L, uint16_t col) {
  float cx = SCR_W * 0.5f;
  if (L.yawn) { drawYawnMouth(10, col); return; }
  if (L.openMouth) {
    int mr = (int)(SCR_W * 0.045f);
    int my = (int)(MOUTH_Y + SCR_H * 0.02f);
    for (int i = 0; i < 3; i++) tft.drawCircle((int)cx, my, mr - i, col);
    return;
  }
  if (L.grin) {
    // Filled D-shaped grin: flat top, quadratic bottom.
    float half = MOUTH_HALF * 1.1f;
    int x0 = (int)(cx - half), x2 = (int)(cx + half);
    float y0 = MOUTH_Y - 4, yc = MOUTH_Y + SCR_H * 0.14f;
    for (int x = x0; x <= x2; x++) {
      float t = (float)(x - x0) / (float)(x2 - x0);
      float y = (1 - t) * (1 - t) * y0 + 2 * (1 - t) * t * yc + t * t * y0;
      tft.drawFastVLine(x, (int)y0, (int)(y - y0) + 1, col);
    }
    return;
  }
  float curve = L.mouth * SCR_H;
  drawQuadraticBezierThick((int)(cx - MOUTH_HALF), (int)MOUTH_Y, (int)cx,
                           (int)(MOUTH_Y + curve), (int)(cx + MOUTH_HALF),
                           (int)MOUTH_Y, col, STROKE_W);
}

void drawSparkles(uint8_t phase) {
  const int sx[3] = { 36, 286, 284 };
  const int sy[3] = { 30, 46, 206 };
  for (int i = 0; i < 3; i++) {
    tft.fillRect(sx[i] - 12, sy[i] - 12, 25, 25, ILI9341_BLACK);
    float v = 0.5f + 0.5f * sinf((phase + i * 3) * 0.63f);
    drawStar(sx[i], sy[i], 5 + (int)(6 * v), COLOR_YELLOW);
  }
}

void renderFace() {
  Look L = currentLook();
  uint16_t col = getEmotionColor(currentEmotion);
  uint16_t eyeCol = currentEyeColor();
  tft.fillScreen(ILI9341_BLACK);
  tearPrevY[0] = tearPrevY[1] = -1;
  zPrevX = zPrevY = -1;
  drawBrows(L, eyeCol);
  drawEyes(L, eyeCol, true, L.drift ? eyeShift : 0);
  drawMouth(L, activeReaction >= 0 ? eyeCol : col);
  if (L.sparkles) drawSparkles(animPhase);
  if (L.wave) drawWaveHand(animPhase, eyeCol);
  if (activeReaction >= 0) drawCentered(RX_CAPTION[activeReaction], 216, 2, eyeCol, ILI9341_BLACK);
  else drawCentered(STATE_LABEL[currentEmotion], 216, 2, col, ILI9341_BLACK);   // 3.2
  drawLinkDot();
}

/* Kept for the existing call sites (reactEmotion, touch reset). */
void drawFace(Emotion e) {
  (void)e;
  faceStrong = strongNow(currentEmotion);
  currentView = VIEW_FACE;
  viewSince = millis();
  renderFace();
}

void animateFace() {
  uint32_t now = millis();
  Look L = currentLook();

  if (L.drift && activeReaction < 0 && now >= nextLookAt) {
    // 3.1: eyes stay centred - the old -8 / +8 look-around read as the
    // face sliding to the left.
    static const int8_t shifts[4] = { 0, 0, 0, 0 };
    nextLookAt = now + LOOK_STEP_MS;
    lookStep = (lookStep + 1) % 4;
    eyeShift = shifts[lookStep];
    drawEyes(L, currentEyeColor(), true, eyeShift);
  }

  if (now < nextAnimAt) return;
  nextAnimAt = now + ANIM_STEP_MS;
  animPhase = (animPhase + 1) % 20;

  if (L.tears) {
    float cx = SCR_W * 0.5f;
    for (int k = 0; k < 2; k++) {
      int s = (k == 0) ? -1 : 1;
      int tx = (int)(cx + s * EYE_DX + s * EYE_R * 0.6f);
      int y0 = (int)(EYE_Y + EYE_R + 6);
      int y = y0 + ((animPhase * 3 + k * 25) % 50);
      if (tearPrevY[k] >= 0) {
        tft.fillCircle(tx, tearPrevY[k], 6, ILI9341_BLACK);
        tft.fillRect(tx - 2, tearPrevY[k] - 7, 5, 15, COLOR_TEAR_DIM);
      }
      tft.fillCircle(tx, y, 5, COLOR_TEAR);
      tearPrevY[k] = y;
    }
  }

  if (L.sparkles) drawSparkles(animPhase);

  // 3.0: yawn opens and closes; the hand waves.
  if (L.yawn) {
    int r = 8 + (int)(22 * sinf(animPhase * 3.14159f / 19.0f));
    drawYawnMouth(r, currentEyeColor());
  }
  if (L.wave) drawWaveHand(animPhase, currentEyeColor());

  if (L.sleepy) {
    if (zPrevX >= 0) tft.fillRect(zPrevX, zPrevY, 18, 24, ILI9341_BLACK);
    int p = animPhase;            // 0..19
    int zx = 262 + (p * 16) / 20;
    int zy = 44 - (p * 22) / 20;
    uint16_t zc = (p < 14) ? COLOR_GRAY : COLOR_DIM;
    tft.setTextSize(3);
    tft.setTextColor(zc);
    tft.setCursor(zx, zy);
    tft.print("z");
    zPrevX = zx; zPrevY = zy;
    drawLinkDot();
  }
}

void blinkFace() {
  Look L = currentLook();
  if (L.eye == EYE_ARC || L.eye == EYE_LINE) return;
  uint16_t c = currentEyeColor();
  int sh = L.drift ? eyeShift : 0;
  drawEyes(L, c, false, sh);
  waitInterruptible(120);
  if (!touchResetRequested && currentView == VIEW_FACE) drawEyes(L, c, true, sh);
}

// ---- timer view -------------------------------------------------------------------
int timerShownSecs() {
  uint32_t el = (millis() - tRxAt) / 1000;
  if (tMode == 2) return (int)min((uint32_t)65535, (uint32_t)tSecs + el);
  long s = (long)tSecs - (long)el;
  return s < 0 ? 0 : (int)s;
}

void timerLabel(char* out, size_t n, int secs) {
  switch (tMode) {
    case 1:  snprintf(out, n, "%s", secs > 0 ? "TIME LEFT" : "TIME!"); break;
    case 2:  snprintf(out, n, "%s", "STOPWATCH"); break;
    case 3:  snprintf(out, n, "FOCUS %u/%u", tRound, tRounds); break;
    case 4:  snprintf(out, n, "%s", "BREAK"); break;
    default: snprintf(out, n, "%s", "TIME!"); break;
  }
}

uint16_t timerAccent() {
  if (tMode == 4) return COLOR_TEAL;
  if (tMode == 5 || (tMode == 1 && timerShownSecs() == 0)) return COLOR_GREEN;
  return COLOR_LIME;
}

void drawPageDots() {
  int n = (tMode != 0) ? 3 : 2;
  int idx = (currentView == VIEW_FACE) ? 0 : (currentView == VIEW_TIMER ? 1 : n - 1);
  int x = SCR_W / 2 - (n - 1) * 8;
  for (int i = 0; i < n; i++) {
    tft.fillCircle(x + i * 16, SCR_H - 8, 3, i == idx ? COLOR_LIME : COLOR_DIM);
  }
}

void updateTimerView(bool force) {
  int secs = timerShownSecs();
  char label[16];
  timerLabel(label, sizeof(label), secs);
  uint16_t accent = timerAccent();

  if (force || strcmp(label, lastTimerLabel) != 0) {
    tft.fillRect(0, 20, SCR_W, 24, ILI9341_BLACK);
    drawCentered(label, 22, 3, accent, ILI9341_BLACK);
    strncpy(lastTimerLabel, label, sizeof(lastTimerLabel));
    lastSecShown = -1;
  }
  if (!force && secs == lastSecShown) return;

  char t[12];
  if (secs >= 3600) snprintf(t, sizeof(t), "%d:%02d:%02d", secs / 3600, (secs / 60) % 60, secs % 60);
  else snprintf(t, sizeof(t), "%02d:%02d", secs / 60, secs % 60);
  bool longFmt = secs >= 3600;
  bool wasLong = lastSecShown >= 3600;
  if (force || lastSecShown < 0 || longFmt != wasLong) tft.fillRect(0, 66, SCR_W, 64, ILI9341_BLACK);
  drawCentered(t, longFmt ? 78 : 70, longFmt ? 5 : 7,
               (tMode == 5 || (tMode == 1 && secs == 0)) ? COLOR_GREEN : ILI9341_WHITE,
               ILI9341_BLACK);

  // Progress bar
  float p = 0;
  if (tLen > 0) {
    if (tMode == 2) p = (float)(secs % tLen) / tLen;
    else p = 1.0f - (float)secs / tLen;
  }
  if (tMode == 5) p = 1.0f;
  p = constrain(p, 0.0f, 1.0f);
  const int bx = 30, by = 150, bw = SCR_W - 60, bh = 14;
  int fw = (int)(bw * p);
  tft.fillRoundRect(bx, by, bw, bh, 7, COLOR_DIM);
  if (fw > 6) tft.fillRoundRect(bx, by, fw, bh, 7, accent);

  lastSecShown = secs;
}

void renderTimer() {
  tft.fillScreen(ILI9341_BLACK);
  lastTimerLabel[0] = '\0';
  updateTimerView(true);
  drawCentered(STATE_LABEL[currentEmotion], 186, 2, getEmotionColor(currentEmotion), ILI9341_BLACK);
  drawLinkDot();
  drawPageDots();
}

// ---- status view --------------------------------------------------------------------
void renderStatus() {
  tft.fillScreen(ILI9341_BLACK);
  drawLogoMark(18, 14, 40);
  tft.setTextSize(3);
  tft.setTextColor(ILI9341_WHITE, ILI9341_BLACK);
  tft.setCursor(68, 23);
  tft.print("MIRI");
  drawCentered("NOW", 76, 2, COLOR_GRAY, ILI9341_BLACK);
  drawCentered(STATE_LABEL[currentEmotion], 98, 4, getEmotionColor(currentEmotion), ILI9341_BLACK);
  drawCentered(bleConnected ? "APP CONNECTED" : "APP OFFLINE", 150, 2,
               bleConnected ? COLOR_GREEN : (everConnected ? COLOR_RED : COLOR_GRAY),
               ILI9341_BLACK);
  char b[20];
  uint8_t bp = readBatteryPercent();
  if (bp > 100) snprintf(b, sizeof(b), "BATTERY --");   // 3.2: not measured
  else snprintf(b, sizeof(b), "BATTERY %u%%", bp);
  drawCentered(b, 176, 2, COLOR_GRAY, ILI9341_BLACK);
  drawLinkDot();
  drawPageDots();
}

// ---- views + reactions ------------------------------------------------------------------
void setView(ViewId v) {
  currentView = v;
  viewSince = millis();
  lastSecShown = -1;
  switch (v) {
    case VIEW_FACE:   faceStrong = strongNow(currentEmotion); renderFace(); break;
    case VIEW_TIMER:  renderTimer(); break;
    case VIEW_STATUS: renderStatus(); break;
  }
}

void latchRingForEmotion(Emotion e) {
  switch (e) {
    case EMO_PROUD:     ringLatch(0, 255, 80, RING_BRIGHT_IDLE); break;
    case EMO_FOCUSED:   ringLatch(0, 120, 255, RING_BRIGHT_IDLE); break;
    case EMO_NEUTRAL:   ringLatch(200, 200, 200, RING_BRIGHT_IDLE); break;
    case EMO_CONCERNED: ringLatch(255, 140, 0, RING_BRIGHT_IDLE); break;
    case EMO_ALERT:     break;   // serviceAlertFeedback() owns the ring in ALERT
    case EMO_IDLE:      ringLatch(30, 30, 60, 40); break;
  }
}

/* 3.1: a cute, real wave for hello / bye-bye. Touch interrupts it.
   Head tilts toward the waving arm, the right arm lifts and waves three
   times, the left arm gives a small happy lift, then everything centres. */
void waveArm() {
  moveServo(servoHead, SERVO_HEAD, HEAD_CENTER + 12, 160);   // cute tilt
  if (!touchResetRequested) moveServo(servoArmL, SERVO_ARM_L, 115, 140);
  if (!touchResetRequested) moveServo(servoArmR, SERVO_ARM_R, 30, 200);   // lift
  for (int i = 0; i < 3 && !touchResetRequested; i++) {
    moveServo(servoArmR, SERVO_ARM_R, 58, 150);                 // wave out
    if (touchResetRequested) break;
    moveServo(servoArmR, SERVO_ARM_R, 30, 150);                 // wave in
  }
  moveServo(servoArmR, SERVO_ARM_R, 90, 200);
  moveServo(servoArmL, SERVO_ARM_L, 90, 160);
  moveServo(servoHead, SERVO_HEAD, HEAD_CENTER, 180);
  releaseServos();
}

void startReaction(int r) {
  if (r < 0 || r > RX_PET) return;
  activeReaction = (int8_t)r;
  reactionUntil = millis() + ((r == RX_COMPLETED || r == RX_ENDED || r == RX_LINK_LOST) ? 4000UL
                           : (r == RX_YAWN) ? 2600UL : (r == RX_WAKE) ? 1500UL : 3000UL);
  currentView = VIEW_FACE;
  viewSince = millis();
  renderFace();
  Serial.printf("[REACT] %s\n", RX_CAPTION[r]);

  // Ring tint (never while ALERT owns the ring) and a short chirp.
  if (!alertModeActive) {
    switch (r) {
      case RX_STARTED:
      case RX_RESUMED:   ringFill(22, 163, 74, RING_BRIGHT_IDLE); break;
      case RX_COMPLETED: ringFill(250, 204, 21, RING_BRIGHT_IDLE); break;
      case RX_ENDED:     ringFill(96, 165, 250, RING_BRIGHT_IDLE); break;
      case RX_BREAK:     ringFill(45, 212, 191, RING_BRIGHT_IDLE); break;
      case RX_HELLO:
      case RX_WELCOME:   ringFill(56, 189, 248, RING_BRIGHT_IDLE); break;
      case RX_YAWN:      ringFill(30, 30, 60, 40); break;
      case RX_WAKE:      ringFill(250, 204, 21, RING_BRIGHT_IDLE); break;
      case RX_PET:       ringFill(250, 204, 21, RING_BRIGHT_IDLE); break;
      case RX_LINK_LOST: ringFill(56, 189, 248, 50); break;
      default:           ringFill(148, 163, 184, 40); break;
    }
  }
  if (alertModeActive) return;   // ALERT owns the buzzer until touched
  switch (r) {
    case RX_STARTED:   BABBLE(PH_LETSGO); break;
    case RX_COMPLETED: BABBLE(PH_NAILED);
                       if (!touchResetRequested) { nodHead(HEAD_NOD_DEG); releaseServos(); }
                       break;
    case RX_ENDED:     BABBLE(PH_STOPPED); break;
    case RX_BREAK:     BABBLE(PH_BREAK); break;
    case RX_RESUMED:   BABBLE(PH_RESUMED); break;
    case RX_HELLO:     BABBLE(PH_HELLO); if (!touchResetRequested) waveArm(); break;
    case RX_LINK_LOST: BABBLE(PH_BYE);   if (!touchResetRequested) waveArm(); break;
    case RX_PET:       BABBLE(PH_GIGGLE);
                       if (!touchResetRequested) { nodHead(HEAD_NOD_DEG / 2); releaseServos(); }
                       break;
    case RX_WELCOME:   BABBLE(PH_WELCOME); break;
    case RX_YAWN:      BABBLE(PH_YAWN); break;
    case RX_WAKE:      BABBLE(PH_WAKE); break;
  }
}

void endReactionIfDue() {
  if (activeReaction < 0) return;
  if ((int32_t)(millis() - reactionUntil) < 0) return;
  activeReaction = -1;
  if (!alertModeActive) latchRingForEmotion(currentEmotion);
  setView(VIEW_FACE);
}

void serviceScreen() {
  uint32_t now = millis();
  endReactionIfDue();

  bool faceLocked = (activeReaction >= 0) || alertModeActive;
  if (faceLocked) {
    if (currentView != VIEW_FACE) setView(VIEW_FACE);
  } else {
    uint32_t dur = (currentView == VIEW_FACE) ? VIEW_FACE_MS
                 : (currentView == VIEW_TIMER) ? VIEW_TIMER_MS : VIEW_STATUS_MS;
    if (now - viewSince >= dur) {
      if (currentView == VIEW_FACE)       setView(tMode != 0 ? VIEW_TIMER : VIEW_STATUS);
      else if (currentView == VIEW_TIMER) setView(VIEW_STATUS);
      else                                setView(VIEW_FACE);
      return;
    }
  }

  switch (currentView) {
    case VIEW_FACE: {
      if (activeReaction < 0) {
        bool s = strongNow(currentEmotion);
        if (s != faceStrong) {
          faceStrong = s;
          renderFace();
          // 3.0: the stronger face gets its own little sound.
          if (s) {
            if (currentEmotion == EMO_ALERT) BABBLE(PH_SOB);
            else if (currentEmotion == EMO_PROUD) BABBLE(PH_GRIN);
            else if (currentEmotion == EMO_CONCERNED) BABBLE(PH_WORRIED);
          }
        }
      }
      animateFace();
      static uint32_t nextBlink = 0;
      if (now > nextBlink) {
        nextBlink = now + random(3500, 7000);
        blinkFace();
      }
      break;
    }
    case VIEW_TIMER:
      updateTimerView(false);
      break;
    case VIEW_STATUS:
      break;
  }
}

/* Old blink helper, kept so nothing else breaks. */
void drawEyesBlink(Emotion e, bool closed) {
  (void)e;
  Look L = currentLook();
  drawEyes(L, currentEyeColor(), !closed, L.drift ? eyeShift : 0);
}

/* ============================================================ SOUND + MOTION */
void playEmotionSound(Emotion e) {
  switch (e) {
    // 3.0: babble phrases instead of plain beeps.
    case EMO_PROUD:     BABBLE(PH_PROUD); break;
    case EMO_FOCUSED:   BABBLE(PH_FOCUSED); break;
    case EMO_NEUTRAL:   BABBLE(PH_NEUTRAL); break;
    case EMO_CONCERNED: BABBLE(PH_CONCERNED); break;

    case EMO_ALERT:
      /* ALERT sound is persistent and serviced from loop(). */
      startAlertFeedback();
      break;

    case EMO_IDLE:
      break;
  }
}

/* Staggered gestures — Head horizontal pan (GPIO4) & Active Arm Servos
   (GPIO SERVO_ARM_L / SERVO_ARM_R, currently GPIO1 / GPIO2 per HW-007
   pin map above — verify against schematic, as GPIO1/GPIO3 are UART0
   TX/RX on some ESP32 variants). */
void gesture(Emotion e) {
  switch (e) {
    // ========================================================
    // PROUD
    // ========================================================
    case EMO_PROUD:
      Serial.println("[GESTURE] PROUD / DEEP WORK");
      // Head
      nodHead(HEAD_NOD_DEG, 500);
      if (touchResetRequested) break;
      // Left arm
      moveServo(servoArmL, SERVO_ARM_L, 150, 500);
      if (touchResetRequested) break;
      // Right arm
      moveServo(servoArmR, SERVO_ARM_R, 30, 500);
      if (touchResetRequested) break;
      // Return: HEAD -> LEFT -> RIGHT
      centerAllServosSequential(500);
      break;
    // ========================================================
    // FOCUSED / SHALLOW WORK
    // ========================================================
    case EMO_FOCUSED:
      Serial.println("[GESTURE] FOCUSED / SHALLOW WORK");
      // Everything centered, one servo at a time
      centerAllServosSequential(500);
      break;
    // ========================================================
    // NEUTRAL / FREE TIME
    // ========================================================
    case EMO_NEUTRAL:
      Serial.println("[GESTURE] FREE TIME (calm)");
      // 3.1: NEUTRAL is "Free time" in the app - movement only, no buzz.
      setVibration(0);
      // ------------------------------------------------------
      // 1. HEAD
      // 90 -> 100 -> 90
      // ------------------------------------------------------
      moveServo(
        servoHead,
        SERVO_HEAD,
        100,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }

      moveServo(
        servoHead,
        SERVO_HEAD,
        HEAD_CENTER,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }
      // ------------------------------------------------------
      // 2. LEFT ARM
      // 90 -> 110
      // ------------------------------------------------------
      moveServo(
        servoArmL,
        SERVO_ARM_L,
        110,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }

      // Return LEFT ARM
      moveServo(
        servoArmL,
        SERVO_ARM_L,
        90,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }
      // ------------------------------------------------------
      // 3. RIGHT ARM
      // 90 -> 70
      // ------------------------------------------------------
      moveServo(
        servoArmR,
        SERVO_ARM_R,
        70,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }

      // Return RIGHT ARM
      moveServo(
        servoArmR,
        SERVO_ARM_R,
        90,
        600
      );

      // Stop vibration after complete gesture
      setVibration(0);

      break;
    // ========================================================
    // CONCERNED / AT-RISK
    // ========================================================
    case EMO_CONCERNED:
      Serial.println("[GESTURE] AT-RISK");
      /*
         Stronger vibration for At-Risk.
      */
      setVibration(VIBE_DUTY_AT_RISK);
      // ------------------------------------------------------
      // 1. HEAD
      // 90 -> 70 -> 90
      // ------------------------------------------------------
      moveServo(
        servoHead,
        SERVO_HEAD,
        70,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }

      moveServo(
        servoHead,
        SERVO_HEAD,
        HEAD_CENTER,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }
      // ------------------------------------------------------
      // 2. LEFT ARM
      // 90 -> 125 -> 90
      // ------------------------------------------------------
      moveServo(
        servoArmL,
        SERVO_ARM_L,
        125,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }

      moveServo(
        servoArmL,
        SERVO_ARM_L,
        90,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }
      // ------------------------------------------------------
      // 3. RIGHT ARM
      // 90 -> 55 -> 90
      // ------------------------------------------------------
      moveServo(
        servoArmR,
        SERVO_ARM_R,
        55,
        600
      );

      if (touchResetRequested) {
        setVibration(0);
        break;
      }

      moveServo(
        servoArmR,
        SERVO_ARM_R,
        90,
        600
      );

      // Stop vibration after complete gesture
      setVibration(0);

      break;
    // ========================================================
    // ALERT / DISTRACTED
    // ========================================================
    case EMO_ALERT:
      Serial.println("[GESTURE] ALERT / DISTRACTED");
      /*
         Alert vibration is handled by startAlertFeedback()
         and serviceAlertFeedback().
      */
      nodHead(HEAD_NOD_DEG, 500);
      if (touchResetRequested) break;
      moveServo(
        servoArmL,
        SERVO_ARM_L,
        140,
        600
      );

      if (touchResetRequested) break;

      moveServo(
        servoArmR,
        SERVO_ARM_R,
        40,
        600
      );
      if (touchResetRequested) break;
      centerAllServosSequential(500);
      break;
    // ========================================================
    // IDLE
    // ========================================================
    case EMO_IDLE:
      Serial.println("[GESTURE] IDLE");
      centerAllServosSequential(500);
      break;
  }
  releaseServos();
}

void ledForEmotion(Emotion e) {
  switch (e) {
    case EMO_PROUD:     ringSpin(0, 255, 80, 2, 45);  ringLatch(0, 255, 80, RING_BRIGHT_IDLE);  break;
    case EMO_FOCUSED:   ringPulse(0, 120, 255, 1);    ringLatch(0, 120, 255, RING_BRIGHT_IDLE); break;
    case EMO_NEUTRAL:   ringLatch(200, 200, 200, RING_BRIGHT_IDLE);                             break;
    case EMO_CONCERNED: ringPulse(255, 140, 0, 1);    ringLatch(255, 140, 0, RING_BRIGHT_IDLE); break;
    case EMO_ALERT:     for (int i = 0; i < 3; i++) { ringFill(255,0,0,RING_BRIGHT_IDLE); if (!waitInterruptible(90)) break;
                                                      ringFill(0,0,0,0); if (!waitInterruptible(90)) break; }
                        ringLatch(255, 0, 0, RING_BRIGHT_IDLE);                                 break;
    case EMO_IDLE:      ringLatch(30, 30, 60, 40);                                              break;
  }
}

void reactEmotion(Emotion e)
{
    // Stop any previous persistent ALERT feedback before changing state.
    stopAlertFeedback();
    Emotion prev = currentEmotion;                      // 3.0: yawn / wake
    if (e != currentEmotion) emotionSince = millis();   // PILOT-HW: intensity clock
    currentEmotion = e;

    drawFace(e);

    if (e == EMO_ALERT) {
      // DISTRACTED is persistent: red flash + continuous vibration +
      // repeating alarm until TTP223 touch. Do not block here.
      startAlertFeedback();
      if (!hasQueuedEmotion()) gesture(e);   // 3.2: keep pace with the app
      return;
    }

    vibrateForEmotion(e);
    if (touchResetRequested) return;

    ledForEmotion(e);
    if (touchResetRequested) return;

    // 3.0: waking up from IDLE gets a wake-up hop instead of the usual sound.
    if (prev == EMO_IDLE && e != EMO_IDLE) startReaction(RX_WAKE);
    else playEmotionSound(e);
    if (touchResetRequested) return;

    // 3.2: a newer state is already waiting -> skip the 1.5-3.6 s arm
    // choreography so the Buddy shows every state in step with the app.
    // Face, ring, sound and vibration above have already played.
    if (hasQueuedEmotion()) return;

    gesture(e);
    if (touchResetRequested) return;

    ledForEmotion(e);

    // 3.0: falling asleep gets a yawn.
    if (e == EMO_IDLE && prev != EMO_IDLE && !touchResetRequested) startReaction(RX_YAWN);
}

/* ==================================================================== BLE */
#define SERVICE_UUID "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
#define CMD_UUID     "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
#define TEL_UUID     "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

class ServerCB : public BLEServerCallbacks {
  void onConnect(BLEServer*) override {
    bleConnected = true;  linkEvent = 1;  Serial.println("[BLE] connected");
  }
  void onDisconnect(BLEServer* s) override {
    bleConnected = false; linkEvent = 2;  Serial.println("[BLE] disconnected, re-advertising");
    s->startAdvertising();
  }
};

class CmdCB : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic* c) override {
    uint8_t* d = c->getData();
    size_t   n = c->getLength();
    if (n == 0) return;
    Serial.printf("[BLE] rx opcode 0x%02X len=%u\n", d[0], (unsigned)n);
    switch (d[0]) {
      case 0x00: enqueueEmotion(EMO_IDLE); break;
      case 0x01: if (n >= 2 && d[1] <= 5) enqueueEmotion(d[1]); break;
      case 0x02: if (n >= 3) { pendingServoId = d[1]; pendingServoDeg = d[2]; } break;
      // PILOT-HW final: the app's vibration command is [0x03, msHi, msLo].
      // Only a bare [0x03] is the legacy ALERT trigger.
      case 0x03: if (n >= 3) { pendingVibeMs = ((uint16_t)d[1] << 8) | d[2]; } else { pendingAlert = true; } break;
      case 0x04: if (n >= 4) { rawR = d[1]; rawG = d[2]; rawB = d[3]; pendingRaw = true; } break;
      // PILOT-HW: session clock [0x05, mode, round, rounds, secHi, secLo, lenHi, lenLo]
      case 0x05: if (n >= 8) { for (int i = 0; i < 7; i++) rxTimer[i] = d[i + 1]; pendingTimer = true; } break;
      // PILOT-HW: reaction [0x06, id]  (id = MiriReaction.index in the app)
      case 0x06: if (n >= 2) pendingReaction = d[1]; break;
      default:   Serial.println("[BLE] unknown opcode, ignored"); break;
    }
  }
};

uint8_t readBatteryPercent() {
#if BATT_ADC_PIN >= 0
  uint32_t acc = 0;
  for (int i = 0; i < 8; i++) { acc += analogReadMilliVolts(BATT_ADC_PIN); delay(2); }
  float packV = (acc / 8.0f) * BATT_DIV_RATIO / 1000.0f;
  float pct = (packV - 6.6f) / (8.4f - 6.6f) * 100.0f;
  return (uint8_t)constrain((int)pct, 0, 100);
#else
  return 255;   // 3.2: no sense line wired -> "unknown" (app shows nothing)
#endif
}

/* ================================================================== SETUP */
void setup() {
  Serial.begin(115200);
  delay(400);
  Serial.println("\n=== MIRI Buddy - HW-007 firmware rev 3.2 (defense: emotion queue, thesis state labels) ===");
  Serial.printf("Flash %u MB | PSRAM %u KB\n",
                ESP.getFlashChipSize() / (1024 * 1024), ESP.getPsramSize() / 1024);

  pinMode(TOUCH_PIN, INPUT);  // TTP223 drives its OUT pin HIGH when touched
  pinMode(TFT_LED, OUTPUT); digitalWrite(TFT_LED, HIGH);

  ledcSetup(VIBE_CH, VIBE_FREQ, VIBE_RES);
  ledcAttachPin(VIBE_PIN, VIBE_CH);
  ledcWrite(VIBE_CH, 0);

  ledcSetup(BUZZ_CH, 2000, 10);
  ledcAttachPin(BUZZ_PIN, BUZZ_CH);
  ledcWrite(BUZZ_CH, 0);

  ESP32PWM::allocateTimer(0);
  ESP32PWM::allocateTimer(1);

  fspi.begin(TFT_SCK, TFT_MISO, TFT_MOSI, TFT_CS);
  tft.begin();
  tft.setRotation(1);                          // LANDSCAPE: 320w x 240h
  tft.fillScreen(ILI9341_BLACK);
  drawBootLogo();                              // PILOT-HW: MIRI logo on boot

  ring.begin();
  ring.setBrightness(RING_BRIGHT_IDLE);
  ring.clear();
  ring.show();

#if BATT_ADC_PIN >= 0
  analogSetPinAttenuation(BATT_ADC_PIN, ADC_11db);
#endif

#if RUN_SELFTEST
  Serial.println("[TEST] 3 vibro");            
  delay(50);
  setVibration(VIBE_DUTY_ON);
  delay(300); 
  setVibration(0);
  Serial.println("[TEST] 5 buzzer 2 kHz");     
  buzz(2000, 250);
  Serial.println("[TEST] 7 ring");             
  ringLatch(255,255,255,RING_BRIGHT_MOTION);
  delay(400);                                  
  ringLatch(0,0,0,0);

  Serial.println("[TEST] 6 head servo gentle nod test: 90 -> 110 -> 90");
  servoTestOne(servoHead, SERVO_HEAD, "HEAD", HEAD_CENTER + HEAD_NOD_DEG);
  releaseServos();

  Serial.println("[TEST] 6a LEFT arm test: 90 -> 140 -> 90");
  servoTestOne(servoArmL, SERVO_ARM_L, "LEFT", 140);
  releaseServos();

  Serial.println("[TEST] 6b RIGHT arm test: 90 -> 40 -> 90");
  servoTestOne(servoArmR, SERVO_ARM_R, "RIGHT", 40);
  releaseServos();
  Serial.println("[TEST] done — hardware components initialized");
#endif

  BLEDevice::init("MIRI-Buddy");
  BLEServer* server = BLEDevice::createServer();
  server->setCallbacks(new ServerCB());

  BLEService* svc = server->createService(SERVICE_UUID);
  BLECharacteristic* cmdChar = svc->createCharacteristic(
      CMD_UUID, BLECharacteristic::PROPERTY_WRITE |
                BLECharacteristic::PROPERTY_WRITE_NR);
  cmdChar->setCallbacks(new CmdCB());

  telChar = svc->createCharacteristic(TEL_UUID, BLECharacteristic::PROPERTY_NOTIFY);
  telChar->addDescriptor(new BLE2902());
  svc->start();

  BLEAdvertising* adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);
  adv->setScanResponse(true);
  adv->setMinPreferred(0x06);
  BLEDevice::startAdvertising();

  Serial.println("[BLE] advertising as MIRI-Buddy");
  emotionSince = millis();
  reactEmotion(EMO_IDLE);
  touchResetRequested = false;
  touchAbortEnabled = true;
  startReaction(RX_HELLO);            // 3.1: "hel-lo!" + wave on power-up
  Serial.println("[TOUCH] active on GPIO 6; touch stops reaction and returns to FOCUSED (Shallow Work)");
}

/* =================================================================== LOOP */
void loop() {
  // Keep DISTRACTED feedback alive without blocking touch/BLE processing.
  serviceAlertFeedback();

  /* ---- pending BLE work, executed outside the radio callback ---- */
  {
    int e = dequeueEmotion();               // 3.2: one queued state per pass
    if (e >= 0) reactEmotion((Emotion)e);
  }

  if (pendingAlert) {
    pendingAlert = false;
    reactEmotion(EMO_ALERT);
  }

  if (pendingVibeMs) {
    uint16_t ms = pendingVibeMs; pendingVibeMs = 0;
    vibratePulse(ms > 2000 ? 2000 : ms, VIBE_DUTY_SHALLOW);
  }

  if (pendingServoId >= 0) {
    int id = pendingServoId; uint8_t deg = pendingServoDeg; pendingServoId = -1;
    if (id == 0) moveServo(servoHead, SERVO_HEAD, deg);
    else if (id == 1) moveServo(servoArmL, SERVO_ARM_L, deg);
    else if (id == 2) moveServo(servoArmR, SERVO_ARM_R, deg);
    releaseServos();
  }

  if (pendingRaw) {
    pendingRaw = false;
    ringLatch(rawR, rawG, rawB, RING_BRIGHT_IDLE);
  }

  /* ---- PILOT-HW: link events, session clock, reactions ---- */
  if (linkEvent) {
    uint8_t ev = linkEvent; linkEvent = 0;
    if (ev == 1) { everConnected = true; startReaction(RX_HELLO); }
    else {
      tMode = 0;                                  // a lost app cannot keep the clock honest
      // 3.1: no app = nobody to answer an ALERT. Stop the alarm and say bye.
      if (alertModeActive || currentEmotion == EMO_ALERT) {
        stopAlertFeedback();
        currentEmotion = EMO_IDLE;
        emotionSince = millis();
      }
      startReaction(RX_LINK_LOST);
    }
  }

  if (pendingTimer) {
    pendingTimer = false;
    tMode = rxTimer[0]; tRound = rxTimer[1]; tRounds = rxTimer[2];
    tSecs = ((uint16_t)rxTimer[3] << 8) | rxTimer[4];
    tLen  = ((uint16_t)rxTimer[5] << 8) | rxTimer[6];
    tRxAt = millis();
    Serial.printf("[TIMER] mode=%u secs=%u len=%u round=%u/%u\n", tMode, tSecs, tLen, tRound, tRounds);
    if (currentView == VIEW_TIMER) {
      if (tMode == 0) setView(VIEW_FACE); else renderTimer();
    }
  }

  if (pendingReaction >= 0) {
    int r = pendingReaction; pendingReaction = -1;
    startReaction(r);
  }

  /* ---- touch STOP / reset handler ----
     pollTouchStop() is also called during active reactions, so a touch is
     not lost while a servo/sound/LED/vibration sequence is running. */
  pollTouchStop();
  if (touchResetRequested) {
    Serial.println("[TOUCH] stopping current state");

    // Stop every warning actuator immediately.
    stopAlertFeedback();
    ledcWrite(BUZZ_CH, 0);
    setVibration(0);

    // Cancel queued state commands so the stopped reaction does not
    // immediately restart after the touch reset.
    clearEmotionQueue();               // 3.2: was pendingEmotion = 255
    pendingAlert = false;
    pendingServoId = -1;

    // Clear the request before centering so the centering movements can finish.
    // BLE remains active throughout this sequence.
    touchResetRequested = false;
    touchWaitingRelease = true;

    moveArmsSync(90, 90, 220);
    moveServo(servoHead, SERVO_HEAD, HEAD_CENTER, 220);
    releaseServos();

    // Touching DISTRACTED/ALERT calms Buddy and returns the display to
    // DEEP WORK / FOCUSED. This is only a local reset; it does NOT disable
    // BLE or stop the state receiver. The next BLE state command can be
    // processed normally and will replace FOCUSED.
    if (currentEmotion != EMO_FOCUSED) emotionSince = millis();
    currentEmotion = EMO_FOCUSED;
    activeReaction = -1;
    drawFace(currentEmotion);
    ringLatch(0, 120, 255, RING_BRIGHT_IDLE);
    BABBLE(PH_GIGGLE);                 // 3.1: MIRI giggles when petted
    lastTelemetry = 0;                 // 3.1: tell the app NOW (pet flag)

    touchHighSince = 0;
    Serial.println("[TOUCH] reset complete -> FOCUSED (Shallow Work); BLE state reading remains active");
  }

  /* ---- PILOT-HW: views, animation, blink ---- */
  serviceScreen();

  /* ---- telemetry ---- */
  if (bleConnected && telChar && millis() - lastTelemetry > TELEMETRY_MS) {
    lastTelemetry = millis();
    uint8_t payload[2] = { readBatteryPercent(), petEventFlag };
    petEventFlag = 0;
    telChar->setValue(payload, 2);
    telChar->notify();
  }

  delay(10);
}

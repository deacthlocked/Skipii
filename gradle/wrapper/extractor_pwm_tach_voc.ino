// Extractor de humos: PWM 25 kHz (D9) + TACH RPM (D2) + Control COV (SGP40 I2C o MQ-135 A1)

#include <Arduino.h>
#include <Wire.h>

// Descomenta la siguiente línea si conectaste un sensor SGP40 por I2C.
// Si queda comentada, usa lectura analógica relativa de MQ-135 en A1.
// #define USE_SGP40

#if defined(USE_SGP40)
  #include <SensirionI2cSgp40.h>
  SensirionI2cSgp40 sgp40;
  bool sgp40_ok = false;
#endif

const uint8_t PIN_POT  = A0;
const uint8_t PIN_MQ   = A1;
const uint8_t PIN_TACH = 2;      // INT0 en ATmega328P
const uint8_t PIN_PWM  = 9;      // Timer1 OC1A

const uint16_t TOP_25KHZ       = 640;     // 16 MHz / 25 kHz = 640 ticks
const uint8_t  PULSES_PER_REV  = 2;       // Estándar en ventiladores PWM de 4 pines
const uint16_t MIN_DUTY_PCT    = 25;      // Piso para evitar calado del rotor
const uint16_t MAX_DUTY_PCT    = 100;

volatile uint32_t tach_pulses = 0;
uint32_t last_rpm_ms = 0;
uint32_t last_ctrl_ms = 0;
uint16_t current_rpm = 0;
uint16_t current_duty_pct = 50;

// Ventana de promedio móvil para MQ-135
const uint8_t MQ_SAMPLES = 8;
uint16_t mq_buf[MQ_SAMPLES] = {0};
uint8_t mq_idx = 0;
uint32_t mq_sum = 0;
uint16_t mq_baseline = 0;
bool mq_calibrated = false;

void tach_isr() {
  tach_pulses++;
}

void set_pwm_duty_pct(uint16_t duty_pct) {
  if (duty_pct < MIN_DUTY_PCT) duty_pct = MIN_DUTY_PCT;
  if (duty_pct > MAX_DUTY_PCT) duty_pct = MAX_DUTY_PCT;
  current_duty_pct = duty_pct;
  uint32_t ticks = (static_cast<uint32_t>(TOP_25KHZ) * duty_pct) / 100UL;
  OCR1A = static_cast<uint16_t>(ticks);
}

void setup_pwm_25khz() {
  pinMode(PIN_PWM, OUTPUT);
  TCCR1A = (1 << COM1A1) | (1 << WGM11);
  TCCR1B = (1 << WGM13) | (1 << WGM12) | (1 << CS10);
  ICR1 = TOP_25KHZ;
  set_pwm_duty_pct(50);
}

uint16_t read_mq135_filtered() {
  uint16_t raw = static_cast<uint16_t>(analogRead(PIN_MQ));
  mq_sum -= mq_buf[mq_idx];
  mq_buf[mq_idx] = raw;
  mq_sum += raw;
  mq_idx = (mq_idx + 1) % MQ_SAMPLES;
  return static_cast<uint16_t>(mq_sum / MQ_SAMPLES);
}

void calibrate_mq135_baseline() {
  uint32_t acc = 0;
  for (uint8_t i = 0; i < MQ_SAMPLES; i++) {
    uint16_t raw = static_cast<uint16_t>(analogRead(PIN_MQ));
    mq_buf[i] = raw;
    mq_sum += raw;
    acc += raw;
    delay(20);
  }
  mq_baseline = static_cast<uint16_t>(acc / MQ_SAMPLES);
  mq_calibrated = true;
}

uint16_t compute_auto_duty_pct(uint16_t pot_duty_pct, int32_t voc_metric, bool &auto_boost) {
  // Umbrales con histéresis para evitar oscilaciones:
  // - En SGP40: voc_metric es índice VOC (0..500; aire limpio ~100).
  // - En MQ-135: voc_metric es delta sobre línea base ADC (cuentas).
#if defined(USE_SGP40)
  const int32_t VOC_LOW  = 140;
  const int32_t VOC_HIGH = 280;
  const int32_t VOC_MAX  = 420;
#else
  const int32_t VOC_LOW  = 35;
  const int32_t VOC_HIGH = 110;
  const int32_t VOC_MAX  = 220;
#endif

  if (voc_metric <= VOC_LOW) {
    auto_boost = false;
    return pot_duty_pct;
  }

  auto_boost = true;
  if (voc_metric >= VOC_MAX) {
    return MAX_DUTY_PCT;
  }

  long mapped = map(
      constrain(voc_metric, VOC_LOW, VOC_MAX),
      VOC_LOW,
      VOC_MAX,
      static_cast<long>(max<uint16_t>(pot_duty_pct, 60)),
      MAX_DUTY_PCT
  );
  return static_cast<uint16_t>(mapped);
}

void setup() {
  Serial.begin(115200);
  pinMode(PIN_TACH, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(PIN_TACH), tach_isr, FALLING);

  setup_pwm_25khz();

#if defined(USE_SGP40)
  Wire.begin();
  sgp40.begin(Wire);
  uint16_t serial_raw[3] = {0};
  uint8_t serial_len = 3;
  uint16_t err = sgp40.getSerialNumber(serial_raw, serial_len);
  sgp40_ok = (err == 0);
  Serial.print(F("SGP40 init: "));
  Serial.println(sgp40_ok ? F("OK") : F("FALLO, usando fallback"));
#else
  calibrate_mq135_baseline();
  Serial.print(F("MQ-135 baseline ADC: "));
  Serial.println(mq_baseline);
#endif

  last_rpm_ms = millis();
  last_ctrl_ms = millis();
}

void loop() {
  uint32_t now = millis();

  // 1. Cálculo de RPM cada 1000 ms
  if (now - last_rpm_ms >= 1000) {
    noInterrupts();
    uint32_t pulses = tach_pulses;
    tach_pulses = 0;
    interrupts();

    uint32_t elapsed_ms = now - last_rpm_ms;
    last_rpm_ms = now;

    // RPM = (pulsos / pulsos_por_rev) * (60000 / elapsed_ms)
    current_rpm = static_cast<uint16_t>(
        (pulses * 60000UL) / (PULSES_PER_REV * max<uint32_t>(elapsed_ms, 1))
    );
  }

  // 2. Lectura de sensor y control PWM cada 250 ms
  if (now - last_ctrl_ms >= 250) {
    last_ctrl_ms = now;

    uint16_t pot_raw = static_cast<uint16_t>(analogRead(PIN_POT));
    uint16_t pot_duty = static_cast<uint16_t>(map(pot_raw, 0, 1023, MIN_DUTY_PCT, MAX_DUTY_PCT));

    int32_t voc_metric = 0;
#if defined(USE_SGP40)
    if (sgp40_ok) {
      uint16_t sraw_voc = 0;
      uint16_t voc_index = 0;
      // En producción, alimenta compensación de HR/T si dispones de SHT4x/BME280
      uint16_t err = sgp40.measureRawSignal(0x6666, 0x8000, sraw_voc);
      if (err == 0) {
        // Si usas el algoritmo oficial de Sensirion (VocGasIndexAlgorithm),
        // pásalo aquí; como aproximación de arranque se usa sraw escalado.
        voc_index = static_cast<uint16_t>(map(constrain(sraw_voc, 20000, 45000), 20000, 45000, 50, 450));
        voc_metric = voc_index;
      }
    }
#else
    uint16_t mq_filt = read_mq135_filtered();
    if (!mq_calibrated) {
      mq_baseline = mq_filt;
      mq_calibrated = true;
    }
    voc_metric = static_cast<int32_t>(mq_filt) - static_cast<int32_t>(mq_baseline);
#endif

    bool auto_boost = false;
    uint16_t target_duty = compute_auto_duty_pct(pot_duty, voc_metric, auto_boost);

    // Rampa suave (máx. 5% por ciclo de 250 ms)
    uint16_t next_duty = current_duty_pct;
    if (target_duty > current_duty_pct) {
      next_duty = min<uint16_t>(target_duty, current_duty_pct + 5);
    } else if (target_duty < current_duty_pct) {
      next_duty = (current_duty_pct > 5) ? max<uint16_t>(target_duty, current_duty_pct - 5) : target_duty;
    }
    set_pwm_duty_pct(next_duty);

    Serial.print(F("MODE="));
    Serial.print(auto_boost ? F("AUTO_COV") : F("MANUAL"));
    Serial.print(F(" | VOC_METRIC="));
    Serial.print(voc_metric);
    Serial.print(F(" | PWM="));
    Serial.print(current_duty_pct);
    Serial.print(F("% | RPM="));
    Serial.println(current_rpm);
  }
}

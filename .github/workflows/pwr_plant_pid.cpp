#include <algorithm>
#include <cmath>
#include <iomanip>
#include <iostream>

struct ReactorParams {
    double dt_s = 0.1;                // Paso de tiempo en segundos
    double nominal_power_mw = 900.0;  // Potencia térmica nominal (MWt)
    double thermal_eff = 0.33;        // Eficiencia térmica aproximada (33%)
    double coolant_temp_in_c = 290.0; // Temperatura de entrada del refrigerante (°C)
    double heat_capacity_mj_k = 120.0;// Capacidad calorífica efectiva del núcleo (MJ/K)
    double base_cooling_mw_k = 4.2;   // Coeficiente base de transferencia de calor (MW/K)
    double reactivity_gain = 0.08;    // Ganancia de potencia por variación de barras
    double temp_feedback = 0.0015;    // Retroalimentación térmica negativa
};

struct ReactorState {
    double rod_pos = 0.50;    // 0.0 = totalmente fuera, 1.0 = totalmente insertada
    double power_mw = 450.0;  // Potencia térmica actual (MWt)
    double core_temp_c = 305.0;
};

struct PidController {
    double kp = 0.025;
    double ki = 0.008;
    double kd = 0.015;
    double out_min = 0.05;    // Límite inferior de posición de barras
    double out_max = 0.95;    // Límite superior de posición de barras
    double integral_min = -40.0;
    double integral_max = 40.0;

    double integral = 0.0;
    double prev_error = 0.0;
    bool first_run = true;

    void reset() {
        integral = 0.0;
        prev_error = 0.0;
        first_run = true;
    }

    // Si core_temp_c > setpoint: error > 0 -> se necesita insertar barras (rod_pos sube)
    // Si core_temp_c < setpoint: error < 0 -> se necesita extraer barras (rod_pos baja)
    double compute(double setpoint_c, double measured_c, double dt_s) {
        const double error = measured_c - setpoint_c;

        integral += error * dt_s;
        integral = std::clamp(integral, integral_min, integral_max);

        double derivative = 0.0;
        if (!first_run && dt_s > 0.0) {
            derivative = (error - prev_error) / dt_s;
        }
        prev_error = error;
        first_run = false;

        // Referencia base neutra de 0.50 + corrección PID
        const double raw_cmd = 0.50 + (kp * error) + (ki * integral) + (kd * derivative);
        return std::clamp(raw_cmd, out_min, out_max);
    }
};

// load_factor: 1.0 = extracción térmica nominal; >1.0 = mayor demanda/enfriamiento en lazo
void step_reactor(ReactorState& s, const ReactorParams& p, double target_rod_pos, double load_factor) {
    const double clamped_rod = std::clamp(target_rod_pos, 0.0, 1.0);
    const double max_rod_delta = 0.08 * p.dt_s;
    const double rod_diff = clamped_rod - s.rod_pos;
    if (std::abs(rod_diff) <= max_rod_delta) {
        s.rod_pos = clamped_rod;
    } else {
        s.rod_pos += (rod_diff > 0.0 ? max_rod_delta : -max_rod_delta);
    }

    const double rod_drive = (0.5 - s.rod_pos) * p.reactivity_gain;
    const double temp_excess = std::max(0.0, s.core_temp_c - p.coolant_temp_in_c);
    const double net_reactivity = rod_drive - (p.temp_feedback * temp_excess);

    s.power_mw += net_reactivity * s.power_mw * p.dt_s;
    s.power_mw = std::clamp(s.power_mw, 0.0, p.nominal_power_mw * 1.25);

    const double effective_cooling_mw_k = p.base_cooling_mw_k * load_factor;
    const double heat_removed_mw = effective_cooling_mw_k * (s.core_temp_c - p.coolant_temp_in_c);
    const double net_heat_mw = s.power_mw - heat_removed_mw;

    s.core_temp_c += (net_heat_mw * p.dt_s) / p.heat_capacity_mj_k;
    s.core_temp_c = std::max(s.core_temp_c, p.coolant_temp_in_c);
}

int main() {
    ReactorParams params;
    ReactorState state;
    PidController pid;

    const double setpoint_temp_c = 305.0;

    std::cout << std::fixed << std::setprecision(2);
    std::cout << "Tiempo(s) | Carga | Barras | Potencia_MWt | Electrica_MWe | Temp_Nucleo(C)\n";
    std::cout << "-----------------------------------------------------------------------------\n";

    const int total_steps = 200; // 20.0 segundos con dt = 0.1 s
    for (int step = 0; step <= total_steps; ++step) {
        const double t = step * params.dt_s;

        // Perfil de carga térmica:
        // 0.0s - 4.0s : carga nominal (1.00)
        // 4.0s - 12.0s: escalón de mayor extracción de calor / carga (1.25)
        // >= 12.0s     : reducción de carga (0.85)
        double load_factor = 1.00;
        if (t >= 4.0 && t < 12.0) {
            load_factor = 1.25;
        } else if (t >= 12.0) {
            load_factor = 0.85;
        }

        if (step % 10 == 0) {
            const double elec_mw = state.power_mw * params.thermal_eff;
            std::cout << std::setw(9) << t << " | "
                      << std::setw(5) << load_factor << " | "
                      << std::setw(6) << state.rod_pos << " | "
                      << std::setw(12) << state.power_mw << " | "
                      << std::setw(13) << elec_mw << " | "
                      << std::setw(14) << state.core_temp_c << '\n';
        }

        const double cmd_rod = pid.compute(setpoint_temp_c, state.core_temp_c, params.dt_s);
        step_reactor(state, params, cmd_rod, load_factor);
    }

    return 0;
}

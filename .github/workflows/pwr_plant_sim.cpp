#include <algorithm>
#include <iomanip>
#include <iostream>

struct ReactorParams {
    double dt_s = 0.1;               // Paso de tiempo en segundos
    double nominal_power_mw = 900.0; // Potencia térmica nominal (MWt)
    double thermal_eff = 0.33;       // Eficiencia térmica aproximada (33%)
    double coolant_temp_in_c = 290.0;// Temperatura de entrada del refrigerante (°C)
    double heat_capacity_mj_k = 120.0;// Capacidad calorífica efectiva del núcleo (MJ/K)
    double cooling_coeff_mw_k = 4.2; // Tasa de extracción de calor por flujo primario (MW/K)
    double reactivity_gain = 0.08;   // Ganancia de potencia por variación de barras
    double temp_feedback = 0.0015;   // Retroalimentación térmica negativa
};

struct ReactorState {
    double rod_pos = 0.50;   // 0.0 = totalmente fuera, 1.0 = totalmente insertada
    double power_mw = 450.0; // Potencia térmica actual (MWt)
    double core_temp_c = 305.0;
};

void step_reactor(ReactorState& s, const ReactorParams& p, double target_rod_pos) {
    // Limitar posición de barras entre 0.0 y 1.0
    const double clamped_rod = std::clamp(target_rod_pos, 0.0, 1.0);
    // Velocidad finita de movimiento de barras de control
    const double max_rod_delta = 0.05 * p.dt_s;
    const double rod_diff = clamped_rod - s.rod_pos;
    if (std::abs(rod_diff) <= max_rod_delta) {
        s.rod_pos = clamped_rod;
    } else {
        s.rod_pos += (rod_diff > 0.0 ? max_rod_delta : -max_rod_delta);
    }

    // Reactividad efectiva: insertar barras (rod_pos sube) reduce potencia;
    // temperatura alta también aporta retroalimentación negativa.
    const double rod_drive = (0.5 - s.rod_pos) * p.reactivity_gain;
    const double temp_excess = std::max(0.0, s.core_temp_c - p.coolant_temp_in_c);
    const double net_reactivity = rod_drive - (p.temp_feedback * temp_excess);

    // Actualización de potencia térmica (modelo simplificado de cinética puntual)
    s.power_mw += net_reactivity * s.power_mw * p.dt_s;
    s.power_mw = std::clamp(s.power_mw, 0.0, p.nominal_power_mw * 1.25);

    // Balance térmico del núcleo: entrada de calor - disipación al refrigerante
    const double heat_removed_mw = p.cooling_coeff_mw_k * (s.core_temp_c - p.coolant_temp_in_c);
    const double net_heat_mw = s.power_mw - heat_removed_mw;
    s.core_temp_c += (net_heat_mw * p.dt_s) / p.heat_capacity_mj_k;
    s.core_temp_c = std::max(s.core_temp_c, p.coolant_temp_in_c);
}

int main() {
    ReactorParams params;
    ReactorState state;

    std::cout << std::fixed << std::setprecision(2);
    std::cout << "Tiempo(s) | Barras | Potencia_MWt | Electrica_MWe | Temp_Nucleo(C)\n";
    std::cout << "---------------------------------------------------------------------\n";

    const int total_steps = 120; // 12.0 segundos con dt = 0.1 s
    for (int step = 0; step <= total_steps; ++step) {
        const double t = step * params.dt_s;

        // Escenario: extraer parcialmente las barras entre t = 2s y t = 5s,
        // luego insertarlas parcialmente para estabilizar.
        double target_rod = 0.50;
        if (t >= 2.0 && t < 5.0) {
            target_rod = 0.35;
        } else if (t >= 5.0) {
            target_rod = 0.48;
        }

        if (step % 10 == 0) {
            const double elec_mw = state.power_mw * params.thermal_eff;
            std::cout << std::setw(9) << t << " | "
                      << std::setw(6) << state.rod_pos << " | "
                      << std::setw(12) << state.power_mw << " | "
                      << std::setw(13) << elec_mw << " | "
                      << std::setw(14) << state.core_temp_c << '\n';
        }

        step_reactor(state, params, target_rod);
    }

    return 0;
}

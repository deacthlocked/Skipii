#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <iomanip>
#include <iostream>
#include <thread>

struct HumanGState {
    double current_g = 1.0;
    double mean_art_pressure = 100.0;
    double eye_level_pressure = 80.0;
    double vision_tunnel_pct = 100.0;
    double brain_oxygen_res = 100.0;
    bool agsm_active = false;
    bool anti_g_suit = true;
    bool g_loc = false;
};

class GForceSimulator {
public:
    void update(HumanGState& s, double target_g, double dt) {
        const double max_g_rate = 3.0 * dt;
        const double g_diff = target_g - s.current_g;
        s.current_g += std::clamp(g_diff, -max_g_rate, max_g_rate);

        const double g_head_drop = (s.current_g - 1.0) * 22.0;
        const double mitigation = (s.anti_g_suit ? 35.0 : 0.0) + (s.agsm_active ? 45.0 : 0.0);
        s.eye_level_pressure = s.mean_art_pressure - g_head_drop + mitigation;

        if (s.eye_level_pressure < 50.0) {
            const double vis_loss_rate = (50.0 - s.eye_level_pressure) * 2.5 * dt;
            s.vision_tunnel_pct = std::max(0.0, s.vision_tunnel_pct - vis_loss_rate);
        } else {
            s.vision_tunnel_pct = std::min(100.0, s.vision_tunnel_pct + 40.0 * dt);
        }

        if (s.eye_level_pressure < 20.0) {
            s.brain_oxygen_res -= 25.0 * dt;
        } else {
            s.brain_oxygen_res = std::min(100.0, s.brain_oxygen_res + 15.0 * dt);
        }

        if (s.brain_oxygen_res <= 0.0) {
            s.g_loc = true;
        } else if (s.brain_oxygen_res > 50.0) {
            s.g_loc = false;
        }
    }
};

class SystemGuard {
public:
    static void engage_safeguard(bool& triggered_once) {
        if (triggered_once) {
            return;
        }
        triggered_once = true;
        std::cout << "\n\033[1;31m[CONTROL SISTEMA] G-LOC detectado: aplicando salvaguarda de proceso...\033[0m\n";

        // Ejemplo seguro en Linux: bajar prioridad de un proceso de carga si existe
        // std::system("renice +10 -p $$ >/dev/null 2>&1 || true");
    }
};

void render_bar(const char* label, double pct, double max_val = 100.0) {
    const int width = 20;
    const double ratio = std::clamp(pct / max_val, 0.0, 1.0);
    const int filled = static_cast<int>(std::round(ratio * width));

    std::cout << std::setw(14) << std::left << label << " [";
    for (int i = 0; i < width; ++i) {
        std::cout << (i < filled ? '#' : '-');
    }
    std::cout << "] " << std::fixed << std::setprecision(1) << pct << "%\n";
}

int main() {
    GForceSimulator sim;
    HumanGState state;

    double target_g = 1.0;
    const double dt = 0.05; // 50 ms por ciclo
    bool safeguard_triggered = false;

    for (int frame = 0; frame <= 150; ++frame) {
        if (frame == 10) {
            target_g = 9.0;
            state.agsm_active = true;
        } else if (frame == 90) {
            state.agsm_active = false;
        } else if (frame == 120) {
            target_g = 1.0;
        }

        sim.update(state, target_g, dt);

        // Limpiar pantalla en terminal ANSI y redibujar panel
        std::cout << "\033[2J\033[H";
        std::cout << "=== MONITOR 9 G (LINUX EN ANDROID) ===\n";
        std::cout << "Ciclo: " << frame << "/150 | Gz actual: " << std::fixed << std::setprecision(2)
                  << state.current_g << " G (Objetivo: " << target_g << " G)\n";
        std::cout << "P. Ocular: " << std::setprecision(1) << state.eye_level_pressure << " mmHg"
                  << " | Traje Anti-G: " << (state.anti_g_suit ? "ON" : "OFF")
                  << " | AGSM: " << (state.agsm_active ? "ON" : "OFF") << "\n\n";

        render_bar("Vision util", state.vision_tunnel_pct, 100.0);
        render_bar("O2 cerebral", state.brain_oxygen_res, 100.0);

        std::cout << "\nEstado: ";
        if (state.g_loc) {
            std::cout << "\033[1;31mG-LOC ACTIVO\033[0m\n";
            SystemGuard::engage_safeguard(safeguard_triggered);
        } else if (state.vision_tunnel_pct < 60.0) {
            std::cout << "\033[1;33mTUNEL DE VISION / GREY-OUT\033[0m\n";
        } else {
            std::cout << "\033[1;32mESTABLE\033[0m\n";
        }

        std::this_thread::sleep_for(std::chrono::duration<double>(dt));
    }

    return 0;
}

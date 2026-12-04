#include "Vfsm_seq_detector.h"
#include "verilated.h"
#include "verilated_vcd_c.h"

#include <cstdint>
#include <iostream>
#include <vector>

namespace {

constexpr vluint64_t HALF_PERIOD_NS = 10; // 50 MHz -> periodo de 20 ns (10 ns por semi-ciclo)

// Modelo de referencia para secuencia "101" con solapamiento
class RefDetector101 {
public:
    void reset() {
        history_ = 0;
    }

    // Predice la salida combinacional Mealy dado el bit actual
    uint8_t predict(uint8_t bit_val) const {
        const uint8_t b = bit_val ? 1U : 0U;
        // Ultimos dos bits antes del actual: (history_ & 0x3) == 0b10 (2) y bit actual == 1
        const bool match = (((history_ & 0x3U) == 0x2U) && (b == 1U));
        return match ? 1U : 0U;
    }

    // Avanza el historial tras evaluar el ciclo
    void step(uint8_t bit_val) {
        const uint8_t b = bit_val ? 1U : 0U;
        history_ = static_cast<uint8_t>(((history_ << 1U) | b) & 0x7U);
    }

private:
    uint8_t history_ = 0;
};

struct SimContext {
    Vfsm_seq_detector dut;
    VerilatedVcdC* tfp = nullptr;
    vluint64_t time_ns = 0;
    int errors = 0;
    int total_checks = 0;

    explicit SimContext(bool trace_enabled) {
        dut.clk = 0;
        dut.rst_n = 0;
        dut.in_bit = 0;
        dut.eval();

        if (trace_enabled) {
            Verilated::traceEverOn(true);
            tfp = new VerilatedVcdC;
            dut.trace(tfp, 99);
            tfp->open("fsm_verilator.vcd");
        }
    }

    ~SimContext() {
        if (tfp != nullptr) {
            tfp->close();
            delete tfp;
        }
        dut.final();
    }

    void step_half_cycle() {
        dut.clk = dut.clk ? 0 : 1;
        dut.eval();
        if (tfp != nullptr) {
            tfp->dump(time_ns);
        }
        time_ns += HALF_PERIOD_NS;
    }

    void tick_cycle() {
        step_half_cycle(); // Flanco de subida (posedge clk)
        step_half_cycle(); // Flanco de bajada (negedge clk)
    }

    void send_and_check_bit(std::size_t step_idx, uint8_t bit_val, RefDetector101& ref) {
        dut.in_bit = bit_val ? 1 : 0;
        dut.eval();

        const uint8_t expected = (dut.rst_n == 0) ? 0U : ref.predict(dut.in_bit);
        const uint8_t actual   = static_cast<uint8_t>(dut.seq_found ? 1U : 0U);
        ++total_checks;

        const bool ok = (actual == expected);
        if (!ok) {
            ++errors;
            std::cerr << "[ERROR @" << time_ns << " ns | paso " << step_idx << "] "
                      << "rst_n=" << static_cast<int>(dut.rst_n)
                      << " in_bit=" << static_cast<int>(dut.in_bit)
                      << " esperado seq_found=" << static_cast<int>(expected)
                      << " obtenido=" << static_cast<int>(actual) << '\n';
        } else {
            std::cout << "[OK    @" << time_ns << " ns | paso " << step_idx << "] "
                      << "in_bit=" << static_cast<int>(dut.in_bit)
                      << " seq_found=" << static_cast<int>(actual)
                      << (actual ? "  <-- MATCH '101'" : "") << '\n';
        }

        tick_cycle();

        if (dut.rst_n == 0) {
            ref.reset();
        } else {
            ref.step(bit_val);
        }
    }
};

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    SimContext sim(/*trace_enabled=*/true);
    RefDetector101 ref;

    // 1. Mantener reset activo durante 2 ciclos completos (40 ns)
    for (int i = 0; i < 2; ++i) {
        sim.dut.rst_n = 0;
        sim.tick_cycle();
    }
    ref.reset();

    // 2. Liberar reset
    sim.dut.rst_n = 1;
    sim.dut.eval();
    std::cout << "[" << sim.time_ns << " ns] --- Reset liberado ---\n";

    // 3. Secuencia de prueba:
    // Paso 0: 1 -> seq_found=0
    // Paso 1: 0 -> seq_found=0
    // Paso 2: 1 -> seq_found=1 (primer match)
    // Paso 3: 0 -> seq_found=0
    // Paso 4: 1 -> seq_found=1 (match solapado)
    // Paso 5: 0 -> seq_found=0
    // Paso 6: 0 -> seq_found=0
    // Paso 7: 1 -> seq_found=0
    const std::vector<uint8_t> bits = {1, 0, 1, 0, 1, 0, 0, 1};
    for (std::size_t i = 0; i < bits.size(); ++i) {
        sim.send_and_check_bit(i, bits[i], ref);
    }

    // 4. Ciclos adicionales de drenaje
    for (std::size_t d = 0; d < 2; ++d) {
        sim.send_and_check_bit(bits.size() + d, 0, ref);
    }

    std::cout << "[" << sim.time_ns << " ns] --- Resumen: "
              << (sim.total_checks - sim.errors) << "/" << sim.total_checks
              << " comprobaciones correctas, " << sim.errors << " errores ---\n";

    return (sim.errors == 0) ? 0 : 1;
}

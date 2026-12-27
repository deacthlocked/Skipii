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
cat << 'EOF' > "${HOME}/softplc.cpp"
#include <chrono>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

namespace fs = std::filesystem;

struct Inputs {
    int i0_start = 0;
    int i1_stop = 0;
    int i2_estop = 0;
    int i3_sensor = 0;
    int i4_reset = 0;
    double rf_dbm = -120.0;
};

struct State {
    long long cycle = 0;
    int m0_seal = 0;
    int q0_motor = 0;
    int q1_alarm = 0;
    int q2_fault = 0;
    int fault_latch = 0;
    int rf_ok = 0;
    long long ton_acc_ms = 0;
    int ton_dn = 0;
    long long ctu_cv = 0;
    int ctu_dn = 0;
    int prev_sensor = 0;
};

static std::string trim(const std::string& s) {
    const auto b = s.find_first_not_of(" \t\r\n");
    if (b == std::string::npos) return "";
    const auto e = s.find_last_not_of(" \t\r\n");
    return s.substr(b, e - b + 1);
}

static std::map<std::string, std::string> load_kv_file(const fs::path& p) {
    std::map<std::string, std::string> kv;
    std::ifstream in(p);
    std::string line;
    while (std::getline(in, line)) {
        auto eq = line.find('=');
        if (eq == std::string::npos) continue;
        kv[trim(line.substr(0, eq))] = trim(line.substr(eq + 1));
    }
    return kv;
}

static void write_atomic(const fs::path& dir, const fs::path& target, const std::string& content) {
    std::string tmpl = (dir / ".cpp_tmp.XXXXXX").string();
    std::vector<char> buf(tmpl.begin(), tmpl.end());
    buf.push_back('\0');
    int fd = ::mkstemp(buf.data());
    if (fd < 0) {
        throw std::runtime_error("mkstemp failed for " + target.string());
    }
    size_t total = 0;
    while (total < content.size()) {
        ssize_t n = ::write(fd, content.data() + total, content.size() - total);
        if (n <= 0) {
            ::close(fd);
            ::unlink(buf.data());
            throw std::runtime_error("write failed for " + target.string());
        }
        total += static_cast<size_t>(n);
    }
    ::close(fd);
    fs::rename(buf.data(), target);
}

static void reset_state(const fs::path& dir, const fs::path& inputs_file, const fs::path& state_file) {
    write_atomic(dir, inputs_file,
        "I0_START=0\nI1_STOP=0\nI2_ESTOP=0\nI3_SENSOR=0\nI4_RESET=0\nRF_DBM=-120.0\n");
    write_atomic(dir, state_file,
        "CYCLE=0\nM0_SEAL=0\nQ0_MOTOR=0\nQ1_ALARM=0\nQ2_FAULT=0\nFAULT_LATCH=0\nRF_OK=0\n"
        "TON_ACC_MS=0\nTON_DN=0\nCTU_CV=0\nCTU_DN=0\nPREV_SENSOR=0\n");
    std::cout << "Estado SoftPLC reiniciado en " << dir << "\n";
}

static std::string utc_timestamp() {
    using clock = std::chrono::system_clock;
    const auto now = clock::now();
    const std::time_t tt = clock::to_time_t(now);
    std::tm tm{};
    gmtime_r(&tt, &tm);
    char buf[32];
    std::strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tm);
    return buf;
}

static int parse_bit(const std::map<std::string, std::string>& m, const std::string& k) {
    auto it = m.find(k);
    return (it != m.end() && it->second == "1") ? 1 : 0;
}

static long long parse_ll(const std::map<std::string, std::string>& m, const std::string& k, long long def = 0) {
    auto it = m.find(k);
    if (it == m.end()) return def;
    try { return std::stoll(it->second); } catch (...) { return def; }
}

static double parse_double(const std::map<std::string, std::string>& m, const std::string& k, double def = -120.0) {
    auto it = m.find(k);
    if (it == m.end()) return def;
    try { return std::stod(it->second); } catch (...) { return def; }
}

int main(int argc, char** argv) {
    const char* tmp_env = std::getenv("TMPDIR");
    fs::path tmp_dir = (tmp_env && *tmp_env) ? fs::path(tmp_env) : fs::path("/tmp");
    fs::path state_dir = tmp_dir / "softplc_state";
    fs::create_directories(state_dir);

    fs::path inputs_file = state_dir / "inputs.env";
    fs::path state_file  = state_dir / "state.env";
    fs::path log_file    = tmp_dir / "softplc_scan.log";

    long long scan_ms = 200;
    long long max_cycles = 0;
    double dbm_enter = -75.0; // Enter RF_OK band
    double dbm_exit  = -82.0; // Exit RF_OK band (hysteresis margin)
    bool once = false;

    if (const char* v = std::getenv("SCAN_MS")) scan_ms = std::stoll(v);
    if (const char* v = std::getenv("MAX_CYCLES")) max_cycles = std::stoll(v);
    if (const char* v = std::getenv("DBM_ENTER")) dbm_enter = std::stod(v);
    if (const char* v = std::getenv("DBM_EXIT")) dbm_exit = std::stod(v);

    if (!fs::exists(inputs_file) || !fs::exists(state_file)) {
        reset_state(state_dir, inputs_file, state_file);
    }

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--once") {
            once = true;
        } else if (arg == "--reset") {
            reset_state(state_dir, inputs_file, state_file);
            return 0;
        } else if (arg == "--scan-ms" && i + 1 < argc) {
            scan_ms = std::stoll(argv[++i]);
        } else if (arg == "--cycles" && i + 1 < argc) {
            max_cycles = std::stoll(argv[++i]);
        } else if (arg == "--dbm-enter" && i + 1 < argc) {
            dbm_enter = std::stod(argv[++i]);
        } else if (arg == "--dbm-exit" && i + 1 < argc) {
            dbm_exit = std::stod(argv[++i]);
        } else if (arg == "--set" && i + 1 < argc) {
            std::string kv = argv[++i];
            auto eq = kv.find('=');
            if (eq == std::string::npos) {
                std::cerr << "Formato inválido en --set: " << kv << "\n";
                return 2;
            }
            std::string key = kv.substr(0, eq);
            std::string val = kv.substr(eq + 1);
            if (key != "I0_START" && key != "I1_STOP" && key != "I2_ESTOP" &&
                key != "I3_SENSOR" && key != "I4_RESET" && key != "RF_DBM") {
                std::cerr << "Clave no soportada: " << key << "\n";
                return 2;
            }
            auto cur = load_kv_file(inputs_file);
            cur[key] = val;
            std::ostringstream out;
            for (const auto& [k, v] : cur) out << k << "=" << v << "\n";
            write_atomic(state_dir, inputs_file, out.str());
        } else {
            std::cerr << "Uso: softplc [--once] [--scan-ms N] [--cycles N] "
                         "[--dbm-enter X] [--dbm-exit Y] [--set K=V] [--reset]\n";
            return 2;
        }
    }

    if (scan_ms <= 0 || max_cycles < 0 || dbm_enter < dbm_exit) {
        std::cerr << "Parámetros fuera de rango (requiere SCAN_MS>0, MAX_CYCLES>=0, DBM_ENTER>=DBM_EXIT).\n";
        return 2;
    }

    const long long ton_pt_ms = 1000;
    const long long ctu_pv = 5;
    long long count = 0;

    while (true) {
        auto in_map = load_kv_file(inputs_file);
        auto st_map = load_kv_file(state_file);

        Inputs in{
            parse_bit(in_map, "I0_START"),
            parse_bit(in_map, "I1_STOP"),
            parse_bit(in_map, "I2_ESTOP"),
            parse_bit(in_map, "I3_SENSOR"),
            parse_bit(in_map, "I4_RESET"),
            parse_double(in_map, "RF_DBM", -120.0)
        };

        State st{
            parse_ll(st_map, "CYCLE"),
            parse_bit(st_map, "M0_SEAL"),
            parse_bit(st_map, "Q0_MOTOR"),
            parse_bit(st_map, "Q1_ALARM"),
            parse_bit(st_map, "Q2_FAULT"),
            parse_bit(st_map, "FAULT_LATCH"),
            parse_bit(st_map, "RF_OK"),
            parse_ll(st_map, "TON_ACC_MS"),
            parse_bit(st_map, "TON_DN"),
            parse_ll(st_map, "CTU_CV"),
            parse_bit(st_map, "CTU_DN"),
            parse_bit(st_map, "PREV_SENSOR")
        };

        st.cycle += 1;

        // 1. Schmitt trigger / hysteresis band for RF_DBM
        if (st.rf_ok == 0 && in.rf_dbm >= dbm_enter) {
            st.rf_ok = 1;
        } else if (st.rf_ok == 1 && in.rf_dbm < dbm_exit) {
            st.rf_ok = 0;
        }

        // 2. Seal-in control with E-stop, STOP, and latched fault interlock
        if (in.i2_estop == 1 || in.i1_stop == 1 || st.fault_latch == 1) {
            st.m0_seal = 0;
        } else if (in.i0_start == 1 && st.rf_ok == 1) {
            st.m0_seal = 1;
        }
        st.q0_motor = st.m0_seal;

        // 3. TON timer (motor running without I3_SENSOR)
        if (st.q0_motor == 1 && in.i3_sensor == 0) {
            st.ton_acc_ms += scan_ms;
            if (st.ton_acc_ms >= ton_pt_ms) {
                st.ton_acc_ms = ton_pt_ms;
                st.ton_dn = 1;
            }
        } else {
            st.ton_acc_ms = 0;
            st.ton_dn = 0;
        }
        st.q1_alarm = st.ton_dn;

        // 4. Rising-edge CTU counter on I3_SENSOR
        if (in.i3_sensor == 1 && st.prev_sensor == 0) {
            st.ctu_cv += 1;
        }
        st.ctu_dn = (st.ctu_cv >= ctu_pv) ? 1 : 0;
        st.prev_sensor = in.i3_sensor;

        // 5. Latched fault (set on E-stop or TON alarm; clear only with I4_RESET when E-stop is clear)
        if (in.i2_estop == 1 || st.ton_dn == 1) {
            st.fault_latch = 1;
        } else if (in.i4_reset == 1) {
            st.fault_latch = 0;
            st.ctu_cv = 0;
            st.ctu_dn = 0;
        }
        st.q2_fault = st.fault_latch;

        std::ostringstream st_out;
        st_out << "CYCLE=" << st.cycle << "\n"
               << "M0_SEAL=" << st.m0_seal << "\n"
               << "Q0_MOTOR=" << st.q0_motor << "\n"
               << "Q1_ALARM=" << st.q1_alarm << "\n"
               << "Q2_FAULT=" << st.q2_fault << "\n"
               << "FAULT_LATCH=" << st.fault_latch << "\n"
               << "RF_OK=" << st.rf_ok << "\n"
               << "TON_ACC_MS=" << st.ton_acc_ms << "\n"
               << "TON_DN=" << st.ton_dn << "\n"
               << "CTU_CV=" << st.ctu_cv << "\n"
               << "CTU_DN=" << st.ctu_dn << "\n"
               << "PREV_SENSOR=" << st.prev_sensor << "\n";
        write_atomic(state_dir, state_file, st_out.str());

        std::ostringstream line;
        line << utc_timestamp()
             << " scan=" << st.cycle
             << " I=[" << in.i0_start << "," << in.i1_stop << "," << in.i2_estop << ","
             << in.i3_sensor << ",R:" << in.i4_reset << "]"
             << " RF=" << in.rf_dbm << "dBm(enter=" << dbm_enter << ",exit=" << dbm_exit
             << ",ok=" << st.rf_ok << ")"
             << " Q=[M:" << st.q0_motor << ",A:" << st.q1_alarm << ",F:" << st.q2_fault << "]"
             << " TON=" << st.ton_acc_ms << "/" << ton_pt_ms << "ms(DN=" << st.ton_dn << ")"
             << " CTU=" << st.ctu_cv << "/" << ctu_pv << "(DN=" << st.ctu_dn << ")\n";

        const std::string log_line = line.str();
        std::cout << log_line << std::flush;
        std::ofstream log_out(log_file, std::ios::app);
        log_out << log_line;

        count += 1;
        if (once || (max_cycles > 0 && count >= max_cycles)) break;
        std::this_thread::sleep_for(std::chrono::milliseconds(scan_ms));
    }
    return 0;
}
EOF
g++ -std=c++20 -O2 -Wall -Wextra "${HOME}/softplc.cpp" -o "${HOME}/softplc"

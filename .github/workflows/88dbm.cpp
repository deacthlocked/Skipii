#include <cmath>
#include <iomanip>
#include <iostream>

constexpr double db_to_power_ratio(double db) {
    return std::pow(10.0, db / 10.0);
}

constexpr double db_to_amplitude_ratio(double db) {
    return std::pow(10.0, db / 20.0);
}

constexpr double dbm_to_watts(double dbm) {
    return std::pow(10.0, (dbm - 30.0) / 10.0);
}

int main() {
    constexpr double db = 88.0;

    std::cout << std::setprecision(8);
    std::cout << "Power ratio:     " << db_to_power_ratio(db) << '\n';
    std::cout << "Amplitude ratio: " << db_to_amplitude_ratio(db) << '\n';
    std::cout << "88 dBm (watts):  " << dbm_to_watts(db) << '\n';
    return 0;
}
{ cat << 'EOF' > "${HOME}/softplc.cpp"
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <string>
#include <thread>
#include <unistd.h>

namespace fs = std::filesystem;

struct Inputs {
    int i0_start = 0;
    int i1_stop = 0;
    int i2_estop = 0;
    int i3_sensor = 0;
    double rf_dbm = -120.0;
};

struct State {
    long long cycle = 0;
    int m0_seal = 0;
    int q0_motor = 0;
    int q1_alarm = 0;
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
        "I0_START=0\nI1_STOP=0\nI2_ESTOP=0\nI3_SENSOR=0\nRF_DBM=-120.0\n");
    write_atomic(dir, state_file,
        "CYCLE=0\nM0_SEAL=0\nQ0_MOTOR=0\nQ1_ALARM=0\nTON_ACC_MS=0\nTON_DN=0\nCTU_CV=0\nCTU_DN=0\nPREV_SENSOR=0\n");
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
    double dbm_min = -120.0; // Optional RF floor (dBm)
    bool once = false;

    if (const char* v = std::getenv("SCAN_MS")) scan_ms = std::stoll(v);
    if (const char* v = std::getenv("MAX_CYCLES")) max_cycles = std::stoll(v);
    if (const char* v = std::getenv("DBM_MIN")) dbm_min = std::stod(v);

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
        } else if (arg == "--dbm-min" && i + 1 < argc) {
            dbm_min = std::stod(argv[++i]);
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
                key != "I3_SENSOR" && key != "RF_DBM") {
                std::cerr << "Clave no soportada: " << key << "\n";
                return 2;
            }
            auto cur = load_kv_file(inputs_file);
            cur[key] = val;
            std::ostringstream out;
            for (const auto& [k, v] : cur) out << k << "=" << v << "\n";
            write_atomic(state_dir, inputs_file, out.str());
        } else {
            std::cerr << "Uso: softplc [--once] [--scan-ms N] [--cycles N] [--dbm-min X] [--set K=V] [--reset]\n";
            return 2;
        }
    }

    if (scan_ms <= 0 || max_cycles < 0) {
        std::cerr << "Parámetros fuera de rango.\n";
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
            parse_double(in_map, "RF_DBM", -120.0)
        };

        State st{
            parse_ll(st_map, "CYCLE"),
            parse_bit(st_map, "M0_SEAL"),
            parse_bit(st_map, "Q0_MOTOR"),
            parse_bit(st_map, "Q1_ALARM"),
            parse_ll(st_map, "TON_ACC_MS"),
            parse_bit(st_map, "TON_DN"),
            parse_ll(st_map, "CTU_CV"),
            parse_bit(st_map, "CTU_DN"),
            parse_bit(st_map, "PREV_SENSOR")
        };

        st.cycle += 1;
        const int rf_ok = (in.rf_dbm >= dbm_min) ? 1 : 0;

        if (in.i2_estop == 1 || in.i1_stop == 1) {
            st.m0_seal = 0;
        } else if (in.i0_start == 1 && rf_ok == 1) {
            st.m0_seal = 1;
        }
        st.q0_motor = st.m0_seal;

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

        if (in.i3_sensor == 1 && st.prev_sensor == 0) {
            st.ctu_cv += 1;
        }
        st.ctu_dn = (st.ctu_cv >= ctu_pv) ? 1 : 0;
        st.prev_sensor = in.i3_sensor;

        std::ostringstream st_out;
        st_out << "CYCLE=" << st.cycle << "\n"
               << "M0_SEAL=" << st.m0_seal << "\n"
               << "Q0_MOTOR=" << st.q0_motor << "\n"
               << "Q1_ALARM=" << st.q1_alarm << "\n"
               << "TON_ACC_MS=" << st.ton_acc_ms << "\n"
               << "TON_DN=" << st.ton_dn << "\n"
               << "CTU_CV=" << st.ctu_cv << "\n"
               << "CTU_DN=" << st.ctu_dn << "\n"
               << "PREV_SENSOR=" << st.prev_sensor << "\n";
        write_atomic(state_dir, state_file, st_out.str());

        std::ostringstream line;
        line << utc_timestamp()
             << " scan=" << st.cycle
             << " I=[" << in.i0_start << "," << in.i1_stop << "," << in.i2_estop << "," << in.i3_sensor << "]"
             << " RF=" << in.rf_dbm << "dBm(min=" << dbm_min << ",ok=" << rf_ok << ")"
             << " Q=[M:" << st.q0_motor << ",A:" << st.q1_alarm << "]"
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
g++ -std=c++23 -O2 -Wall -Wextra "${HOME}/softplc.cpp" -o "${HOME}/softplc"
}
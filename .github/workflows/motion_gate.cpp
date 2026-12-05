#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cmath>
#include <cstdint>
#include <iostream>
#include <string>

struct MotionSample {
    double ax; // m/s^2
    double ay; // m/s^2
    double az; // m/s^2
};

class MotionConnectionGate {
public:
    explicit MotionConnectionGate(double min_delta_g, int required_hits)
        : min_delta_g_(min_delta_g), required_hits_(required_hits) {}

    bool update(const MotionSample& s) {
        // Magnitud total en unidades de gravedad (~9.81 m/s^2)
        double mag_g = std::sqrt(s.ax * s.ax + s.ay * s.ay + s.az * s.az) / 9.80665;
        double delta = std::abs(mag_g - 1.0);

        if (delta >= min_delta_g_) {
            ++valid_hits_;
        } else if (valid_hits_ > 0) {
            --valid_hits_;
        }

        return valid_hits_ >= required_hits_;
    }

    void reset() { valid_hits_ = 0; }

private:
    double min_delta_g_;
    int required_hits_;
    int valid_hits_ = 0;
};

bool open_tcp_connection(const std::string& ip, uint16_t port) {
    int sock = ::socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) return false;

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (::inet_pton(AF_INET, ip.c_str(), &addr.sin_addr) <= 0) {
        ::close(sock);
        return false;
    }

    bool connected = (::connect(sock, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0);
    ::close(sock);
    return connected;
}

int main() {
    MotionConnectionGate gate(0.35, 3); // Requiere 3 muestras con desviación >= 0.35 g

    MotionSample stream[] = {
        {0.0, 0.0, 9.81},   // reposo (~1.0 g)
        {4.5, 1.2, 11.5},   // movimiento
        {5.1, 2.0, 12.1},   // movimiento
        {4.8, 1.5, 11.8}    // movimiento -> habilita condición
    };

    bool motion_unlocked = false;
    for (const auto& sample : stream) {
        if (gate.update(sample)) {
            motion_unlocked = true;
            break;
        }
    }

    if (motion_unlocked) {
        std::cout << "Condicion de movimiento cumplida; intentando conexion...\n";
        if (open_tcp_connection("9.9.9.9", 443)) {
            std::cout << "Conexion establecida.\n";
        } else {
            std::cout << "No se pudo completar la conexion TCP.\n";
        }
    } else {
        std::cout << "Movimiento insuficiente para habilitar la conexion.\n";
    }

    return 0;
}

#/bin/bin/sh
#include <arpa/inet.h>
#include <fcntl.h>
#include <net/if.h>
#include <sys/socket.h>
#include <termios.h>
#include <unistd.h>
#include <ios.h>
#include <array>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <string>

// ============================================================================
// Block 8x16: 8 columns wide x 16 rows high (128 cells / 16 bytes)
// ============================================================================
struct Block8x16 {
    static constexpr int kCols = 8;
    static constexpr int kRows = 16;

    // Each row is 8 bits (1 byte), stored across 16 rows = 16 bytes total
    std::array<uint8_t, kRows> rows{};

    void clear(uint8_t fill_byte = 0x00) {
        rows.fill(fill_byte);
    }

    bool in_bounds(int x, int y) const {
        return x >= 0 && x < kCols && y >= 0 && y < kRows;
    }

    void set_bit(int x, int y, bool value = true) {
        if (!in_bounds(x, y)) return;
        uint8_t mask = static_cast<uint8_t>(1u << (7 - x)); // MSB = x=0, LSB = x=7
        if (value) {
            rows[y] |= mask;
        } else {
            rows[y] &= static_cast<uint8_t>(~mask);
        }
    }

    bool get_bit(int x, int y) const {
        if (!in_bounds(x, y)) return false;
        uint8_t mask = static_cast<uint8_t>(1u << (7 - x));
        return (rows[y] & mask) != 0;
    }

    void fill_rect(int x0, int y0, int w, int h, bool value = true) {
        for (int y = y0; y < y0 + h; ++y) {
            for (int x = x0; x < x0 + w; ++x) {
                set_bit(x, y, value);
            }
        }
    }

    void print_ascii(char on = '#', char off = '.') const {
        for (int y = 0; y < kRows; ++y) {
            for (int x = 0; x < kCols; ++x) {
                std::cout << (get_bit(x, y) ? on : off);
            }
            std::cout << '\n';
        }
    }
};

// ============================================================================
// Modem AT & Socket Helpers
// ============================================================================
std::string send_at(const std::string& dev, const std::string& cmd) {
    int fd = ::open(dev.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fd < 0) return "";

    termios tty{};
    tcgetattr(fd, &tty);
    cfsetospeed(&tty, B115200);
    cfsetispeed(&tty, B115200);
    tty.c_cflag = (tty.c_cflag & ~CSIZE) | CS8 | CLOCAL | CREAD;
    tty.c_iflag = IGNPAR;
    tty.c_oflag = 0;
    tty.c_lflag = 0;
    tcsetattr(fd, TCSANOW, &tty);

    std::string wire = cmd + "\r\n";
    ::write(fd, wire.data(), wire.size());
    usleep(300000);

    char buf[512];
    std::string out;
    ssize_t n;
    while ((n = ::read(fd, buf, sizeof(buf) - 1)) > 0) {
        buf[n] = '\0';
        out += buf;
    }
    ::close(fd);
    return out;
}

bool connect_via_iface(const std::string& iface, const char* ip, uint16_t port) {
    int sock = ::socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) return false;

    if (!iface.empty()) {
        ::setsockopt(sock, SOL_SOCKET, SO_BINDTODEVICE, iface.c_str(), iface.size());
    }

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    ::inet_pton(AF_INET, ip, &addr.sin_addr);

    bool ok = (::connect(sock, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0);
    ::close(sock);
    return ok;
}

int main() {
    // Example 8x16 block setup
    Block8x16 block;
    block.fill_rect(1, 2, 6, 4, true);
    block.set_bit(0, 0, true);
    block.set_bit(7, 15, true);
    block.print_ascii();

    // Example check on a modem AT port (adjust /dev/ttyUSB2 to your module's AT port)
    std::cout << send_at("/dev/ttyUSB2", "AT+COPS?") << "\n";

    // Example outbound check bound to cellular interface wwan0
    if (connect_via_iface("wwan0", "9.9.9.9", 443)) {
        std::cout << "Connected over wwan0\n";
    }
    return 0;
}
g++ -std=c++17 -O2 -Wall -Wextra pwr_plant_pid.cpp -o pwr_plant_pid
./pwr_plant_pid
cat << 'EOF' > ~/lab/scripts/net_quad_tool.py
#!/usr/bin/env python3
import subprocess
import sys
import math

def resolver_cuadratica(a, b, c):
    print(f"\n[⚙️] Analizando ecuación cuadrática: {a}x² + {b}x + {c} = 0")
    discriminante = (b**2) - (4*a*c)
    print(f"    Discriminante ($\Delta$): {discriminante}")
    
    if discriminante > 0:
        x1 = (-b + math.sqrt(discriminante)) / (2*a)
        x2 = (-b - math.sqrt(discriminante)) / (2*a)
        print(f"    ✅ Dos raíces reales distintas:")
        print(f"       x1 = {x1:.4f}")
        print(f"       x2 = {x2:.4f}")
    elif discriminante == 0:
        x = -b / (2*a)
        print(f"    ✅ Una raíz real única (repetida):")
        print(f"       x = {x:.4f}")
    else:
        real = -b / (2*a)
        imaginaria = math.sqrt(abs(discriminante)) / (2*a)
        print(f"    ⚠️ Raíces complejas (conjugadas):")
        print(f"       x1 = {real:.4f} + {imaginaria:.4f}i")
        print(f"       x2 = {real:.4f} - {imaginaria:.4f}i")

def consultar_red_termux():
    print("==================================================")
    print("       DIAGNOSTICO DE RED - ESPACIO TERMUX       ")
    print("==================================================")

    # Interfaces de red activas
    print("\n[+] Consultando interfaces de red activas...")
    try:
        resultado_if = subprocess.run(['ip', '-brief', 'address'], capture_output=True, text=True, check=True)
        print(resultado_if.stdout if resultado_if.stdout else "No se encontraron interfaces activas o el comando está limitado.")
    except Exception as e:
        print(f"    [Error] No se pudo ejecutar 'ip -brief address': {e}")

    # Tabla de enrutamiento IPv4
    print("\n[+] Tabla de enrutamiento IPv4:")
    try:
        resultado_v4 = subprocess.run(['ip', 'route', 'show'], capture_output=True, text=True, check=True)
        print(resultado_v4.stdout if resultado_v4.stdout else "Sin rutas IPv4 disponibles.")
    except Exception as e:
        print(f"    [Error] No se pudo consultar IPv4: {e}")

    # Tabla de enrutamiento IPv6
    print("\n[+] Tabla de enrutamiento IPv6:")
    try:
        resultado_v6 = subprocess.run(['ip', '-6', 'route', 'show'], capture_output=True, text=True, check=True)
        print(resultado_v6.stdout if resultado_v6.stdout else "Sin rutas IPv6 disponibles.")
    except Exception as e:
        print(f"    [Error] No se pudo consultar IPv6: {e}")

if __name__ == "__main__":
    consultar_red_termux()
    
    print("\n==================================================")
    print("          MÓDULO DE ECUACIÓN CUADRÁTICA          ")
    print("==================================================")
    
    # Puedes modificar estos coeficientes o hacerlos interactivos
    # Por defecto simulamos un cálculo de umbral de red
    a, b, c = 1, -4, 4
    resolver_cuadratica(a, b, c)
EOF
sudo apt-get update -y
sudo apt-get install -y docker.io docker-compose-plugin iproute2
sudo sysctl -w net.ipv4.ip_forward=1
git clone https://github.com/open5gs/open5gs.git
cd open5gs

chmod +x ~/lab/scripts/net_quad_tool.py

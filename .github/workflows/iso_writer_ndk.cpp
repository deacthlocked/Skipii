// iso_writer_ndk.cpp
#include <cerrno>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

constexpr std::size_t BUFFER_SIZE = 1024 * 1024; // Bloques de 1 MiB

bool write_all(int fd, const uint8_t* data, std::size_t len) {
    std::size_t total = 0;
    while (total < len) {
        ssize_t n = ::write(fd, data + total, len - total);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            std::cerr << "[ERROR] write() fallo: " << std::strerror(errno) << '\n';
            return false;
        }
        if (n == 0) {
            std::cerr << "[ERROR] write() devolvio 0 bytes (sin espacio o dispositivo lleno)\n";
            return false;
        }
        total += static_cast<std::size_t>(n);
    }
    return true;
}

void print_usage(const char* prog) {
    std::cerr << "Uso: " << prog << " <ruta_iso> <ruta_destino> [--allow-block-device]\n"
              << "  <ruta_iso>            Archivo .iso de origen (ej. Wifislax o Kali)\n"
              << "  <ruta_destino>        Archivo de imagen o nodo de bloque destino\n"
              << "  --allow-block-device  Requerido si el destino es un nodo de bloque (S_ISBLK)\n";
}

} // namespace

int main(int argc, char* argv[]) {
    if (argc < 3 || argc > 4) {
        print_usage(argv[0]);
        return 1;
    }

    const std::string iso_path = argv[1];
    const std::string dst_path = argv[2];
    const bool allow_block = (argc == 4 && std::string(argv[3]) == "--allow-block-device");

    struct stat src_st {};
    if (::stat(iso_path.c_str(), &src_st) != 0) {
        std::cerr << "[ERROR] No se puede acceder a la ISO '" << iso_path
                  << "': " << std::strerror(errno) << '\n';
        return 1;
    }

    struct stat dst_st {};
    const int dst_stat_rc = ::stat(dst_path.c_str(), &dst_st);
    if (dst_stat_rc == 0 && S_ISBLK(dst_st.st_mode) && !allow_block) {
        std::cerr << "[BLOQUEO] '" << dst_path
                  << "' es un dispositivo de bloque. Usa --allow-block-device tras verificar el objetivo.\n";
        return 2;
    }

    const int in_fd = ::open(iso_path.c_str(), O_RDONLY);
    if (in_fd < 0) {
        std::cerr << "[ERROR] open() lectura fallo en '" << iso_path
                  << "': " << std::strerror(errno) << '\n';
        return 1;
    }

    int flags = O_WRONLY | O_CREAT;
    if (dst_stat_rc != 0 || S_ISREG(dst_st.st_mode)) {
        flags |= O_TRUNC;
    }

    const int out_fd = ::open(dst_path.c_str(), flags, 0644);
    if (out_fd < 0) {
        std::cerr << "[ERROR] open() escritura fallo en '" << dst_path
                  << "': " << std::strerror(errno) << '\n';
        ::close(in_fd);
        return 1;
    }

    std::vector<uint8_t> buf(BUFFER_SIZE);
    uint64_t written_bytes = 0;

    while (true) {
        ssize_t r = ::read(in_fd, buf.data(), buf.size());
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            std::cerr << "[ERROR] read() fallo: " << std::strerror(errno) << '\n';
            ::close(in_fd);
            ::close(out_fd);
            return 1;
        }
        if (r == 0) {
            break; // Fin de ISO
        }

        if (!write_all(out_fd, buf.data(), static_cast<std::size_t>(r))) {
            ::close(in_fd);
            ::close(out_fd);
            return 1;
        }
        written_bytes += static_cast<uint64_t>(r);
    }

    if (::fsync(out_fd) != 0) {
        std::cerr << "[WARN] fsync() reporto aviso/error: " << std::strerror(errno) << '\n';
    }

    ::close(in_fd);
    ::close(out_fd);

    std::cout << "[OK] Escritos " << written_bytes << " bytes desde '" << iso_path
              << "' hacia '" << dst_path << "'.\n";
    return 0;
}

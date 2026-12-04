#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include <openssl/evp.h>

namespace {

constexpr std::size_t CHUNK_SIZE = 1024 * 1024; // 1 MiB por bloque

std::string bytes_to_hex(const uint8_t* digest, unsigned int len) {
    std::ostringstream oss;
    oss << std::hex << std::setfill('0');
    for (unsigned int i = 0; i < len; ++i) {
        oss << std::setw(2) << static_cast<unsigned int>(digest[i]);
    }
    return oss.str();
}

std::string to_lower(std::string s) {
    for (char& ch : s) {
        if (ch >= 'A' && ch <= 'Z') {
            ch = static_cast<char>(ch - 'A' + 'a');
        }
    }
    return s;
}

bool write_all(int fd, const uint8_t* data, std::size_t len) {
    std::size_t offset = 0;
    while (offset < len) {
        const ssize_t n = ::write(fd, data + offset, len - offset);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            std::cerr << "[ERROR] write() fallo: " << std::strerror(errno) << '\n';
            return false;
        }
        if (n == 0) {
            std::cerr << "[ERROR] write() escribio 0 bytes (destino lleno o sin espacio)\n";
            return false;
        }
        offset += static_cast<std::size_t>(n);
    }
    return true;
}

bool compute_fd_range_sha256(int fd, uint64_t byte_limit, std::string& out_hex) {
    if (::lseek(fd, 0, SEEK_SET) < 0) {
        std::cerr << "[ERROR] lseek(SEEK_SET) fallo: " << std::strerror(errno) << '\n';
        return false;
    }

    EVP_MD_CTX* ctx = ::EVP_MD_CTX_new();
    if (!ctx) {
        std::cerr << "[ERROR] No se pudo inicializar EVP_MD_CTX\n";
        return false;
    }

    if (::EVP_DigestInit_ex(ctx, ::EVP_sha256(), nullptr) != 1) {
        ::EVP_MD_CTX_free(ctx);
        std::cerr << "[ERROR] EVP_DigestInit_ex fallo\n";
        return false;
    }

    std::vector<uint8_t> buf(CHUNK_SIZE);
    uint64_t remaining = byte_limit;

    while (remaining > 0) {
        const std::size_t to_read = static_cast<std::size_t>(
            std::min<uint64_t>(remaining, static_cast<uint64_t>(buf.size())));
        const ssize_t r = ::read(fd, buf.data(), to_read);
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            ::EVP_MD_CTX_free(ctx);
            std::cerr << "[ERROR] read() durante hashing fallo: " << std::strerror(errno) << '\n';
            return false;
        }
        if (r == 0) {
            ::EVP_MD_CTX_free(ctx);
            std::cerr << "[ERROR] Fin de archivo inesperado antes de completar " << byte_limit << " bytes\n";
            return false;
        }

        if (::EVP_DigestUpdate(ctx, buf.data(), static_cast<std::size_t>(r)) != 1) {
            ::EVP_MD_CTX_free(ctx);
            std::cerr << "[ERROR] EVP_DigestUpdate fallo\n";
            return false;
        }
        remaining -= static_cast<uint64_t>(r);
    }

    uint8_t md[EVP_MAX_MD_SIZE];
    unsigned int md_len = 0;
    if (::EVP_DigestFinal_ex(ctx, md, &md_len) != 1) {
        ::EVP_MD_CTX_free(ctx);
        std::cerr << "[ERROR] EVP_DigestFinal_ex fallo\n";
        return false;
    }

    ::EVP_MD_CTX_free(ctx);
    out_hex = bytes_to_hex(md, md_len);
    return true;
}

void print_usage(const char* prog) {
    std::cerr << "Uso: " << prog << " <ruta_iso> <ruta_destino> [--expected-sha256 <hex>] [--allow-block-device]\n"
              << "  <ruta_iso>             Imagen ISO de origen (Wifislax o Kali Linux)\n"
              << "  <ruta_destino>         Archivo de imagen o dispositivo de bloques destino\n"
              << "  --expected-sha256 <hex> Valida el SHA-256 esperado antes y despues de escribir\n"
              << "  --allow-block-device   Permite escribir sobre un nodo de bloque (S_ISBLK)\n";
}

} // namespace

int main(int argc, char* argv[]) {
    if (argc < 3) {
        print_usage(argv[0]);
        return 1;
    }

    const std::string iso_path = argv[1];
    const std::string dst_path = argv[2];
    std::string expected_sha256;
    bool allow_block = false;

    for (int i = 3; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--expected-sha256" && i + 1 < argc) {
            expected_sha256 = to_lower(argv[++i]);
        } else if (arg == "--allow-block-device") {
            allow_block = true;
        } else {
            print_usage(argv[0]);
            return 1;
        }
    }

    struct stat src_st {};
    if (::stat(iso_path.c_str(), &src_st) != 0 || !S_ISREG(src_st.st_mode)) {
        std::cerr << "[ERROR] La ruta de origen no es un archivo regular valido: " << iso_path << '\n';
        return 1;
    }
    const uint64_t iso_size = static_cast<uint64_t>(src_st.st_size);

    struct stat dst_st {};
    const int dst_stat_rc = ::stat(dst_path.c_str(), &dst_st);
    const bool is_block_dev = (dst_stat_rc == 0 && S_ISBLK(dst_st.st_mode));
    if (is_block_dev && !allow_block) {
        std::cerr << "[BLOQUEO] '" << dst_path << "' es un dispositivo de bloque.\n"
                  << "Confirma el objetivo pasando --allow-block-device.\n";
        return 2;
    }

    const int in_fd = ::open(iso_path.c_str(), O_RDONLY);
    if (in_fd < 0) {
        std::cerr << "[ERROR] open() lectura fallo en '" << iso_path
                  << "': " << std::strerror(errno) << '\n';
        return 1;
    }

    std::string src_sha256;
    if (!compute_fd_range_sha256(in_fd, iso_size, src_sha256)) {
        ::close(in_fd);
        return 1;
    }
    std::cout << "[SHA-256 ORIGEN]  " << src_sha256 << '\n';

    if (!expected_sha256.empty() && src_sha256 != expected_sha256) {
        std::cerr << "[FALLO HASH] El SHA-256 del origen no coincide con el esperado ("
                  << expected_sha256 << "). Escritura abortada.\n";
        ::close(in_fd);
        return 3;
    }

    if (::lseek(in_fd, 0, SEEK_SET) < 0) {
        std::cerr << "[ERROR] lseek() al inicio del origen fallo: " << std::strerror(errno) << '\n';
        ::close(in_fd);
        return 1;
    }

    int open_flags = O_RDWR | O_CREAT;
    if (!is_block_dev) {
        open_flags |= O_TRUNC;
    }

    const int out_fd = ::open(dst_path.c_str(), open_flags, 0644);
    if (out_fd < 0) {
        std::cerr << "[ERROR] open() destino fallo en '" << dst_path
                  << "': " << std::strerror(errno) << '\n';
        ::close(in_fd);
        return 1;
    }

    std::vector<uint8_t> buf(CHUNK_SIZE);
    uint64_t written_total = 0;

    while (true) {
        const ssize_t r = ::read(in_fd, buf.data(), buf.size());
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            std::cerr << "[ERROR] read() fallo durante copia: " << std::strerror(errno) << '\n';
            ::close(in_fd);
            ::close(out_fd);
            return 1;
        }
        if (r == 0) {
            break;
        }

        if (!write_all(out_fd, buf.data(), static_cast<std::size_t>(r))) {
            ::close(in_fd);
            ::close(out_fd);
            return 1;
        }
        written_total += static_cast<uint64_t>(r);
    }

    if (::fsync(out_fd) != 0) {
        std::cerr << "[ERROR] fsync() fallo en destino: " << std::strerror(errno) << '\n';
        ::close(in_fd);
        ::close(out_fd);
        return 1;
    }

    std::string dst_sha256;
    if (!compute_fd_range_sha256(out_fd, written_total, dst_sha256)) {
        ::close(in_fd);
        ::close(out_fd);
        return 1;
    }

    ::close(in_fd);
    ::close(out_fd);

    std::cout << "[SHA-256 DESTINO] " << dst_sha256 << '\n';
    std::cout << "[BYTES ESCRITOS]  " << written_total << " / " << iso_size << '\n';

    if (dst_sha256 != src_sha256) {
        std::cerr << "[ERROR INTEGRIDAD] El SHA-256 escrito en el destino difiere del origen.\n";
        return 4;
    }

    std::cout << "[OK] Escritura completada y verificada mediante SHA-256.\n";
    return 0;
}

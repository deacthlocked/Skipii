#include <cassert>
#include <filesystem>
#include <iostream>
#include <string>

namespace fs = std::filesystem;

// Resuelve una ruta relativa dentro de 'root_dir' evitando escapes tipo '../' o symlinks fuera del root
bool resolveSafeDirectory(const fs::path& root_dir, const std::string& requested_rel,
                          fs::path& out_resolved) {
    if (requested_rel.empty() || requested_rel.find('\0') != std::string::npos) {
        return false;
    }

    fs::path rel_path(requested_rel);
    if (rel_path.is_absolute()) {
        return false;
    }

    std::error_code ec;
    fs::path canon_root = fs::weakly_canonical(root_dir, ec);
    if (ec || canon_root.empty()) {
        return false;
    }

    fs::path candidate = canon_root / rel_path;
    fs::path canon_target = fs::weakly_canonical(candidate, ec);
    if (ec || canon_target.empty()) {
        return false;
    }

    // Verifica que canon_target este dentro de canon_root (o sea el propio root)
    auto root_it = canon_root.begin();
    auto target_it = canon_target.begin();
    for (; root_it != canon_root.end(); ++root_it, ++target_it) {
        if (target_it == canon_target.end() || *root_it != *target_it) {
            return false;
        }
    }

    out_resolved = canon_target;
    return true;
}

// Marcador de posicion: en produccion reemplaza esto por verificacion criptografica real
// (p.ej. firma RSA/ECDSA con biblioteca auditada como OpenSSL/mbedTLS o Android Keystore)
bool verifyChallengeSignature(const std::string& nonce, const std::string& signature_hex) {
    return !nonce.empty() && !signature_hex.empty();
}

int main() {
    const fs::path base_dir = "./android_share_root";
    const fs::path safe_sub = base_dir / "subcarpeta_segura";

    std::error_code ec;
    fs::create_directories(safe_sub, ec);
    assert(!ec);

    const std::string nonce = "9f84c2a1-nonce-ejemplo";
    const std::string sig = "deadbeef_ejemplo_firma";
    assert(verifyChallengeSignature(nonce, sig));
    assert(!verifyChallengeSignature("", sig));
    assert(!verifyChallengeSignature(nonce, ""));

    fs::path target;
    assert(resolveSafeDirectory(base_dir, "subcarpeta_segura", target));
    assert(target == fs::weakly_canonical(safe_sub, ec));
    std::cout << "Acceso concedido. Directorio apuntado: " << target << "\n";

    // Pruebas de rechazo ante escapes de directorio
    assert(!resolveSafeDirectory(base_dir, "../fuera_del_root", target));
    assert(!resolveSafeDirectory(base_dir, "/etc/passwd", target));
    std::cout << "Pruebas de contencion de directorio superadas.\n";

    return 0;
}

#include <arpa/inet.h>
#include <cstring>
#include <iostream>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

int main() {
    int sockfd = ::socket(AF_INET6, SOCK_STREAM, 0);
    if (sockfd < 0) {
        std::perror("socket");
        return 1;
    }

    sockaddr_in6 addr{};
    addr.sin6_family = AF_INET6;
    addr.sin6_port = htons(8443);

    if (::inet_pton(AF_INET6, "::1", &addr.sin6_addr) != 1) {
        std::cerr << "Direccion IPv6 invalida\n";
        ::close(sockfd);
        return 1;
    }

    if (::connect(sockfd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) < 0) {
        std::perror("connect");
        ::close(sockfd);
        return 1;
    }

    const char* msg = "PING_STATUS\n";
    ssize_t sent = ::send(sockfd, msg, std::strlen(msg), 0);
    if (sent < 0) {
        std::perror("send");
        ::close(sockfd);
        return 1;
    }

    char buf[256]{};
    ssize_t n = ::recv(sockfd, buf, sizeof(buf) - 1, 0);
    if (n > 0) {
        buf[n] = '\0';
        std::cout << "Respuesta: " << buf << "\n";
    }

    ::close(sockfd);
    return 0;
}

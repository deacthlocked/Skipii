g++ -std=c++17 -O2 -Wall -Wextra -pthread net_call_sm.cpp -o net_call_sm
#include <arpa/inet.h>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <iostream>
#include <mutex>
#include <netinet/in.h>
#include <queue>
#include <string>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>

enum class CallState {
    Idle,
    Registered,
    Inviting,
    Active,
    Releasing
};

struct NetEvent {
    std::string payload;
};

class CallSocketStateMachine {
public:
    CallSocketStateMachine(std::string ipv6_addr, uint16_t port)
        : ipv6_addr_(std::move(ipv6_addr)), port_(port) {}

    void start() {
        running_.store(true);
        state_thread_ = std::thread(&CallSocketStateMachine::stateLoop, this);
        net_thread_ = std::thread(&CallSocketStateMachine::networkLoop, this);
    }

    void stop() {
        running_.store(false);
        cv_.notify_all();
        if (sockfd_ >= 0) {
            ::shutdown(sockfd_, SHUT_RDWR);
        }
        if (net_thread_.joinable()) net_thread_.join();
        if (state_thread_.joinable()) state_thread_.join();
        if (sockfd_ >= 0) {
            ::close(sockfd_);
            sockfd_ = -1;
        }
    }

    void pushEvent(const std::string& msg) {
        {
            std::lock_guard<std::mutex> lock(mtx_);
            event_queue_.push(NetEvent{msg});
        }
        cv_.notify_one();
    }

private:
    static const char* toString(CallState s) {
        switch (s) {
            case CallState::Idle: return "IDLE";
            case CallState::Registered: return "REGISTERED";
            case CallState::Inviting: return "INVITING";
            case CallState::Active: return "ACTIVE";
            case CallState::Releasing: return "RELEASING";
        }
        return "UNKNOWN";
    }

    bool canTransition(CallState from, CallState to) const {
        if (from == CallState::Idle && to == CallState::Registered) return true;
        if (from == CallState::Registered && to == CallState::Inviting) return true;
        if (from == CallState::Inviting && to == CallState::Active) return true;
        if (from == CallState::Active && to == CallState::Releasing) return true;
        if (from == CallState::Releasing && to == CallState::Idle) return true;
        return false;
    }

    void transitionTo(CallState next, const std::string& reason) {
        if (canTransition(state_, next)) {
            std::cout << "[STATE HANDOVER] " << toString(state_)
                      << " -> " << toString(next)
                      << " (" << reason << ")\n";
            state_ = next;
        } else {
            std::cout << "[STATE IGNORED] Transicion invalida "
                      << toString(state_) << " -> " << toString(next)
                      << " por mensaje: " << reason << "\n";
        }
    }

    void handleIncomingMessage(const std::string& line) {
        if (line.find("REGISTER_OK") != std::string::npos) {
            transitionTo(CallState::Registered, line);
        } else if (line.find("INVITE") != std::string::npos) {
            transitionTo(CallState::Inviting, line);
        } else if (line.find("200_OK") != std::string::npos) {
            transitionTo(CallState::Active, line);
        } else if (line.find("BYE") != std::string::npos) {
            transitionTo(CallState::Releasing, line);
            transitionTo(CallState::Idle, "RELEASE_COMPLETE");
        }
    }

    void stateLoop() {
        while (running_.load()) {
            NetEvent ev;
            {
                std::unique_lock<std::mutex> lock(mtx_);
                cv_.wait(lock, [this]() {
                    return !event_queue_.empty() || !running_.load();
                });
                if (!running_.load() && event_queue_.empty()) break;
                ev = std::move(event_queue_.front());
                event_queue_.pop();
            }
            handleIncomingMessage(ev.payload);
        }
    }

    void networkLoop() {
        sockfd_ = ::socket(AF_INET6, SOCK_STREAM, 0);
        if (sockfd_ < 0) {
            std::perror("socket");
            return;
        }

        sockaddr_in6 addr{};
        addr.sin6_family = AF_INET6;
        addr.sin6_port = htons(port_);
        if (::inet_pton(AF_INET6, ipv6_addr_.c_str(), &addr.sin6_addr) != 1) {
            std::cerr << "Direccion IPv6 invalida: " << ipv6_addr_ << "\n";
            return;
        }

        if (::connect(sockfd_, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) < 0) {
            std::perror("connect (en modo simulacion local sin listener)");
            return;
        }

        char buf[512];
        std::string rx_accum;
        while (running_.load()) {
            ssize_t n = ::recv(sockfd_, buf, sizeof(buf), 0);
            if (n <= 0) break;
            rx_accum.append(buf, static_cast<std::size_t>(n));

            std::size_t pos = 0;
            while ((pos = rx_accum.find('\n')) != std::string::npos) {
                std::string line = rx_accum.substr(0, pos);
                rx_accum.erase(0, pos + 1);
                if (!line.empty()) {
                    pushEvent(line);
                }
            }
        }
    }

    std::string ipv6_addr_;
    uint16_t port_;
    int sockfd_ = -1;
    CallState state_ = CallState::Idle;

    std::mutex mtx_;
    std::condition_variable cv_;
    std::queue<NetEvent> event_queue_;
    std::atomic<bool> running_{false};

    std::thread state_thread_;
    std::thread net_thread_;
};

int main() {
    CallSocketStateMachine sm("::1", 8443);
    sm.start();

    // Simulacion de llegada de mensajes de senalizacion hacia la maquina de estados
    sm.pushEvent("REGISTER_OK");
    std::this_thread::sleep_for(std::chrono::milliseconds(80));
    sm.pushEvent("INVITE v=0\\r\\nm=audio 40000 RTP/AVP 96");
    std::this_thread::sleep_for(std::chrono::milliseconds(80));
    sm.pushEvent("200_OK");
    std::this_thread::sleep_for(std::chrono::milliseconds(80));
    sm.pushEvent("BYE");
    std::this_thread::sleep_for(std::chrono::milliseconds(80));

    sm.stop();
    return 0;
}

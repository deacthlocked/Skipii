#include <atomic>
#include <chrono>
#include <iostream>
#include <mutex>
#include <string>
#include <thread>

enum class CallState {
    Idle,
    LteAttached,
    ImsRegistered,
    Inviting,
    SessionProgress,
    ActiveMedia,
    Releasing
};

struct CallContext {
    CallState state = CallState::Idle;
    std::string codec = "AMR-WB";
    uint64_t seq = 0;
};

class CallSignalingController {
public:
    void runDemo() {
        std::thread producer([this]() {
            const CallState flow[] = {
                CallState::LteAttached,
                CallState::ImsRegistered,
                CallState::Inviting,
                CallState::SessionProgress,
                CallState::ActiveMedia,
                CallState::Releasing,
                CallState::Idle
            };

            uint64_t s = 1;
            for (CallState next : flow) {
                {
                    std::lock_guard<std::mutex> lock(mtx_);
                    ctx_.state = next;
                    ctx_.seq = s++;
                }
                std::this_thread::sleep_for(std::chrono::milliseconds(150));
            }
            done_.store(true);
        });

        std::thread consumer([this]() {
            uint64_t last_seen = 0;
            while (!done_.load()) {
                CallContext snapshot;
                {
                    std::lock_guard<std::mutex> lock(mtx_);
                    snapshot = ctx_;
                }
                if (snapshot.seq != last_seen) {
                    last_seen = snapshot.seq;
                    std::cout << "[HANDOVER #" << snapshot.seq << "] Estado: "
                              << stateName(snapshot.state)
                              << " | Perfil: " << snapshot.codec << "\n";
                }
                std::this_thread::sleep_for(std::chrono::milliseconds(50));
            }
        });

        producer.join();
        consumer.join();
    }

private:
    static const char* stateName(CallState s) {
        switch (s) {
            case CallState::Idle: return "IDLE";
            case CallState::LteAttached: return "LTE_ATTACHED";
            case CallState::ImsRegistered: return "IMS_REGISTERED";
            case CallState::Inviting: return "SIP_INVITE_SENT";
            case CallState::SessionProgress: return "SESSION_PROGRESS";
            case CallState::ActiveMedia: return "ACTIVE_RTP_MEDIA";
            case CallState::Releasing: return "RELEASING_BYE";
        }
        return "UNKNOWN";
    }

    std::mutex mtx_;
    CallContext ctx_;
    std::atomic<bool> done_{false};
};

int main() {
    CallSignalingController ctrl;
    ctrl.runDemo();
    return 0;
}

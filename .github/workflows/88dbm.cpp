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

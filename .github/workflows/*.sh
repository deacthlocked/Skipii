adb connect 192.168.1.50:5555
adb wait-for-device
adb push kali-linux.iso /data/local/tmp/target.iso
adb push iso_writer_sha256_ndk /data/local/tmp/iso_writer_sha256_ndk
adb shell chmod 0755 /data/local/tmp/iso_writer_sha256_ndk
adb shell /data/local/tmp/iso_writer_sha256_ndk \
  /data/local/tmp/target.iso \
  /data/local/tmp/output.img \
  --expected-sha256 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
adb connect 192.168.1.50:5555
adb push wifislax.iso /data/local/tmp/image.iso
adb push iso_writer_ndk /data/local/tmp/iso_writer_ndk
adb shell chmod 0755 /data/local/tmp/iso_writer_ndk
adb devices
verilator --cc --exe --build --trace -Wall \
  -CFLAGS "-std=c++17 -O2" \
  fsm_seq_detector.sv tb_fsm_seq_detector.cpp
./obj_dir/Vfsm_seq_detector
echo "Exit status: $?"
verilator --cc --exe --build --trace -Wall \
  -CFLAGS "-std=c++17 -O2" \
  fsm_seq_detector.sv tb_fsm_seq_detector.cpp
gtkwave fsm_verilator.vcd
./obj_dir/Vfsm_seq_detector
g++ -std=c++17 -O2 -Wall -Wextra gforce_android_linux.cpp -o gforce_android_linux
./gforce_android_linux
TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64"
CXX="$TOOLCHAIN/bin/aarch64-linux-android29-clang++"
"$CXX" -std=c++17 -O2 -Wall -Wextra iso_writer_ndk.cpp -o iso_writer_ndk
adb push iso_writer_ndk /data/local/tmp/iso_writer_ndk
adb shell chmod 0755 /data/local/tmp/iso_writer_ndk
adb shell /data/local/tmp/iso_writer_ndk /data/local/tmp/image.iso /data/local/tmp/out.img

TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64"
SYSROOT="$TOOLCHAIN/sysroot"
CXX="$TOOLCHAIN/bin/aarch64-linux-android29-clang++"
"$CXX" -std=c++17 -O2 -Wall -Wextra \
  iso_writer_sha256_ndk.cpp \
  -lcrypto \
  -o iso_writer_sha256_ndk


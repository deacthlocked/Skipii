verilator --cc --exe --build --trace -Wall \
  -CFLAGS "-std=c++17 -O2" \
  fsm_seq_detector.sv tb_fsm_seq_detector.cpp

./obj_dir/Vfsm_seq_detector

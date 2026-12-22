// Empty-bodied Xilinx primitives for verilator --lint-only of the glue (scripts/s4.sh lint): the behavioural models are sim/glue/unisim_stub.v (iverilog only).
module PLLE2_BASE #(parameter BANDWIDTH = "OPTIMIZED", parameter STARTUP_WAIT = "FALSE", parameter real CLKIN1_PERIOD = 10.0,
    parameter integer DIVCLK_DIVIDE = 1, parameter integer CLKFBOUT_MULT = 5, parameter real CLKFBOUT_PHASE = 0.0,
    parameter integer CLKOUT0_DIVIDE = 1, parameter real CLKOUT0_DUTY_CYCLE = 0.5, parameter real CLKOUT0_PHASE = 0.0,
    parameter integer CLKOUT1_DIVIDE = 1, parameter real CLKOUT1_DUTY_CYCLE = 0.5, parameter real CLKOUT1_PHASE = 0.0)
  (input CLKIN1, input CLKFBIN, output CLKFBOUT, output CLKOUT0, output CLKOUT1, output CLKOUT2, output CLKOUT3, output CLKOUT4, output CLKOUT5,
   output LOCKED, input RST, input PWRDWN);
endmodule
module BUFG (input I, output O); endmodule

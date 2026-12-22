// Hand-written equivalent of the jtcps1_header.v that `jtframe mame2mra` generates from the
// [header] registers of cores/cps1/cfg/mame2mra.toml (template: modules/jtframe/hdl/inc/header.v):
//   pang3   = header byte 39 bit 7   ("Pang! 3 ROM decryption")
//   joymode = header byte 40 bits 1:0 ("bit 0 low: dial enabled")
// Same behaviour: register loaded while `header` is high and the byte arrives.
module jtcps1_header(
    input            clk,
                     header, prog_we,
    output reg [1:0] joymode=0,
    output reg       pang3=0,
    input      [5:0] prog_addr,
    input      [7:0] prog_data
);

always @(posedge clk) begin
    if( header && prog_addr[5:0]==6'd39 && prog_we ) pang3   <= prog_data[7];
    if( header && prog_addr[5:0]==6'd40 && prog_we ) joymode <= prog_data[1:0];
end

endmodule

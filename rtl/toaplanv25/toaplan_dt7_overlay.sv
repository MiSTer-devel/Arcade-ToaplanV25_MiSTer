// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// The text sequencer reads the scroll table and tile map through the
// spare port of the inter-CPU RAM. Each 12-cycle dot contains two reads
// of the same tile ROM, one for each monitor.
module toaplan_dt7_overlay (
    input wire logic clk, reset, pixel_ce, visible,
    input wire logic [8:0] x,y,
    output logic request,
    output logic [14:0] address,
    input wire logic [15:0] word_q,
    input wire logic load,
    input wire logic [13:0] offset,
    input wire logic [15:0] data,
    input wire logic [1:0][10:0] background,
    output logic [1:0][10:0] color
);
    (* ramstyle = "M10K" *) logic [15:0] characters [0:16383];
    logic [3:0] cycle;
    logic [1:0] forward;
    logic [8:0] scan_y;
    logic [2:0] fine_x;
    logic [4:0] pen_bank;
    logic [15:0] row;
    logic [1:0][8:0] overlay;
    wire right = cycle>=5;
    wire [3:0] phase = right ? cycle-4'd5 : cycle;
    wire [8:0] skew = right ? 9'd4 : 9'd0;
    wire [8:0] u = forward[right] ? x + word_q[8:0] - (9'h1e0+skew) :
                                     9'd319 - x + word_q[8:0] - (9'h15f-skew);
    wire [14:0] base = {4'hf,y[7:0],right,2'b00};
    wire [15:0] row_be = {row[7:0],row[15:8]};
    wire [3:0] nibble = row_be[15-{fine_x[1:0],2'b00}-:4];
    always_comb begin
        request = !reset && visible && phase<4;
        case (phase)
            0: address = {4'hf,8'd0,right,2'b00};
            1: address = base;
            2: address = base+1'b1;
            default: address = 15'h4800 + {3'd0,scan_y[8:3],u[8:3]};
        endcase
        for (int p=0; p<2; p++)
            color[p] = overlay[p][3:0]==0 ? background[p] : {2'b11,overlay[p]};
    end

    always_ff @(posedge clk) begin
        if (load) characters[offset] <= data;
        if (reset || pixel_ce) cycle <= 0;
        else cycle <= cycle+1'b1;
        if (reset) overlay <= '0;
        else if (visible) case (cycle)
            1,6: forward[right] <= word_q[15];
            2,7: scan_y <= word_q[8:0] - 9'h100;
            3,8: fine_x <= u[2:0];
            4,9: begin
                pen_bank <= word_q[15:11];
                row <= characters[{word_q[9:0],scan_y[2:0],fine_x[2]}];
            end
            5: overlay[0] <= {pen_bank,nibble};
            10: overlay[1] <= {pen_bank,nibble};
            default: ;
        endcase
    end
endmodule
`default_nettype wire

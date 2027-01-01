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
    logic [3:0] cycle;
    logic [1:0] forward;
    logic [8:0] scan_y;
    logic [2:0] fine_x;
    logic [4:0] pen_bank;
    wire [15:0] row;
    logic [1:0][8:0] overlay;
    // Start the right RAM fetch as the left glyph ROM read begins.
    // The last pen must latch by cycle 9 for the palette read at 10
    // and RGB capture at pixel_ce (cycle 11).
    wire right = cycle[2];
    wire [1:0] phase = cycle[1:0];
    wire [8:0] skew = right ? 9'd4 : 9'd0;
    wire [8:0] u = forward[right] ? x + word_q[8:0] - (9'h1e0+skew) :
                                     9'd319 - x + word_q[8:0] - (9'h15f-skew);
    wire [14:0] base = {4'hf,y[7:0],right,2'b00};
    wire [15:0] row_be = {row[7:0],row[15:8]};
    wire [3:0] nibble = row_be[15-{fine_x[1:0],2'b00}-:4];
    // Downloads own the address port while the board is reset. A
    // synchronous read at cycles 4 and 8 feeds the next cycle's pen.
    wire [13:0] glyph_address = load ? offset : {word_q[9:0],scan_y[2:0],fine_x[2]};
    wire glyph_read = visible && (cycle==4 || cycle==8);
`ifdef TOAPLAN_M10K
    altsyncram #(
        .intended_device_family("Cyclone V"),.ram_block_type("M10K"),.operation_mode("SINGLE_PORT"),
        .width_a(16),.widthad_a(14),.numwords_a(16384),.outdata_reg_a("UNREGISTERED"),
        .read_during_write_mode_port_a("DONT_CARE")
    ) characters (
        .clock0(clk),.address_a(glyph_address),.data_a(data),.q_a(row),.wren_a(load),.rden_a(glyph_read)
    );
`else
    logic [15:0] characters [0:16383];
    logic [15:0] glyph_q;
    always_ff @(posedge clk) begin
        if (load) characters[glyph_address] <= data;
        else if (glyph_read) glyph_q <= characters[glyph_address];
    end
    assign row = glyph_q;
`endif

    always_comb begin
        request = !reset && visible && cycle<8;
        case (phase)
            0: address = {4'hf,8'd0,right,2'b00};
            1: address = base;
            2: address = base+1'b1;
            default: address = 15'h4800 + {3'd0,scan_y[8:3],u[8:3]};
        endcase
    end
    assign color[0] = overlay[0][3:0]==0 ? background[0] : {2'b11,overlay[0]};
    assign color[1] = overlay[1][3:0]==0 ? background[1] : {2'b11,overlay[1]};

    always_ff @(posedge clk) begin
        if (reset || pixel_ce) cycle <= 0;
        else cycle <= cycle+1'b1;
        if (reset) overlay <= '0;
        else if (visible) case (cycle)
            1: forward[0] <= word_q[15];
            2,6: scan_y <= word_q[8:0] - 9'h100;
            3,7: fine_x <= u[2:0];
            4,8: pen_bank <= word_q[15:11];
            5: begin
                overlay[0] <= {pen_bank,nibble};
                forward[1] <= word_q[15];
            end
            9: overlay[1] <= {pen_bank,nibble};
            default: ;
        endcase
    end
endmodule
`default_nettype wire

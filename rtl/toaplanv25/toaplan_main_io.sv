// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
module toaplan_main_io (
    input  wire logic clk, rst, peripheral_reset,
    input  var toaplan_profiles::board_t board_id,
    input  wire logic accept, wr, low_lane, high_lane, bit15,
    input  wire logic [23:0] addr,
    input  wire logic [7:0] data,
    input  wire logic [7:0] player1, player2, player3, system_inputs,
    input  wire logic [15:0] raster_word,
    input  wire logic restore, saved_release,
    output logic [15:0] q,
    output logic [3:0] coin_control,
    output logic sound_release
);
    import toaplan_profiles::*;
    io_port_t port_sel;
    assign port_sel = io_port(board_id,addr);
    wire [7:0] mask = release_mask(board_id,port_sel);
    always_ff @(posedge clk) begin
        if (rst) q <= 16'hffff;
        else if (accept) begin
            case (wr ? IO_OPEN_BUS : port_sel)
                IO_RASTER: q <= raster_word;
                IO_P1:     q <= {8'd0,player1};
                IO_P2:     q <= {8'd0,player2};
                IO_P3:     q <= {8'd0,player3};
                IO_SYSTEM: q <= {8'd0,system_inputs};
                default:   q <= 16'hffff;
            endcase
        end
    end

    always_ff @(posedge clk) begin
        // On DT7, RESET restarts the second 68000 on service exit. The V25
        // must keep scanning controls and supplying the region from EEPROM.
        if (rst || (peripheral_reset && board_id!=DT7)) begin
            coin_control <= 4'd0;
            sound_release <= 1'b0;
        end else if (restore) sound_release <= saved_release;
        else if (board_id==DT7) begin
            if (accept && wr && high_lane && addr==24'h300000) sound_release <= bit15;
        end else if (accept && wr && low_lane) begin
            if (port_sel==IO_COIN) coin_control <= data[3:0];
            if (|mask) sound_release <= |(data & mask);
        end
    end
endmodule
`default_nettype wire

// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
package toaplan_rom_pkg;
    localparam logic [25:0] GP0_BASE = 26'h1000000;
    localparam logic [25:0] GP1_BASE = 26'h1200000;
    localparam logic [25:0] OKI_BASE = 26'h0040000;
    localparam logic [25:0] SUB_BASE = 26'h0080000;
    localparam logic [25:0] CHAR_BASE = 26'h0100000;
    localparam logic [25:0] MIRROR = 26'h0800000;

    function automatic logic [23:0] image_size(input toaplan_profiles::board_t board);
        case (board)
            toaplan_profiles::GRIND_STORMER: return 24'h280000;
            toaplan_profiles::BATSUGUN, toaplan_profiles::DOGYUUN: return 24'h6c0000;
            toaplan_profiles::FIXEIGHT: return 24'h4c0000;
            toaplan_profiles::KNUCKLE_BASH: return 24'h8c0000;
            toaplan_profiles::DT7: return 24'h948000;
            default: return 24'd0;
        endcase
    endfunction
endpackage

// Parent MRA raw concatenation -> 16-bit SDRAM words, before mirroring.
module toaplan_rom_layout (
    input  var toaplan_profiles::board_t board_id,
    input  wire logic [23:0] byte_addr,
    output logic [25:0] word_addr,
    output logic        valid
);
    import toaplan_rom_pkg::*;
    import toaplan_profiles::*;
    localparam logic [23:0] CPU_END = 24'h080000;
    wire [23:0] gp1_start = gp1_offset(board_id);
    wire [23:0] oki_start = oki_offset(board_id);
    wire [23:0] graphics = byte_addr-(board_id==DT7 ? 24'h100000 : CPU_END);
    wire [23:0] second_gp = byte_addr-gp1_start;
    wire [23:0] sample_offset = byte_addr-oki_start;

    // BL4: plane halves 0,1 of the even code then 0,1 of the odd code.
    // Keep the three sub-row bits together above the adjacent-code bit.
    function automatic logic [25:0] graphics_word(input logic [23:0] offset, input logic [1:0] mask);
        case (mask)
            2'b11: return {4'd0,offset[21:5],offset[3:1],offset[4],offset[22]};
            2'b01: return {5'd0,offset[20:5],offset[3:1],offset[4],offset[21]};
            default: return {6'd0,offset[19:5],offset[3:1],offset[4],offset[20]};
        endcase
    endfunction

    always_comb begin
        word_addr = '0;
        valid = !byte_addr[0] && byte_addr<image_size(board_id);
        if (byte_addr<CPU_END) word_addr = {3'd0,byte_addr[23:1]};
        else if (board_id==DT7 && byte_addr<24'h100000)
            word_addr = SUB_BASE + {8'd0,byte_addr[18:1]};
        else if (board_id==DT7 && byte_addr>=24'h940000)
            word_addr = CHAR_BASE + {12'd0,byte_addr[14:1]};
        else if (has_oki(board_id) && byte_addr>=oki_start) word_addr = OKI_BASE | {9'd0,sample_offset[17:1]};
        else if (dual_gp(board_id) && byte_addr>=gp1_start)
            word_addr = GP1_BASE | graphics_word(second_gp,gp_rom_mask(board_id,1'b1));
        else word_addr = GP0_BASE | graphics_word(graphics,gp_rom_mask(board_id,1'b0));
    end
endmodule
`default_nettype wire

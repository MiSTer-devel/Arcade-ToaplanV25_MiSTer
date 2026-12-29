// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// A load-time board ID stays stable from reset release until the next reset.
// This owns GP address routing, not CPU bus timing or video interrupt timing.
module toaplan_gp_frontend #(
    parameter bit STATE_SERVICE=1'b0
) (
    input  wire logic                clk, rst,
    input  var toaplan_profiles::board_t board_id,
    input  wire logic                quiesce,
    input  wire logic                req_valid, req_write,
    output logic                req_ready,
    input  wire logic [23:0]         req_addr,
    input  wire logic [15:0]         req_data,
    input  wire logic [1:0]          req_lanes,
    input  wire logic [7:0]          req_tag,
    output logic                rsp_valid, rsp_fault,
    input  wire logic                rsp_ready,
    output logic [15:0]         rsp_data,
    output logic [7:0]          rsp_tag,
    input  wire logic [1:0][15:0]    gp_status,
    output logic [1:0]          gp_present, irq_ack,
    output logic [1:0][15:0]    gp_pointer, gp_selector,
    output logic [1:0][255:0]   gp_registers,
    output logic [1:0][15:0]    gp_flip, gp_written,
    input  wire logic [1:0][2:0]     tile_read,
    input  wire logic [1:0][2:0][9:0] tile_index,
    output logic [1:0][2:0]     tile_valid,
    output logic [1:0][2:0][31:0] tile_pair,
    input  wire logic [1:0]          object_read,
    input  wire logic [1:0][7:0]     object_index,
    output logic [1:0]          object_valid,
    output logic [1:0][63:0]    object_entry,

    input  wire logic                state_owns, capture_request, restore_valid,
    input  wire logic [11:0]         state_index,
    input  wire logic [63:0]         restore_word,
    output logic                capture_valid, restore_ready,
    output logic [63:0]         capture_word,
    output logic [11:0]         state_word_count
);
    import toaplan_profiles::*;
    wire [1:0] selected;
    wire [1:0] gp_req_ready, gp_rsp_valid, gp_rsp_fault;
    wire [1:0][15:0] gp_rsp_data;
    wire [1:0][7:0] gp_rsp_tag;
    logic invalid_pending;
    logic [7:0] invalid_tag;
    wire private_owner = STATE_SERVICE && state_owns;
    wire state_chip, state_vram_read, state_vram_write, state_reg_write, state_flip, state_written;
    wire [12:0] state_addr;
    wire [4:0] state_reg_idx;
    wire [15:0] state_data;
    wire [1:0][15:0] gp_vram_q;

    assign gp_present = {dual_gp(board_id), supported(board_id)};
    assign selected[0] = gp_present[0] && req_addr[23:4]==(board_id==toaplan_profiles::DT7 ? 20'h40000 : 20'h30000) && req_addr[3:0]<4'he;
    assign selected[1] = gp_present[1] && req_addr[23:4]==(board_id==toaplan_profiles::DT7 ? 20'h48000 : 20'h50000) && req_addr[3:0]<4'he;

    // At most one CPU reply can be outstanding across both chips. Renderer
    // reads are independent. Route unmapped requests to a held fault reply.
    wire admit = !rst && !quiesce && !private_owner && !rsp_valid;
    assign req_ready = admit && ((selected==0) || (|(selected & gp_req_ready)));
    assign rsp_valid = invalid_pending || (|gp_rsp_valid);
    assign rsp_fault = invalid_pending || (|(gp_rsp_valid & gp_rsp_fault));
    assign rsp_data = gp_rsp_valid[0] ? gp_rsp_data[0] :
                      gp_rsp_valid[1] ? gp_rsp_data[1] : 16'hffff;
    assign rsp_tag = gp_rsp_valid[0] ? gp_rsp_tag[0] :
                     gp_rsp_valid[1] ? gp_rsp_tag[1] : invalid_tag;

    always_ff @(posedge clk) begin
        if (rst) begin
            invalid_pending <= 1'b0;
            invalid_tag <= 8'd0;
        end else if (req_valid && req_ready && selected==0) begin
            invalid_pending <= 1'b1;
            invalid_tag <= req_tag;
        end else if (rsp_ready) begin
            invalid_pending <= 1'b0;
        end
    end

    generate if (STATE_SERVICE) begin : gp_state
        toaplan_state_gp snapshot (
            .clk(clk),.rst(rst),.owned(private_owner && !rsp_valid),.present(gp_present),.word_index(state_index),
            .capture_request(capture_request),.restore_valid(restore_valid),.restore_word(restore_word),
            .capture_valid(capture_valid),.restore_ready(restore_ready),.capture_word(capture_word),.word_count(state_word_count),
            .pointer(gp_pointer),.selector(gp_selector),.flip(gp_flip),.written(gp_written),
            .vram_q(gp_vram_q),.registers(gp_registers),
            .chip(state_chip),.vram_read(state_vram_read),.vram_write(state_vram_write),.register_write(state_reg_write),
            .vram_addr(state_addr),.register_index(state_reg_idx),.data(state_data),
            .register_flip(state_flip),.register_written(state_written)
        );
    end else begin : no_gp_state
        assign {capture_valid,restore_ready,capture_word,state_word_count}='0;
        assign {state_chip,state_vram_read,state_vram_write,state_reg_write,state_addr,state_reg_idx,state_data,state_flip,state_written}='0;
    end endgenerate

    genvar g;
    generate for (g=0; g<2; g=g+1) begin : gp
        wire ram_read, ram_write;
        wire [12:0] ram_addr;
        wire [15:0] ram_wdata;
        wire chip_state = private_owner && state_chip==1'(g);
        wire state_vram = chip_state && (state_vram_read || state_vram_write);
        rzgp_cmd u_command (
            .clk(clk), .rst(rst), .profile_ok(gp_present[g]),
            .req_valid(req_valid && admit && selected[g]), .req_ready(gp_req_ready[g]),
            .req_write(req_write), .req_offset(req_addr[3:1]), .req_data(req_data),
            .req_lanes(req_lanes), .req_tag(req_tag),
            .rsp_valid(gp_rsp_valid[g]), .rsp_ready(rsp_ready), .rsp_data(gp_rsp_data[g]),
            .rsp_fault(gp_rsp_fault[g]), .rsp_tag(gp_rsp_tag[g]),
            .status_word(gp_status[g]), .irq_ack(irq_ack[g]),
            .va_en(ram_read), .va_we(ram_write), .va_addr(ram_addr),
            .va_wdata(ram_wdata), .va_rdata(gp_vram_q[g]),
            .quiesce_req(quiesce || private_owner), .cmd_idle(),
            .voffs(gp_pointer[g]), .sel_raw(gp_selector[g]), .reg_raw_flat(gp_registers[g]),
            .reg_flip(gp_flip[g]), .reg_written(gp_written[g]),
            .st_reg_we(chip_state && state_reg_write), .st_reg_idx(state_reg_idx),
            .st_reg_wdata({14'd0,state_written,state_flip,state_data})
        );

        rzgp_vram u_vram (
            .clk(clk), .rst(rst), .a_en(ram_read || (chip_state && state_vram_read)),
            .a_we(ram_write || (chip_state && state_vram_write)),
            .a_addr(state_vram ? state_addr : ram_addr), .a_wdata(state_vram ? state_data : ram_wdata),
            .a_rdata(gp_vram_q[g]), .a_sprite_write(),
            .t0_en(gp_present[g] && tile_read[g][0]), .t0_idx(tile_index[g][0]),
            .t0_pair(tile_pair[g][0]), .t0_valid(tile_valid[g][0]),
            .t1_en(gp_present[g] && tile_read[g][1]), .t1_idx(tile_index[g][1]),
            .t1_pair(tile_pair[g][1]), .t1_valid(tile_valid[g][1]),
            .t2_en(gp_present[g] && tile_read[g][2]), .t2_idx(tile_index[g][2]),
            .t2_pair(tile_pair[g][2]), .t2_valid(tile_valid[g][2]),
            .s_en(gp_present[g] && object_read[g]), .s_entry(object_index[g]),
            .s_data(object_entry[g]), .s_valid(object_valid[g])
        );
    end endgenerate
endmodule
`default_nettype wire

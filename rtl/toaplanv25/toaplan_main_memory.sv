// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// Non-GP 68000 map; program-ROM reads go to the fetch unit, not here.
module toaplan_main_memory (
    input  wire logic        clk, rst,
    input  var toaplan_profiles::board_t board_id,
    input  wire logic        req_valid, req_write,
    output logic        req_ready,
    input  wire logic [23:0] req_addr,
    input  wire logic [15:0] req_data,
    input  wire logic [1:0]  req_lanes,
    output logic        rsp_valid,
    input  wire logic        rsp_ready,
    output logic [15:0] rsp_data,

    input  wire logic [7:0]  player1, player2, player3, system_inputs,
    input  wire logic [15:0] vdp_count,
    input  wire logic        cpu_as,
    input  wire logic [23:1] cpu_eab,
    input  wire logic        peripheral_reset,
    output logic [3:0]  coin_control,
    output logic        sound_release,

    input  wire logic        palette_read,
    input  wire logic [10:0] palette_addr,
    output logic [15:0] palette_word,
    input wire logic [10:0] seat_b_addr,
    output logic [15:0] seat_b_word,

    output logic        text_access,
    input  wire logic [15:0] text_word,

    input  wire logic        sound_valid, sound_write,
    output logic        sound_ready,
    input  wire logic [14:0] sound_addr,
    input  wire logic [7:0]  sound_wdata,
    output logic        sound_read_valid,
    output logic [7:0]  sound_rdata,

    input  wire logic        work_service_req, work_service_write, work_service_owns,
    input  wire logic [14:0] work_service_addr,
    input  wire logic [15:0] work_service_data,
    input  wire logic [1:0]  work_service_lanes,
    output logic        work_service_ready, work_service_done, cpu_work_written,
    output logic [15:0] work_service_q,
    output logic [14:0] cpu_work_word,

    input  wire logic        state_owns, state_req, state_write,
    input  wire logic [1:0]  state_bank,
    input  wire logic [14:0] state_addr,
    input  wire logic [15:0] state_data,
    output logic        state_ready, state_done,
    output logic [15:0] state_q
);
    import toaplan_profiles::*;
    wire mapped = supported(board_id);
    main_select_t sel;
    assign sel = main_select(board_id,req_addr,req_lanes[0]);
    wire work_sel = sel.work_ram;
    wire shared_sel = sel.shared;
    wire palette_sel = sel.palette;
    wire text_sel = sel.text;

    typedef enum logic [2:0] {IDLE, WORK, SHARED, PALETTE, IO, TEXT} reply_t;
    reply_t reply;
    wire idle = !rst && reply==IDLE;
    wire [14:0] shared_addr = sel.shared_addr;
    wire sound_conflict = sound_valid && shared_sel && shared_addr==sound_addr &&
                          (sound_write || req_write);
    wire accept = req_valid && req_ready;
    // Text windows never select shared RAM, so its wait cannot stall this port.
    assign text_access = idle && !state_owns && req_valid && text_sel;
    // Work RAM and palette ports exclude the shared-RAM wait.
    wire work_en = idle && !state_owns && req_valid && work_sel;
    wire palette_en = idle && !state_owns && req_valid && palette_sel;
    wire shared_en = idle && !state_owns && req_valid && shared_sel && !sound_conflict;
    wire [14:0] work_addr = req_addr[15:1];
    wire [10:0] color_addr = req_addr[11:1];
    logic [15:0] work_q, color_q, io_q;
    logic [7:0] shared_q;
    // The raster port latches from the CPU's own AS and address; the read returns that word.
    wire [15:0] raster_word;
    toaplan_raster_port raster (
        .clk(clk),.rst(rst),.sel(mapped && cpu_as && cpu_eab==raster_port(board_id)),.vdp_count(vdp_count),
        .word(raster_word)
    );

    // The coordinator grants ownership only after both CPUs have stopped.
    // Also check the local reply and sound strobe before borrowing RAM ports.
    wire state_access = state_req && state_ready;
    wire state_work = state_access && state_bank==2'd0;
    wire state_shared = state_access && state_bank==2'd1;
    wire state_palette = state_access && state_bank==2'd2;
    wire state_control = state_access && state_bank==2'd3;
    wire [14:0] shared_port_addr = state_shared ? state_addr : shared_addr;
    wire [7:0] shared_port_data = state_shared ? state_data[7:0] : req_data[7:0];
    wire shared_port_write = (shared_en && req_write) || (state_shared && state_write);
    wire shared_port_read = (shared_en && !req_write) || (state_shared && !state_write);
    wire [10:0] palette_port_addr = state_palette ? state_addr[10:0] : color_addr;
    wire [15:0] palette_port_data = state_palette ? state_data : req_data;
    wire [1:0] palette_port_lanes = state_palette ? 2'b11 : req_lanes;
    wire palette_port_write = state_palette ? state_write : req_write;
    wire work_port_ready;
    logic [1:0] state_reply;
    assign req_ready = idle && !state_owns && !sound_conflict;
    assign state_ready = idle && state_owns && !sound_valid;
    assign work_service_ready = work_port_ready && !state_owns;
    assign state_q = state_reply==2'd0 ? work_service_q :
                     state_reply==2'd1 ? {8'd0,shared_q} :
                     state_reply==2'd2 ? color_q : {15'd0,sound_release};
    always_ff @(posedge clk) begin
        work_service_done <= work_service_req && work_service_ready;
        state_done <= state_access;
        if (state_access) state_reply <= state_bank;
    end
    wire [15:0] color_b;
    wire second = board_id==DT7 && req_addr[19];
    logic second_reply;
    always_ff @(posedge clk) if (accept) second_reply <= second;
    assign rsp_valid = !rst && reply!=IDLE;
    always_comb begin
        case (reply)
            WORK: rsp_data = work_q;
            SHARED: rsp_data = {8'hff,shared_q};
            PALETTE: rsp_data = second_reply ? color_b : color_q;
            TEXT: rsp_data = text_word;
            default: rsp_data = io_q;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) reply <= IDLE;
        else if (accept) begin
            if (work_sel) reply <= WORK;
            else if (shared_sel) reply <= SHARED;
            else if (palette_sel) reply <= PALETTE;
            else if (text_sel) reply <= TEXT;
            else reply <= IO;
        end else if (rsp_valid && rsp_ready) reply <= IDLE;
    end

    toaplan_main_io ports (
        .clk(clk),.rst(rst),.peripheral_reset(peripheral_reset),.board_id(board_id),
        .accept(accept),.wr(req_write),.low_lane(req_lanes[0]),.high_lane(req_lanes[1]),.bit15(req_data[15]),.addr(req_addr),.data(req_data[7:0]),
        .player1(player1),.player2(player2),.player3(player3),.system_inputs(system_inputs),.raster_word(raster_word),
        .restore(state_control && state_write),.saved_release(state_data[0]),
        .q(io_q),.coin_control(coin_control),.sound_release(sound_release)
    );

    // V25 fixed-wait modes have a real read deadline. A simultaneous shared
    // address conflict with a writer stalls the 68k, which can wait on DTACK.
    // Keep RAM data outside the reset network.
    assign sound_ready = !rst;
    always_ff @(posedge clk)
        sound_read_valid <= sound_valid && sound_ready && !sound_write;
    always_ff @(posedge clk) begin
        cpu_work_written <= !rst && work_en && req_write;
        if (work_en && req_write) cpu_work_word <= work_addr;
    end

    toaplan_work_ram work_ram (
        .clk(clk),.rst(rst),.cpu_en(work_en),.cpu_write(req_write),
        .cpu_addr(work_addr),.cpu_data(req_data),.cpu_lanes(req_lanes),.cpu_q(work_q),
        .service_req(state_owns ? state_work : work_service_req),
        .service_write(state_owns ? state_write : work_service_write),.service_owns(work_service_owns || state_owns),
        .service_addr(state_owns ? state_addr : work_service_addr),.service_data(state_owns ? state_data : work_service_data),
        .service_lanes(state_owns ? 2'b11 : work_service_lanes),
        .service_ready(work_port_ready),.service_done(),.service_q(work_service_q)
    );
    toaplan_shared_ram shared_store (
        .clk(clk),.main_read(shared_port_read),.main_write(shared_port_write),
        .main_addr(shared_port_addr),.main_data(shared_port_data),.main_q(shared_q),
        .sound_en(sound_valid && sound_ready),.sound_write(sound_write),
        .sound_addr(sound_addr),.sound_wdata(sound_wdata),.sound_rdata(sound_rdata)
    );
    toaplan_palette_ram seat_b (
        .clk(clk),.en(palette_en && second),.wr(req_write),
        .addr(req_addr[11:1]),.data(req_data),.lanes(req_lanes),.q(color_b),
        .pixel_read(!rst && palette_read && board_id==DT7),.pixel_addr(seat_b_addr),.pixel_q(seat_b_word)
    );
    toaplan_palette_ram colors (
        .clk(clk),.en((palette_en && !second) || state_palette),.wr(palette_port_write),
        .addr(palette_port_addr),.data(palette_port_data),.lanes(palette_port_lanes),.q(color_q),
        .pixel_read(!rst && palette_read),.pixel_addr(palette_addr),.pixel_q(palette_word)
    );
endmodule
`default_nettype wire

// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// Both 68000s hold their address until the registered reply is accepted.
// One RAM port arbitrates the two processors. Scanout owns the other port.
module toaplan_dt7_link (
    input wire logic clk, rst, sub_reset, pause_request, sync_hold, irq4,
    output logic safe, paused,
    input wire logic inval, dst, busy,
    input wire logic [15:0] rom_bus,
    output logic rd, sweeping,
    output logic [17:0] rom_addr,

    input wire logic valid, wr, pop,
    input wire logic [23:0] addr,
    input wire logic [15:0] data,
    input wire logic [1:0] lanes,
    output logic ready, response,
    output logic [15:0] reply,

    input wire logic video_en,
    input wire logic [14:0] video_addr,
    output logic [15:0] video_q
);
    wire sub_req, sub_wr, sub_pop, sub_ready, addr_valid, bus_write;
    logic sub_response;
    wire [23:0] sub_addr;
    wire [15:0] sub_data, program_word;
    wire [1:0] sub_lanes;
    wire [23:1] eab;
    wire hit, stall;
    // Quartus 17 treats a package constant in a port expression as an implicit net.
    localparam toaplan_profiles::board_t ROAD_BOARD = toaplan_profiles::DT7;
    toaplan_main_bus #(.SECONDARY(1'b1)) road (
        .clk(clk),.rst(sub_reset),.pause_request(pause_request),.paused(paused),
        .sync_hold(sync_hold),.pause_safe(safe),.board_id(ROAD_BOARD),
        .ipl_n({!irq4,2'b11}),.iack(),.peripheral_reset(),
        .req_write(sub_wr),.req_addr(sub_addr),.req_data(sub_data),.req_lanes(sub_lanes),
        .gp_req_valid(),.gp_req_ready(1'b0),.gp_rsp_valid(1'b0),.gp_rsp_ready(),.gp_rsp_data('0),
        .mem_req_valid(sub_req),.mem_req_ready(sub_ready),.mem_rsp_valid(sub_response),
        .mem_rsp_ready(sub_pop),.mem_rsp_data(sub_addr[23:16]==8'h50 ? reply : 16'hffff),
        .cpu_addr_valid(addr_valid),.cpu_bus_write(bus_write),.cpu_as(),.cpu_eab(eab),
        .rom_ready(hit),.rom_hold(stall),.rom_data(program_word),
        .v25_hold_req(),.v25_ack(1'b0),.v25_busy(1'b0),
        .state_start(1'b0),.state_resume(1'b0),.state_index('0),.capture_request(1'b0),
        .restore_valid(1'b0),.restore_word('0),.state_held(),.state_busy(),.state_fault(),
        .capture_valid(),.restore_ready(),.capture_word(),.probe()
    );

    // A19 is absent on the sub ROM. The road renderer reads the upper alias.
    t2_prog_fetch road_rom (
        .clk(clk),.rst(sub_reset),.inval(inval),.busy(sweeping),.addr_valid(addr_valid),
        .eab({eab[23:20],1'b0,eab[18:1]}),.rw_n(!bus_write),.rom_rd(),
        .rom_ready(hit),.rom_data(program_word),.rom_hold(stall),
        .s0_rd(rd),.s0_addr(rom_addr),.s0_dst(dst),.s0_busy(busy),.s0_rdata(rom_bus),
        .n_miss(),.st_load(1'b0),.st_in('0),.st_out()
    );

    logic prefer_sub;
    wire idle = !rst && !response && !sub_response;
    assign sub_ready = idle && !sub_reset && (!valid || prefer_sub);
    assign ready = idle && (sub_reset || !sub_req || !prefer_sub);
    wire take_sub = sub_req && sub_ready;
    wire take_main = valid && ready;
    always_ff @(posedge clk) begin
        if (rst) begin
            response <= 0;
            prefer_sub <= 0;
        end else begin
            if (pop) response <= 0;
            if (take_main) response <= 1;
            if (take_main || take_sub) prefer_sub <= take_main;
        end
        if (sub_reset || sub_pop) sub_response <= 0;
        else if (take_sub) sub_response <= 1;
    end
    toaplan_work_ram link_ram (
        .clk(clk),.rst(rst),.cpu_en(take_main || (take_sub && sub_addr[23:16]==8'h50)),
        .cpu_write(take_sub ? sub_wr : wr),.cpu_addr(take_sub ? sub_addr[15:1] : addr[15:1]),
        .cpu_data(take_sub ? sub_data : data),.cpu_lanes(take_sub ? sub_lanes : lanes),.cpu_q(reply),
        .service_req(video_en),.service_addr(video_addr),.service_q(video_q),
        .service_write(1'b0),.service_owns(1'b0),.service_data('0),.service_lanes('0),
        .service_ready(),.service_done()
    );
endmodule
`default_nettype wire

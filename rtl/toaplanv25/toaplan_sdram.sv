// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
module toaplan_sdram #(
    parameter int INIT_PAUSE=20000,
    parameter int CAP_DELAY=1
) (
    input  wire logic                 clk, rst, run, has_oki, dt7,
    input  wire logic                 refresh_sync,   // each raster frame start: restart the refresh count
    input  wire logic                 preload, preload_write,
    input  wire logic [25:0]          preload_addr,
    input  wire logic [15:0]          preload_data,
    output logic                 initialized, preload_busy,
    // Slot 0 for the fetch unit: a four-word line, the requested word first, then wrap order.
    output logic                 fetch_inval,
    input  wire logic                 s0_rd,
    input  wire logic [17:0]          s0_addr,
    output logic                 s0_dst, s0_busy,
    output logic [15:0]          s0_rdata,
    input  wire logic                 sub_rd,
    input  wire logic [17:0]          sub_addr, oki_b_addr,
    output logic                 sub_dst, sub_busy, oki_b_ok,
    output logic [7:0]           oki_b_data,
    input wire [1:0][1:0] gfx_plane,
    input  wire logic [3:0]           gfx_request,
    output logic [3:0]           gfx_ready,
    input  wire logic [3:0][21:0]     gfx_addr,
    input  wire logic [3:0][7:0]      gfx_tag,
    output logic [3:0]           gfx_response,
    input  wire logic [3:0]           gfx_consume,
    output logic [3:0][31:0]     gfx_data,
    output logic [3:0][7:0]      gfx_response_tag,
    input  wire logic [17:0]          oki_addr,
    output logic [7:0]           oki_data,
    output logic                 oki_ok,
    output logic [12:0]          sdram_a,
    output logic [1:0]           sdram_ba,
    output logic                 sdram_cs, sdram_ras, sdram_cas, sdram_we,
    output logic                 sdram_dqml, sdram_dqmh, sdram_cke,
    inout  wire [15:0]           sdram_dq
);
    import toaplan_rom_pkg::*;
    // One refresh per chip each 500 clocks (6.17 us at 81 MHz), including during long downloads;
    // restarted at each raster frame start, so every boot and every frame sees the same refresh phase,
    // no refresh is in flight at the release, and a frame-boundary save state holds no refresh phase.
    logic [8:0] refresh_count;
    wire refresh = refresh_count==9'd499;
    always_ff @(posedge clk) begin
        if (rst || !initialized || refresh || refresh_sync) refresh_count <= 9'd0;
        else refresh_count <= refresh_count+9'd1;
    end
    wire io_reset = rst || !run || !initialized || preload;
    // Program fetch lines go stale only with the memory itself: cold reset, initialisation, a download.
    assign fetch_inval = rst || !initialized || preload;
    wire [7:0] slot_read, slot_busy;
    wire [1:0][15:0] slot_oki;
    wire [3:0][63:0] slot_gfx;
    wire [3:0][22:0] gfx_slot_addr;
    wire [7:0] slot_done;
    wire [11:0] slot_dst;
    assign slot_read[6] = sub_rd && dt7;
    assign sub_busy = slot_busy[6];
    assign sub_dst = slot_dst[2];
    assign slot_read[0] = s0_rd;
    assign s0_dst = slot_dst[0];
    assign s0_busy = slot_busy[0];
    genvar g;
    // Slots 4/5 serve sprites, 6/7 serve tiles. The low bit selects the GP.
    generate for (g=0; g<4; g=g+1) begin : graphics
        wire [1:0] stream = g<2 ? 2'd0 : gfx_plane[g%2];
        toaplan_gfx_slot fetch (
            .stream(stream),.address(gfx_addr[g]),.slot_address(gfx_slot_addr[g]),
            .clk(clk),.rst(io_reset),.request(gfx_request[g]),.ready(gfx_ready[g]),.req_tag(gfx_tag[g]),
            .response(gfx_response[g]),.consume(gfx_consume[g]),.rsp_tag(gfx_response_tag[g]),.data(gfx_data[g]),
            .slot_read(slot_read[2+g]),.slot_busy(slot_busy[2+g]),.slot_done(slot_done[2+g]),.slot_data(slot_gfx[g])
        );
    end endgenerate

    // Independent address latches let each OKI advance at its own rate.
    generate for (g=0; g<2; g=g+1) begin : adpcm
        localparam int chip = g;
        localparam int SLOT = chip==0 ? 1 : 7;
        wire [17:0] address = chip==0 ? oki_addr : oki_b_addr;
        wire hit;
        wire [7:0] value;
        if (chip==0) begin
            assign oki_data = value;
            assign oki_ok = hit;
        end else begin
            assign oki_b_data = value;
            assign oki_b_ok = hit;
        end
        logic [16:0] oki_requested, oki_cached;
        logic [15:0] oki_word;
        logic oki_valid;
        wire oki_response;
        wire [15:0] oki_reply;
        wire oki_reset = io_reset || !(chip==0 ? has_oki : dt7);
        assign hit = !oki_reset && oki_valid && address[17:1]==oki_cached;
        assign value = address[0] ? oki_word[15:8] : oki_word[7:0];
        always_ff @(posedge clk) begin
            if (oki_reset) oki_valid <= 1'b0;
            else begin
                if (slot_read[SLOT]) oki_requested <= address[17:1];
                if (oki_response) begin
                    oki_cached <= oki_requested;
                    oki_word <= oki_reply;
                    oki_valid <= 1'b1;
                end
            end
        end
        toaplan_rom_slot #(.TAG_WIDTH(1)) samples (
            .clk(clk),.rst(oki_reset),.request(!hit),.ready(),.req_tag(1'b0),
            .response(oki_response),.consume(1'b1),.rsp_tag(),.data(oki_reply),
            .slot_read(slot_read[SLOT]),.slot_busy(slot_busy[SLOT]),.slot_done(slot_done[SLOT]),.slot_data(slot_oki[chip])
        );

    end endgenerate

    // The upstream F95 schedule is used unchanged on the slower 81 MHz
    // physical clock. Eight ROM clients occupy two mirror pairs on chip zero.
    ikautil_sdram #(
        .FREQ(95),.BL0(4),.BL1(4),.DQM_SHARED(1),.RFSHCNT(1),.INIT_PAUSE(INIT_PAUSE),.CAP_DELAY(CAP_DELAY),
        .W7_LA(1),                          // the issue stage from t2_sdram_la's exact lookahead registers (Toaplan2 P11)
        .SLOT0_DW(64),.SLOT1_DW(16),.SLOT4_DW(64),.SLOT5_DW(64),.SLOT6_DW(64),.SLOT7_DW(64),
        .SLOT0_SA(23'd0),.SLOT1_SA(OKI_BASE[22:0]),.SLOT4_SA(GP0_BASE[22:0]),.SLOT5_SA(GP1_BASE[22:0]),
        .SLOT6_SA(GP0_BASE[22:0]),.SLOT7_SA(GP1_BASE[22:0]),
        .SLOT2_DW(64),.SLOT2_SA(SUB_BASE[22:0]),
        .SLOT3_DW(16),.SLOT3_SA(OKI_BASE[22:0]),
        .SLOT8_EN(0),.SLOT9_EN(0),.SLOT10_EN(0),.SLOT11_EN(0)
    ) ram (
        .i_CLK(clk),.i_RST_n(!rst),.i_RFSH(refresh),.o_INIT_DONE(initialized),
        .i_PRELOAD(preload),.i_PRELOAD_A(preload_addr),.i_PRELOAD_DI(preload_data),
        .i_PRELOAD_WR(preload_write),.i_PRELOAD_RD(1'b0),.o_PRELOAD_BUSY(preload_busy),
        .o_PRELOAD_DO(),.o_RDATA(s0_rdata),
        .o_SLOT0_DST(slot_dst[0]),.o_SLOT1_DST(slot_dst[1]),.o_SLOT2_DST(slot_dst[2]),.o_SLOT3_DST(slot_dst[3]),
        .o_SLOT4_DST(slot_dst[4]),.o_SLOT5_DST(slot_dst[5]),.o_SLOT6_DST(slot_dst[6]),.o_SLOT7_DST(slot_dst[7]),
        .o_SLOT8_DST(slot_dst[8]),.o_SLOT9_DST(slot_dst[9]),.o_SLOT10_DST(slot_dst[10]),.o_SLOT11_DST(slot_dst[11]),
        .i_SLOT0_A({5'd0,s0_addr}),.i_SLOT0_RD(slot_read[0]),.o_SLOT0_BUSY(slot_busy[0]),
        .o_SLOT0_RDY(slot_done[0]),.o_SLOT0_DO(),
        .i_SLOT1_A({6'd0,oki_addr[17:1]}),.i_SLOT1_RD(slot_read[1]),.o_SLOT1_BUSY(slot_busy[1]),
        .o_SLOT1_RDY(slot_done[1]),.o_SLOT1_DO(slot_oki[0]),
        .i_SLOT4_A(gfx_slot_addr[0]),.i_SLOT4_RD(slot_read[2]),.o_SLOT4_BUSY(slot_busy[2]),
        .o_SLOT4_RDY(slot_done[2]),.o_SLOT4_DO(slot_gfx[0]),
        .i_SLOT5_A(gfx_slot_addr[1]),.i_SLOT5_RD(slot_read[3]),.o_SLOT5_BUSY(slot_busy[3]),
        .o_SLOT5_RDY(slot_done[3]),.o_SLOT5_DO(slot_gfx[1]),
        .i_SLOT2_A({5'd0,sub_addr}),.i_SLOT2_RD(slot_read[6]),.o_SLOT2_BUSY(slot_busy[6]),
        .o_SLOT2_RDY(slot_done[6]),.o_SLOT2_DO(),
        .i_SLOT3_A({6'd0,oki_b_addr[17:1]}),.i_SLOT3_RD(slot_read[7]),.o_SLOT3_BUSY(slot_busy[7]),
        .o_SLOT3_RDY(slot_done[7]),.o_SLOT3_DO(slot_oki[1]),
        .i_SLOT6_A(gfx_slot_addr[2]),.i_SLOT6_RD(slot_read[4]),.o_SLOT6_BUSY(slot_busy[4]),
        .o_SLOT6_RDY(slot_done[4]),.o_SLOT6_DO(slot_gfx[2]),
        .i_SLOT7_A(gfx_slot_addr[3]),.i_SLOT7_RD(slot_read[5]),.o_SLOT7_BUSY(slot_busy[5]),
        .o_SLOT7_RDY(slot_done[5]),.o_SLOT7_DO(slot_gfx[3]),
        .o_SLOT8_BUSY(),.o_SLOT8_RDY(),.o_SLOT8_DO(),.o_SLOT9_BUSY(),.o_SLOT9_RDY(),.o_SLOT9_DO(),
        .o_SLOT10_BUSY(),.o_SLOT10_RDY(),.o_SLOT10_DO(),.o_SLOT11_BUSY(),.o_SLOT11_RDY(),.o_SLOT11_DO(),
        .i_SLOT8_A(23'd0),.i_SLOT8_RD(1'b0),.i_SLOT8_WR(1'b0),.i_SLOT8_DI(16'd0),
        .i_SLOT9_A(23'd0),.i_SLOT9_RD(1'b0),.i_SLOT9_WR(1'b0),.i_SLOT9_DI(16'd0),
        .i_SLOT10_A(23'd0),.i_SLOT10_RD(1'b0),.i_SLOT10_WR(1'b0),.i_SLOT10_DI(16'd0),
        .i_SLOT11_A(23'd0),.i_SLOT11_RD(1'b0),.i_SLOT11_WR(1'b0),.i_SLOT11_DI(16'd0),
        .io_SDRAM_DQ(sdram_dq),.o_SDRAM_A(sdram_a),.o_SDRAM_BA(sdram_ba),.o_SDRAM_nCS(sdram_cs),
        .o_SDRAM_nRAS(sdram_ras),.o_SDRAM_nCAS(sdram_cas),.o_SDRAM_nWE(sdram_we),
        .o_SDRAM_DQML(sdram_dqml),.o_SDRAM_DQMH(sdram_dqmh),.o_SDRAM_CKE(sdram_cke)
    );
endmodule
`default_nettype wire

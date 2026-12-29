// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
module toaplan_audio #(parameter bit STATE_SERVICE=1'b0) (
    input  wire logic               clk, rst, pause_request,
    output logic               paused, pause_safe,
    input  wire logic               has_oki, oki_dogyuun, oki_1mhz, oki_dt7,
    input  wire logic               ym_write, ym_a0, oki_write,
    input  wire logic [7:0]         data,
    output logic [7:0]         ym_status, oki_status,
    output logic [17:0]        oki_rom_addr,
    input  wire logic [7:0]         oki_rom_data,
    input  wire logic               oki_rom_ok,
    output logic signed [15:0] mono,
    output logic               sample,
    output logic               ym_overrun,
    input  wire logic               state_owns, capture_request, restore_valid,
    input  wire logic [5:0]         state_index,
    input  wire logic [63:0]        restore_word,
    output logic               capture_valid, restore_ready,
    output logic [63:0]        capture_word,
    output logic               probe_oki_sample, probe_ym_sample
);
    wire rebuilding, state_restart, replay_valid;
    wire [8:0] replay_payload;
    wire [1:0] timer_overlay;
    wire reset_chips = rst || state_restart;
    wire device_run = !paused || rebuilding;
    logic [4:0] ym_div;
    wire ym_tick = device_run && ym_div==5'd23;
    always_ff @(posedge clk) begin
        if (reset_chips || ym_tick) ym_div <= 5'd0;
        else if (restore_ready && state_index==6'd29) ym_div <= restore_word[58:54];
        else if (device_run) ym_div <= ym_div+5'd1;
    end

    wire [7:0] ym_raw;
    logic [6:0] ym_warm;
    logic ym_reset=1'b1, ym_ready=1'b0;
    always_ff @(posedge clk) begin
        if (reset_chips) begin
            ym_warm <= 7'd0;
            ym_reset <= 1'b1;
            ym_ready <= 1'b0;
        end else if (ym_tick && !ym_ready) begin
            ym_warm <= ym_warm+7'd1;
            if (ym_warm==7'd63) ym_reset <= 1'b0;
            if (ym_warm==7'd71) ym_ready <= 1'b1;
        end
    end

    // Live writes are the V25's single accepted bus strobe. Only pause
    // and state replay need a guard until IKAOPM has sampled the byte.
    logic [2:0] ym_hold;
    wire ym_idle = ym_ready && ym_hold==0 && !ym_raw[7];
    wire issue = !reset_chips && device_run && (rebuilding ? replay_valid && ym_idle : ym_write);
    wire [8:0] ym_payload = rebuilding ? replay_payload : {ym_a0,data};
    assign ym_status = {!ym_ready || ym_raw[7],ym_raw[6:2],ym_raw[1:0] | timer_overlay};
    always_ff @(posedge clk) begin
        if (reset_chips) begin
            ym_hold <= 3'd0;
            if (rst) ym_overrun <= 1'b0;
        end else begin
            if (issue) ym_hold <= 3'd6;
            else if (ym_tick && ym_hold!=0) ym_hold <= ym_hold-3'd1;
            if (ym_write && !rebuilding && (!ym_idle || paused)) ym_overrun <= 1'b1;
        end
    end

    assign pause_safe = ym_hold==0 && !ym_raw[7] && !ym_write && !oki_write;
    always_ff @(posedge clk) begin
        if (rst || !pause_request) paused <= 1'b0;
        else if (pause_safe) paused <= 1'b1;
    end

    wire ym_sample;
    assign probe_ym_sample = ym_sample;
    wire signed [15:0] ym_left, ym_right;
    IKAOPM #(.FULLY_SYNCHRONOUS(1),.FAST_RESET(1),.USE_BRAM(1)) opm (
        .i_EMUCLK(clk),.i_phiM_PCEN_n(!ym_tick),.i_IC_n(!ym_reset),.o_phi1(),
        .i_CS_n(1'b0),.i_RD_n(1'b1),.i_WR_n(!issue),.i_A0(ym_payload[8]),
        .i_D(ym_payload[7:0]),.o_D(ym_raw),.o_D_OE(),.o_CT2(),.o_CT1(),.o_IRQ_n(),
        .o_SH1(),.o_SH2(),.o_SO(),.o_EMU_R_SAMPLE(),.o_EMU_L_SAMPLE(ym_sample),
        .o_EMU_R_EX(),.o_EMU_L_EX(),.o_EMU_R(ym_right),.o_EMU_L(ym_left)
    );

    logic [6:0] oki_phase;
    wire [7:0] oki_period = oki_dt7 ? 8'd72 : 8'd81;
    wire [7:0] oki_sum = {1'b0,oki_phase}+(oki_dt7 || oki_1mhz ? 8'd1 : 8'd4);
    logic [10:0] oki_dog_phase;
    wire [11:0] oki_dog_sum = {1'b0,oki_dog_phase}+12'd25;
    wire dog_tick = oki_dog_sum>=12'd1944; // 81 MHz * 25/1944 = 25 MHz / 24.
    // Hold ADPCM even during FM replay. The SDRAM cache refills the restored
    // address independently, before J8's first enabled clock on resume.
    wire oki_frozen, resume_busy, load_fraction;
    wire [10:0] restored_fraction;
    wire oki_tick = !paused && !resume_busy && has_oki && (oki_dogyuun ? dog_tick : oki_sum>=oki_period);
    wire oki_reset = rst || !has_oki;
    wire oki_ready = !oki_reset;
    always_ff @(posedge clk) begin
        if (oki_reset) begin
            oki_phase <= 7'd0;
            oki_dog_phase <= 11'd0;
        end else if (load_fraction) begin
            oki_phase <= restored_fraction[6:0];
            oki_dog_phase <= restored_fraction;
        end else if (!paused && !resume_busy) begin
            oki_phase <= oki_sum>=oki_period ? 7'(oki_sum-oki_period) : oki_sum[6:0];
            oki_dog_phase <= dog_tick ? 11'(oki_dog_sum-12'd1944) : oki_dog_sum[10:0];
        end
    end

    wire [7:0] oki_raw;
    wire signed [13:0] oki_pcm;
    wire oki_cpu_write = oki_write && oki_ready && !paused;
    wire oki_rd, oki_wr, oki_ack;
    wire [7:0] device;
    wire [15:0] slot;
    wire [31:0] rd_data, wr_data;
    assign oki_status = !has_oki ? 8'hff : !oki_ready ? 8'hf0 : oki_raw;
    jt6295 #(
        .INTERPOL(0),.SAMPLE(1),.RST_ALL(1),.PHRASE_END(2),
        .TRX_RESTART(1),.STATUS_SHEET(1),.TBL_ATOMIC(1)
    ) oki (
        .rst(oki_reset),.clk(clk),.cen(oki_tick),.ss(oki_dogyuun || oki_1mhz || oki_dt7),
        .wrn(!oki_cpu_write),.din(data),.dout(oki_raw),
        .rom_addr(oki_rom_addr),.rom_data(oki_rom_data),.rom_ok(oki_rom_ok),
        .sound(oki_pcm),.sample(probe_oki_sample),.late_start(),
        .state_freeze(paused),.state_frozen(oki_frozen),.rom_request(),.resume_busy(resume_busy),
        .auto_ss_rd(oki_rd),.auto_ss_wr(oki_wr),.auto_ss_data_in(wr_data),
        .auto_ss_device_idx(device),.auto_ss_state_idx(slot),.auto_ss_base_device_idx(8'd0),
        .auto_ss_data_out(rd_data),.auto_ss_ack(oki_ack)
    );

    generate if (STATE_SERVICE) begin : audio_state
        wire fm = state_index<6'd30;
        wire fm_valid, fm_ready, ad_valid, ad_ready;
        wire [63:0] fm_word, ad_word;
        assign capture_valid = fm_valid || ad_valid;
        assign restore_ready = fm_ready || ad_ready;
        assign capture_word = fm ? fm_word : ad_word;
        toaplan_state_audio history (
            .clk(clk),.rst(rst),.owned(state_owns && paused),
            .ym_write(issue && !rebuilding),.ym_data_port(ym_a0),.ym_data(data),.ym_div(ym_div),
            .timer_flags(ym_raw[1:0]),.timer_overlay(timer_overlay),
            .capture_request(fm && capture_request),.restore_valid(fm && restore_valid),.state_index(state_index[4:0]),
            .restore_word(restore_word),.capture_valid(fm_valid),.restore_ready(fm_ready),.capture_word(fm_word),
            .rebuilding(rebuilding),.restart(state_restart),.replay_valid(replay_valid),.replay_payload(replay_payload),
            .replay_take(issue),.ym_idle(ym_idle)
        );
        toaplan_state_oki voices (
            .clk(clk),.rst(rst),.owned(state_owns && paused && has_oki),.frozen(oki_frozen),
            .capture_request(!fm && capture_request),.restore_valid(!fm && restore_valid),
            .index(4'(state_index-6'd30)),.restore_word(restore_word),
            .capture_valid(ad_valid),.restore_ready(ad_ready),.capture_word(ad_word),
            .fraction(oki_dogyuun ? oki_dog_phase : {4'd0,oki_phase}),
            .set_fraction(load_fraction),.restored_fraction(restored_fraction),
            .rd(oki_rd),.wr(oki_wr),.device(device),.slot(slot),.wr_data(wr_data),
            .rd_data(rd_data),.ack(oki_ack)
        );
    end else begin : no_audio_state
        assign {capture_valid,restore_ready,capture_word,rebuilding,state_restart,replay_valid,replay_payload,
                oki_rd,oki_wr,device,slot,wr_data,load_fraction,restored_fraction,timer_overlay}='0;
    end endgenerate

    toaplan_output_stage output_stage (
        .clk(clk),.rst(ym_reset || rebuilding),.hold(paused),
        .ym_tick(ym_tick),.fm_pair(ym_sample),.left(ym_left),.right(ym_right),
        .adpcm(oki_ready ? oki_pcm : 14'sd0),.mono(mono),.sample(sample)
    );
endmodule
`default_nettype wire

// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
module emu (
    `include "sys/emu_ports.vh"
);
    assign ADC_BUS = 'z;
    assign USER_OUT = '1;
    assign {UART_RTS,UART_TXD,UART_DTR} = '0;
    assign {SD_SCK,SD_MOSI,SD_CS} = 'z;
    assign {BUTTONS,LED_DISK,LED_POWER} = '0;
    assign {VGA_F1,VGA_SL,VGA_SCALER,VGA_DISABLE} = '0;
    assign {HDMI_FREEZE,HDMI_BLACKOUT,HDMI_BOB_DEINT} = '0;
    assign AUDIO_S = 1'b1;
    assign AUDIO_MIX = 2'd0;

    wire clk, locked;
    toaplan_clock pll (.refclk(CLK_50M),.sys(clk),.sdram_pin(SDRAM_CLK),.locked(locked));
    logic [2:0] power_reset=3'b111;
    always_ff @(posedge clk) power_reset <= {power_reset[1:0],!locked};
    wire cold_reset = power_reset[2];

    `include "build_id.v"
`ifdef MISTER_FB
    localparam bit STATE_SERVICE=1'b1;
`else
    localparam bit STATE_SERVICE=1'b0;
`endif
    localparam CONF_STR = {
        "ToaplanV25;",
`ifdef MISTER_FB
        "SS3E000000:400000;",
`else
        ";",
`endif
        "P1,Video Settings;",
        "H5P1O[5:4],Rotate Screen,Yes,No,No (Flip);",
        "h5P1O[5:4],Rotate Screen,No,Yes,No (Flip);",
        "P1-;",
        "P1O[2],Scandoubler,Off,On;",
        "D7P1O[86],DT7 Monitor,Left,Right;",
`ifdef MISTER_FB
        "D8P1O[87],DT7 HDMI,One Monitor,Both Monitors;",
`endif
        "P1-;",
        "D1P1O[75:71],CRT H Offset,0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
        "D1P1O[80:76],CRT V Offset,0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
        "D6P1O[81],CRT Scale Enable,Off,On;",
        "D2P1O[85:82],CRT scale factor,0,+1,+2,+3,+4,+5,+6,+7,-8,-7,-6,-5,-4,-3,-2,-1;",
        "DIP;",
        "h0R[3],Test Switch;",
        "-;",
`ifdef MISTER_FB
        "D4O[65:64],Savestate Slot,1,2,3,4;",
        "D4O[66],Autoincrement Slot,Off,On;",
        "D4R[67],Save state (RAlt+F1-F4);",
        "D4R[68],Restore state (F1-F4);",
        "-;",
`endif
        "D3O[69],Autosave NVRAM,Off,On;",
        "D3T[70],Save NVRAM;",
        "-;",
        "R[0],Reset;",
`ifdef MISTER_FB
        // Keep hidden metadata after actions so Main's menu indices stay aligned.
        "I,Load=Up|Save=Down|Slot=Left/Right,",
        "Active Slot 1,Active Slot 2,Active Slot 3,Active Slot 4,",
        "Saved state 1,Restored state 1,Saved state 2,Restored state 2,",
        "Saved state 3,Restored state 3,Saved state 4,Restored state 4,Incompatible or empty state;",
`endif
        "J0,Shot,Bomb,-,Start,Coin,Pause,-,-,-,Savestates,2P Start;",
        "V,v",`BUILD_DATE
    };
    wire [127:0] status;
    wire [31:0] joy1, joy2, joy3;
    wire [10:0] ps2_key;
    wire [1:0] buttons;
    wire [21:0] gamma_bus;
    wire download, upload, wr, wait_hps, direct_video, forced_scandoubler, video_rotated;
    wire rom_wait, eeprom_wait;
    wire [15:0] index;
    wire [26:0] address;
    wire [7:0] data, upload_data;
    wire score_layout_valid, score_upload_request;
    wire state_claim, state_pause, state_start, state_resume, cpu_held, cpu_busy, state_fault;
    wire state_blank, state_info_req, state_slot_update, state_video_overflow;
    wire [7:0] state_info;
    wire [1:0] state_slot;
    wire [14:0] state_words, state_index;
    wire state_owns, state_capture, state_restore, state_valid, state_ready;
    wire [63:0] state_data, state_q;
    wire eep_state_hold, eep_state_capture, eep_state_restore, eep_state_valid, eep_state_ready;
    wire [4:0] eep_state_index;
    wire [63:0] eep_state_q;
    wire fixeight, knuckle, rotate, framebuffer, raster_frame_start;
    wire dt7, pair_mode, dt7_wait, dt7_upload;
    wire doubling, video_mode_change;
    wire want_double = forced_scandoubler || status[2];
    wire width_blocked = framebuffer || want_double;
    // Keep host file decode outside the CPUs' reset and bus response paths.
    (* preserve *) logic board_reset = 1'b1;
    wire state_media_ready = !board_reset && score_layout_valid && !dt7;
    assign wait_hps = rom_wait || eeprom_wait || dt7_wait;

    logic [127:0] status_feedback;
    always_comb begin
        status_feedback = status;
        status_feedback[65:64] = state_slot;
        // Main echoes this word back; don't reassert momentary OSD actions.
        {status_feedback[70],status_feedback[68:67],status_feedback[3],status_feedback[0]} = '0;
    end

    hps_io #(.CONF_STR(CONF_STR),.CONF_STR_BRAM(1)) hps (
        .clk_sys(clk),.HPS_BUS(HPS_BUS),.status(status),
        .status_in(status_feedback),.status_set(state_slot_update),
        .status_menumask({7'd0,!dt7 || direct_video,!dt7,width_blocked,knuckle,!state_media_ready || state_claim,
                          !(score_layout_valid || dt7),
                          width_blocked || !status[81],framebuffer,fixeight || dt7}),
        .buttons(buttons),
        .joystick_0(joy1),.joystick_1(joy2),.joystick_2(joy3),.ps2_key(ps2_key),
        .ioctl_download(download),.ioctl_index(index),.ioctl_addr(address),.ioctl_wr(wr),
        .ioctl_dout(data),.ioctl_wait(wait_hps),.ioctl_upload(upload),.ioctl_upload_req(score_upload_request || dt7_upload),
        .ioctl_upload_index(8'd2),.ioctl_din(upload_data),
        .gamma_bus(gamma_bus),.forced_scandoubler(forced_scandoubler),.direct_video(direct_video),
        .video_rotated(video_rotated),.new_vmode(video_mode_change),.info_req(state_info_req),.info(state_info)
    );
    logic [23:0] dips=24'h900000;
    always_ff @(posedge clk) begin
        if (cold_reset) dips <= 24'h900000;
        else if (wr && download && index==16'd254) begin
            case (address)
                27'd0: dips[7:0] <= data;
                27'd1: dips[15:8] <= data;
                27'd2: dips[23:16] <= data;
                default: ;
            endcase
        end
    end

    toaplan_profiles::board_t board_id;
    toaplan_profiles::features_t straps;
    assign dt7 = board_id==toaplan_profiles::DT7;
    assign straps = toaplan_profiles::features(board_id);
    assign fixeight = straps.fx_io;
    assign knuckle = straps.kb_io;
    wire loaded, load_fault, select_board, initialized, preload_busy, preload, preload_write;
    wire [25:0] preload_addr;
    wire [15:0] preload_data;
    toaplan_rom_loader loader (
        .clk(clk),.rst(cold_reset),.download(download),.wr(wr),.index(index),.address(address),.data(data),
        .wait_hps(rom_wait),.board_id(board_id),.ready(loaded),.fault(load_fault),.select_board(select_board),
        .mem_initialized(initialized),.mem_busy(preload_busy),.mem_preload(preload),.mem_write(preload_write),
        .mem_address(preload_addr),.mem_data(preload_data)
    );
    wire reset_sys;
    logic loaded_q=1'b0;
    always_ff @(posedge clk) loaded_q <= loaded;
    wire eeprom_load, eeprom_ready, eeprom_write, eeprom_busy, eeprom_modified, eeprom_inspect, eeprom_snapshot;
    wire [5:0] eeprom_addr, eeprom_inspect_addr;
    wire [15:0] eeprom_word, eeprom_inspect_word;
    wire [7:0] eeprom_upload_data;
    // Restart an in-progress upload if programming starts on the edge that freezes the device.
    logic frozen_program;
    always_ff @(posedge clk) frozen_program <= !cold_reset && eep_state_hold && eeprom_busy;
    toaplan_eeprom_file settings_file (
        .clk(clk),.cold_reset(cold_reset),.select_board(select_board),.enabled(fixeight),
        .held_in_reset(!loaded_q || reset_sys),.download(download),.upload(upload),.wr(wr),
        .index(index),.address(address),.data(data),.ready(eeprom_ready),.loading(eeprom_load),.wait_hps(eeprom_wait),
        .upload_data(eeprom_upload_data),.store_write(eeprom_write),.store_addr(eeprom_addr),.store_data(eeprom_word),
        .serial_busy(state_owns || (eeprom_busy && (!eep_state_hold || !frozen_program))),
        .inspect_read(eeprom_inspect),.inspect_addr(eeprom_inspect_addr),.snapshot_done(eeprom_snapshot),
        .inspect_data(eeprom_inspect_word)
    );
    // DT7 has a 256-word serial EEPROM. MRA index 3 holds the seed in
    // MAME byte order. A per-title NVRAM transfer at index 2 supersedes it.
    wire trial_ready, trial_loading, trial_write, trial_busy, trial_changed, trial_read;
    wire [7:0] trial_address, trial_inspect, trial_upload;
    wire [15:0] trial_word, trial_readback;
    toaplan_eeprom_file #(.ADDR_BITS(8),.LITTLE_ENDIAN(1'b1)) trial_file (
        .clk(clk),.cold_reset(cold_reset),.select_board(select_board),.enabled(dt7),
        .held_in_reset(!loaded_q || reset_sys),.download(download),.upload(upload),.wr(wr),
        .index(index),.address(address),.data(data),.ready(trial_ready),.loading(trial_loading),.wait_hps(dt7_wait),
        .upload_data(trial_upload),.store_write(trial_write),.store_addr(trial_address),.store_data(trial_word),
        .serial_busy(trial_busy),.inspect_read(trial_read),.inspect_addr(trial_inspect),.snapshot_done(),
        .inspect_data(trial_readback)
    );
    logic pending_save, last_osd, last_save;
    wire auto_save = status[69] && OSD_STATUS && !last_osd && pending_save;
    assign dt7_upload = dt7 && !board_reset && !download && !upload &&
                        (auto_save || (status[70] && !last_save));
    always_ff @(posedge clk) begin
        last_osd <= OSD_STATUS;
        last_save <= status[70];
        if (cold_reset || select_board || !dt7) pending_save <= 0;
        else if (trial_changed) pending_save <= 1;
        else if (upload && index==2 && !dt7_wait) pending_save <= 0;
    end
    wire sound_rom_load = knuckle && download && index==16'd4;
    logic sound_rom_load_q, sound_rom_ready, sound_rom_error;
    logic [15:0] sound_rom_count;
    wire sound_rom_byte = sound_rom_load && wr && address=={11'd0,sound_rom_count} && !sound_rom_count[15];
    always_ff @(posedge clk) begin
        sound_rom_load_q <= sound_rom_load;
        if (cold_reset || select_board) begin
            sound_rom_count <= 16'd0;
            sound_rom_ready <= 1'b0;
            sound_rom_error <= 1'b0;
        end else if (sound_rom_load) begin
            sound_rom_ready <= 1'b0;
            if (wr && !sound_rom_byte) sound_rom_error <= 1'b1;
            if (sound_rom_byte) sound_rom_count <= sound_rom_count+16'd1;
        end else if (sound_rom_load_q) begin
            sound_rom_ready <= sound_rom_count==16'h8000 && !sound_rom_error;
            sound_rom_count <= 16'd0;
            sound_rom_error <= 1'b0;
        end
    end
    wire [14:0] sound_rom_addr;
    wire [7:0] sound_rom_data;
    toaplan_sound_rom sound_program (
        .clk(clk),.loading(sound_rom_load),.write_byte(sound_rom_byte),
        .host_addr(address[14:0]),.read_addr(sound_rom_addr),.host_data(data),.read_data(sound_rom_data)
    );
    // Give the V25 its own driver without delaying either reset edge.
    (* preserve, dont_merge *) logic sound_reset = 1'b1;
    wire next_board_reset = !loaded || reset_sys || (fixeight && (!eeprom_ready || eeprom_load)) ||
                            (dt7 && (!trial_ready || trial_loading)) ||
                            (knuckle && (!sound_rom_ready || sound_rom_load));
    // Assert at once; release only as the free-running raster enters line 0, so every boot starts in phase,
    // and only after the program fetch unit's invalidation sweep.
    wire fetch_busy;
    wire board_release = board_reset && !next_board_reset && raster_frame_start && !fetch_busy;
    // Restart the SDRAM refresh count at every frame start: refreshes keep a fixed phase to the raster, none is in
    // flight at the release (the last lands 392 clocks before it on a held, clean frame), and a frame-boundary save
    // state carries no hidden refresh phase (the same form as Toaplan2's P10).
    wire refresh_sync = raster_frame_start;
    always_ff @(posedge clk) begin
        if (next_board_reset) {board_reset,sound_reset} <= 2'b11;
        else if (board_release) {board_reset,sound_reset} <= 2'b00;
    end
    wire eeprom_do, eeprom_cs, eeprom_sk, eeprom_di, text_fault;
    wire fx_do, trial_do;
    assign eeprom_do = dt7 ? trial_do : fx_do;
    toaplan_93c46 #(.ADDR_BITS(8)) trial_settings (
        .clk(clk),.cold_reset(cold_reset),.host_owns(trial_loading),.cs(eeprom_cs && dt7),.sk(eeprom_sk),.di(eeprom_di),
        .serial_out(trial_do),.busy(trial_busy),.modified(trial_changed),.host_read(1'b0),.host_write(trial_write),
        .host_addr(trial_address),.host_data(trial_word),.host_q(),
        .inspect_read(trial_read),.inspect_addr(trial_inspect),.inspect_q(trial_readback),
        .state_hold(1'b0),.capture_request(1'b0),.restore_valid(1'b0),.state_index('0),.restore_word('0),
        .capture_valid(),.restore_ready(),.capture_word()
    );
    toaplan_93c46 #(.STATE_SERVICE(STATE_SERVICE)) settings (
        .clk(clk),.cold_reset(cold_reset),.host_owns(eeprom_load),.cs(eeprom_cs && fixeight),.sk(eeprom_sk),.di(eeprom_di),
        .serial_out(fx_do),.busy(eeprom_busy),.modified(eeprom_modified),.host_read(1'b0),.host_write(eeprom_write),
        .host_addr(eeprom_addr),.host_data(eeprom_word),.host_q(),
        .inspect_read(eeprom_inspect),.inspect_addr(eeprom_inspect_addr),.inspect_q(eeprom_inspect_word),
        .state_hold(eep_state_hold),.capture_request(eep_state_capture),.restore_valid(eep_state_restore),
        .state_index(eep_state_index),.restore_word(state_data),.capture_valid(eep_state_valid),
        .restore_ready(eep_state_ready),.capture_word(eep_state_q)
    );
    // The two profile-specific labels share one field; only one is visible.
    wire [1:0] screen_mode = status[5:4]==2'd3 ? 2'd0 : status[5:4];
    assign rotate = !direct_video && (knuckle ? screen_mode==2'd1 : screen_mode==2'd0);
    wire screen_flip = !direct_video && screen_mode==2'd2;
    assign framebuffer = rotate || screen_flip || pair_mode;
    logic [21:0] service_hold;
    always_ff @(posedge clk) begin
        if (board_reset || !(fixeight || dt7)) service_hold <= '0;
        else if (status[3]) service_hold <= '1;
        else if (service_hold!=0) service_hold <= service_hold-1'b1;
    end
    wire [7:0] player1, player2, player3, system_inputs;
    wire [7:0] system_b;
    wire pause_button;
    logic pause_requested=1'b0, pause_prev=1'b0;
    wire board_paused;
    always_ff @(posedge clk) begin
        pause_prev <= pause_button;
        if (board_reset) pause_requested <= 1'b0;
        else if (pause_button && !pause_prev) pause_requested <= !pause_requested;
    end
    toaplan_controls controls (
        .clk(clk),.rst(board_reset),.board_id(board_id),
        .service_test(service_hold!=0),.ps2_key(ps2_key),.joy({joy3,joy2,joy1}),
        .player1(player1),.player2(player2),.player3(player3),.system_inputs(system_inputs),
        .system_b(system_b),.pause_button(pause_button)
    );
    // Program fetch: slot 0; every board reset starts a sweep as well as the memory's own resets.
    wire memory_inval, s0_rd, s0_dst, s0_busy;
    wire [17:0] s0_addr, oki_addr, sub_addr, oki_b_addr;
    wire sub_rd, sub_dst, sub_busy, oki_b_ok;
    wire [7:0] oki_b_data;
    wire [1:0][23:0] cabinet_rgb;
    localparam logic [25:0] CHAR_BASE = toaplan_rom_pkg::CHAR_BASE;
    wire font_wr = dt7 && preload_write && preload_addr[25:14]==CHAR_BASE[25:14];
    wire [15:0] s0_rdata;
    wire fetch_inval = memory_inval || (next_board_reset && !board_reset);
    wire [1:0][1:0] gfx_plane;
    wire [3:0] gfx_req,gfx_ready,gfx_rsp,gfx_pop;
    wire [3:0][21:0] gfx_addr;
    wire [3:0][7:0] gfx_tag,gfx_rsp_tag;
    wire [3:0][31:0] gfx_data;
    wire [7:0] oki_data;
    wire oki_ok;
    wire pixel_ce, hblank, vblank, raster_stub, raster_long, sound_fault, ym_overrun;
    wire [8:0] raster_x, raster_y;
    // Quartus 17 rejects a package constant inside a port-connection expression; compare here.
    wire raster_last_row = raster_y==toaplan_profiles::RASTER_LAST_Y;
    wire work_req, work_write, work_ready, work_done, cpu_work_written, score_hold;
    wire [14:0] work_addr, cpu_work_word, score_first_word, score_last_word;
    wire [15:0] work_data, work_q, score_offset;
    wire [1:0] work_lanes, score_query;
    wire [31:0] score_title;
    wire [2:0] score_ranges;
    wire [8:0] score_bytes, score_length;
    wire [7:0] score_first, score_last, score_upload_data, score_file_offset, score_read_data, score_capture_byte;
    wire score_start, score_restore, score_guard, score_busy, score_done, score_matched, score_capture;
    wire score_initialized;
    // Word 9 is the last 68000 word: IRQ4 is bit 63 and bits 62:16 are padding.
    // Bit 62 identifies files which remember whether this score table was ready.
    wire score_state_word = state_index==15'd9;
    wire [63:0] state_file_q = score_state_word ? {state_q[63],1'b1,score_initialized,state_q[60:0]} : state_q;
    wire score_reset = cold_reset || select_board;
    toaplan_score_layout score_layout (
        .clk(clk),.reset(cold_reset),.invalidate(select_board),
        .download(download && index==16'd5 && !loaded),.wr(wr),.board_id(board_id),
        .address(address),.data(data),.query(score_query),.valid(score_layout_valid),
        .title_id(score_title),.range_count(score_ranges),.score_bytes(score_bytes),
        .first_word(score_first_word),.last_word(score_last_word),.range_offset(score_offset),
        .range_length(score_length),.range_first(score_first),.range_last(score_last)
    );
    toaplan_score_file scores (
        .clk(clk),.reset(score_reset),.live(!board_reset),
        .restore_initialized(state_restore && state_ready && score_state_word && state_data[62]),
        .restored_initialized(state_data[61]),.initialized(score_initialized),
        .frame_start(pixel_ce && raster_x==9'd0 && raster_y==9'd240),.prefix_eeprom(fixeight),.scan_block(state_claim),
        .eeprom_modified(eeprom_modified),.eeprom_busy(eeprom_busy),
        .eeprom_snapshot(eeprom_snapshot),.eeprom_restore(eep_state_restore && eep_state_ready),
        .rx(download && index==16'd2 && board_reset),.tx(upload && index==16'd2),.wr(wr),
        .host_addr(address),.host_data(data),.upload_data(score_upload_data),
        .osd(OSD_STATUS),.autosave(status[69]),.save_command(status[70]),.upload_request(score_upload_request),
        .layout_valid(score_layout_valid),.title_id(score_title),.score_bytes(score_bytes),
        .changed_during_capture(cpu_work_written && cpu_work_word>=score_first_word && cpu_work_word<=score_last_word),
        .paused(board_paused),.hold_request(score_hold),.walk_start(score_start),.walk_restore(score_restore),
        .walk_check_guards(score_guard),.walk_done(score_done),.walk_matched(score_matched),
        .walk_offset(score_file_offset),.walk_data(score_read_data),.capture(score_capture),.capture_data(score_capture_byte)
    );
    assign upload_data = dt7 ? trial_upload : fixeight && address<27'd128 ? eeprom_upload_data : score_upload_data;
    toaplan_score_walk score_walk (
        .clk(clk),.reset(board_reset || !score_layout_valid),.start(score_start),
        .restore(score_restore),.layout_valid(score_layout_valid),.check_guards(score_guard),
        .range_count(score_ranges),.range_query(score_query),.range_offset(score_offset),
        .range_length(score_length),.range_first(score_first),.range_last(score_last),
        .busy(score_busy),.done(score_done),.matched(score_matched),.ram_req(work_req),.ram_write(work_write),
        .ram_addr(work_addr),.ram_lanes(work_lanes),.ram_data(work_data),
        .ram_ready(work_ready),.ram_done(work_done),.ram_q(work_q),
        .file_offset(score_file_offset),.file_data(score_read_data),.capture(score_capture),.capture_data(score_capture_byte)
    );
    wire [23:0] rgb;
    wire signed [15:0] mono;
    wire [1:0][14:0] video_fault;
`ifdef TOAPLAN_MONITOR
    // An optional monitor module can replay player 1 and system inputs.
    toaplan_probe_pkg::board_probe_t board_probe;
    wire [31:0] rec_settings;
    wire [15:0] rec_player;
    `TOAPLAN_MONITOR recorder (
        .clk(clk),.reset(cold_reset),.board_id(board_id),.probe(board_probe),
        .settings(rec_settings),.player(rec_player),.recording()
    );
    wire [7:0] board_player1 = rec_settings[1] ? rec_player[7:0] : player1;
    wire [7:0] board_system = rec_settings[1] ? rec_player[15:8] : system_inputs;
`else
    wire [7:0] board_player1 = player1;
    wire [7:0] board_system = system_inputs;
`endif
    toaplan_board #(.BOARD_STATE_SERVICE(STATE_SERVICE)) board (
        .clk(clk),.rst(board_reset),.sound_reset(sound_reset),.pause_request(pause_requested || score_hold || state_pause),
        .raster_rst(cold_reset),.frame_start(raster_frame_start),.paused(board_paused),.board_id(board_id),
        .cpu_state_start(state_start),.cpu_state_resume(state_resume),.cpu_state_index(4'd0),
        .cpu_state_capture(1'b0),.cpu_state_restore(1'b0),.cpu_state_data(64'd0),
        .cpu_state_held(cpu_held),.cpu_state_busy(cpu_busy),.cpu_state_fault(state_fault),
        .cpu_state_valid(),.cpu_state_ready(),.cpu_state_q(),
        .state_pause(state_pause),.stream_owns(state_owns),.stream_capture(state_capture),.stream_restore(state_restore),
        .stream_index(state_index),.stream_data(state_data),.stream_valid(state_valid),.stream_ready(state_ready),
        .stream_words(state_words),.stream_q(state_q),
        .eep_state_hold(eep_state_hold),.eep_state_capture(eep_state_capture),.eep_state_restore(eep_state_restore),
        .eep_state_index(eep_state_index),.eep_state_valid(eep_state_valid),.eep_state_ready(eep_state_ready),.eep_state_q(eep_state_q),
        .work_req(work_req),.work_write(work_write),.work_addr(work_addr),.work_data(work_data),.work_lanes(work_lanes),
        .work_ready(work_ready),.work_done(work_done),.work_q(work_q),
        .cpu_work_written(cpu_work_written),.cpu_work_word(cpu_work_word),
        .player1(board_player1),.player2(player2),.player3(player3),.system_inputs(board_system),.system_b(system_b),
        .seat(status[86]),.cabinet_rgb(cabinet_rgb),
        .font_wr(font_wr),.font_addr(preload_addr[13:0]),.font_data(preload_data),
        .eeprom_do(eeprom_do),.eeprom_cs(eeprom_cs),.eeprom_sk(eeprom_sk),.eeprom_di(eeprom_di),.text_fault(text_fault),
        .sound_rom_addr(sound_rom_addr),.sound_rom_data(sound_rom_data),
        .dip_a(dips[7:0]),.dip_b(dips[15:8]),.region(dips[23:16]),.pixel_ce(pixel_ce),.de(),.hs(),.vs(),
        .raster_stub(raster_stub),.raster_frame_long(raster_long),
        .hblank(hblank),.vblank(vblank),.rgb(rgb),.mono(mono),
        .x(raster_x),.y(raster_y),
        .fetch_inval(fetch_inval),.fetch_busy(fetch_busy),
        .sub_rd(sub_rd),.sub_addr(sub_addr),.sub_busy(sub_busy),.sub_dst(sub_dst),
        .oki_b_addr(oki_b_addr),.oki_b_ok(oki_b_ok),.oki_b_data(oki_b_data),
        .s0_rd(s0_rd),.s0_addr(s0_addr),.s0_dst(s0_dst),.s0_busy(s0_busy),.s0_rdata(s0_rdata),
        .gfx_plane(gfx_plane),.gfx_request(gfx_req),.gfx_ready(gfx_ready),.gfx_addr(gfx_addr),.gfx_tag(gfx_tag),.gfx_response(gfx_rsp),
        .gfx_consume(gfx_pop),.gfx_data(gfx_data),.gfx_response_tag(gfx_rsp_tag),.oki_addr(oki_addr),.oki_data(oki_data),.oki_ok(oki_ok),
        .tile_miss(),.object_miss(),.video_fault(video_fault),.sound_fault(sound_fault),.ym_overrun(ym_overrun)
`ifdef TOAPLAN_MONITOR
        ,.probe(board_probe)
`endif
    );
    toaplan_sdram storage (
        .clk(clk),.rst(cold_reset),.run(!board_reset),.dt7(dt7),.refresh_sync(refresh_sync),.has_oki(toaplan_profiles::has_oki(board_id)),
        .preload(preload),.preload_write(preload_write),.preload_addr(preload_addr),.preload_data(preload_data),
        .initialized(initialized),.preload_busy(preload_busy),.fetch_inval(memory_inval),
        .sub_rd(sub_rd),.sub_addr(sub_addr),.sub_busy(sub_busy),.sub_dst(sub_dst),
        .oki_b_addr(oki_b_addr),.oki_b_ok(oki_b_ok),.oki_b_data(oki_b_data),
        .s0_rd(s0_rd),.s0_addr(s0_addr),.s0_dst(s0_dst),.s0_busy(s0_busy),.s0_rdata(s0_rdata),.gfx_plane(gfx_plane),.gfx_request(gfx_req),.gfx_ready(gfx_ready),
        .gfx_addr(gfx_addr),.gfx_tag(gfx_tag),.gfx_response(gfx_rsp),.gfx_consume(gfx_pop),.gfx_data(gfx_data),
        .gfx_response_tag(gfx_rsp_tag),.oki_addr(oki_addr),.oki_data(oki_data),.oki_ok(oki_ok),
        .sdram_a(SDRAM_A),.sdram_ba(SDRAM_BA),.sdram_cs(SDRAM_nCS),.sdram_ras(SDRAM_nRAS),
        .sdram_cas(SDRAM_nCAS),.sdram_we(SDRAM_nWE),.sdram_dqml(SDRAM_DQML),.sdram_dqmh(SDRAM_DQMH),
        .sdram_cke(SDRAM_CKE),.sdram_dq(SDRAM_DQ)
    );
    toaplan_host_cdc host_cdc (
        .clk(clk),.refclk(CLK_50M),.reset_async(RESET),.reset_local(buttons[1] || status[0] || !loaded),
        .reset_sys(reset_sys),.led_status(download || load_fault || sound_fault || ym_overrun || text_fault ||
                                        (|video_fault) || state_fault || state_video_overflow),
        .led_ref(LED_USER)
    );
    logic signed [15:0] audio_out;
    always_ff @(posedge clk)
        audio_out <= (board_reset || pause_requested || board_paused || state_pause) ? 16'd0 : mono;
    assign AUDIO_L = audio_out;
    assign AUDIO_R = audio_out;

    // The board raster runs on the platform reset, so its syncs and blanks
    // stay continuous through loads and board resets; only the picture is held black.
    logic rgb_ce, idle_video=1'b1;
    always_ff @(posedge clk) begin
        idle_video <= board_reset;
        rgb_ce <= pixel_ce;
    end
    wire display_hs, display_vs, apply_mode;
    wire [3:0] width_step = !width_blocked && status[81] ? status[85:82] : 4'd0;
    wire [23:0] crt_rgb;
    wire crt_vblank;
    toaplan_crt_sync crt_position (
        .clk(clk),.rst(cold_reset),.pixel_ce(pixel_ce),.x(raster_x),.y(raster_y),
        .stub(raster_stub),.long_frame(raster_long),.direct_video(direct_video),
        .h_setting(framebuffer ? 5'd0 : status[75:71]),.v_setting(framebuffer ? 5'd0 : status[80:76]),
        .width_step(width_step),.want_double(want_double),.doubling(doubling),
        .hs(display_hs),.vs(display_vs),.new_vmode(video_mode_change),.apply_mode(apply_mode)
    );
    toaplan_crt_width crt_size (
        .clk(clk),.rst(cold_reset),.pixel_ce(pixel_ce),.x(raster_x),.y(raster_y),
        .width_step(width_step),.v_setting(framebuffer ? 5'd0 : status[80:76]),.apply_mode(apply_mode),
        .native_rgb(rgb),.native_vblank(vblank),.rgb(crt_rgb),.vblank(crt_vblank)
    );
    wire [23:0] display_rgb = idle_video || state_blank ? 24'd0 : framebuffer ? rgb : crt_rgb;
    wire display_hblank = hblank;
    wire display_vblank = framebuffer ? vblank : crt_vblank;
    assign CLK_VIDEO = clk;
    video_mixer #(.LINE_LENGTH(432),.GAMMA(1)) presentation (
        .CLK_VIDEO(clk),.CE_PIXEL(CE_PIXEL),.ce_pix(rgb_ce),.scandoubler(doubling),
        .hq2x(1'b0),.gamma_bus(gamma_bus),.R(display_rgb[23:16]),.G(display_rgb[15:8]),.B(display_rgb[7:0]),
        .HSync(display_hs),.VSync(display_vs),.HBlank(display_hblank),.VBlank(display_vblank),
        .HDMI_FREEZE(1'b0),.freeze_sync(),
        .VGA_R(VGA_R),.VGA_G(VGA_G),.VGA_B(VGA_B),.VGA_VS(VGA_VS),.VGA_HS(VGA_HS),.VGA_DE(VGA_DE)
    );
    assign VIDEO_ARX = pair_mode || rotate ? 13'd3 : 13'd4;
    assign VIDEO_ARY = pair_mode ? 13'd2 : rotate ? 13'd4 : 13'd3;
`ifdef MISTER_FB
    logic paired;
    always_ff @(posedge clk) begin
        if (board_reset) paired <= 0;
        else if (pixel_ce && raster_x==431 && raster_y==240)
            paired <= dt7 && status[87] && !direct_video;
    end
    assign pair_mode = paired && !direct_video;
    wire pair_ready, pair_write;
    wire [28:0] pair_addr;
    wire [63:0] pair_data;
    wire [31:0] pair_base, stock_base;
    wire [11:0] stock_width, stock_height;
    wire [13:0] stock_stride;
    wire [4:0] stock_format;
    wire stock_en, stock_rotated;
    wire slot_request, slot_write, slot_ready, slot_response;
    wire [28:0] slot_addr, rotate_addr;
    wire [63:0] slot_data, slot_result, rotate_data;
    wire [7:0] rotate_be;
    wire rotate_write, rotate_drained, rotate_blank, rotate_drop;
    toaplan_state_hps state_host (
        .clk(clk),.rst(board_reset),.media_ready(state_media_ready),
        .inhibit(score_busy || score_hold || upload || download),.keys(ps2_key),.buttons({joy3,joy2,joy1}),
        .menu_slot(status[65:64]),.auto_next(status[66]),.menu_save(status[67]),.menu_load(status[68]),
        .claim(state_claim),.slot_update(state_slot_update),.info_req(state_info_req),.selected_slot(state_slot),.info(state_info),
        .cpu_held(cpu_held),.cpu_busy(cpu_busy),.board_paused(board_paused),
        .sprite_sample(pixel_ce && raster_x==9'd431 && raster_y==9'd239),.frame_end(pixel_ce && raster_x==9'd431 && raster_last_row),
        .cpu_start(state_start),.cpu_resume(state_resume),.pause_request(state_pause),.restore_blank(state_blank),
        .stream_owns(state_owns),.stream_words(state_words),.game_id(score_title),.stream_index(state_index),
        .stream_capture(state_capture),.stream_restore(state_restore),.stream_data(state_data),
        .stream_valid(state_valid),.stream_ready(state_ready),.stream_q(state_file_q),
        .mem_request(slot_request),.mem_write(slot_write),.mem_addr(slot_addr),.mem_data(slot_data),
        .mem_ready(slot_ready),.mem_response(slot_response),.mem_result(slot_result)
    );
    toaplan_dt7_pair paired_video (
        .clk(clk),.reset(board_reset || !pair_mode),.pixel_ce(pixel_ce),.display_blank(FB_VBL),
        .x(raster_x),.y(raster_y),.rgb(cabinet_rgb),.drained(rotate_drained),.drop(rotate_drop),
        .enabled(pair_ready),.write(pair_write),.base(pair_base),.addr(pair_addr),.data(pair_data)
    );
    toaplan_state_ddr shared_ddr (
        .clk(clk),.reset(board_reset),.video_write(pair_mode ? pair_write : rotate_write),
        .video_addr(pair_mode ? pair_addr : rotate_addr),
        .video_data(pair_mode ? pair_data : rotate_data),.video_be(pair_mode ? 8'hff : rotate_be),.video_overflow(state_video_overflow),.video_drop(rotate_drop),
        .video_drained(rotate_drained),
        .slot_window(!framebuffer || hblank || vblank),.slot_request(slot_request),.slot_write(slot_write),
        .slot_addr(slot_addr),.slot_data(slot_data),.slot_ready(slot_ready),.slot_response(slot_response),.slot_result(slot_result),
        .ddr_busy(DDRAM_BUSY),.ddr_valid(DDRAM_DOUT_READY),.ddr_input(DDRAM_DOUT),.ddr_read(DDRAM_RD),
        .ddr_write(DDRAM_WE),.ddr_addr(DDRAM_ADDR),.ddr_output(DDRAM_DIN),.ddr_be(DDRAM_BE)
    );
    toaplan_state_rotated restored_bank (
        .clk(clk),.rst(board_reset),.restore_blank(state_blank),.video_vs(VGA_VS),
        .video_write(rotate_write && !pair_mode),.video_drained(rotate_drained),.video_drop(rotate_drop),
        .writer_bank(rotate_addr[21:20]),.display_bank(stock_base[24:23]),.blank(rotate_blank)
    );
    assign FB_FORCE_BLANK = board_reset || (pair_mode ? !pair_ready : framebuffer && rotate_blank);
    assign FB_EN = pair_mode || stock_en;
    assign FB_FORMAT = pair_mode ? 5'b00110 : stock_format;
    assign FB_WIDTH = pair_mode ? 12'd480 : stock_width;
    assign FB_HEIGHT = pair_mode ? 12'd320 : stock_height;
    assign FB_STRIDE = pair_mode ? 14'd1920 : stock_stride;
    assign FB_BASE = pair_mode ? pair_base : stock_base;
    assign video_rotated = pair_mode || stock_rotated;
    screen_rotate rotation (
        .CLK_VIDEO(clk),.CE_PIXEL(CE_PIXEL && !idle_video),.VGA_R(VGA_R),.VGA_G(VGA_G),.VGA_B(VGA_B),
        .VGA_HS(VGA_HS),.VGA_VS(VGA_VS),.VGA_DE(VGA_DE),.rotate_ccw(!dt7),.no_rotate(!rotate || pair_mode),.flip(screen_flip && !pair_mode),
        .video_rotated(stock_rotated),.FB_EN(stock_en),.FB_FORMAT(stock_format),.FB_WIDTH(stock_width),.FB_HEIGHT(stock_height),
        .FB_BASE(stock_base),.FB_STRIDE(stock_stride),.FB_VBL(FB_VBL),.FB_LL(FB_LL),.DDRAM_CLK(DDRAM_CLK),
        .DDRAM_BUSY(1'b0),.DDRAM_BURSTCNT(DDRAM_BURSTCNT),.DDRAM_ADDR(rotate_addr),.DDRAM_DIN(rotate_data),
        .DDRAM_BE(rotate_be),.DDRAM_WE(rotate_write),.DDRAM_RD()
    );
`else
    assign pair_mode=1'b0;
    assign video_rotated=1'b0;
    assign {state_claim,state_pause,state_start,state_resume,state_blank,state_info_req,state_slot_update,
            state_video_overflow,state_info,state_slot,state_owns,state_capture,state_restore,state_index,state_data}='0;
    assign {DDRAM_CLK,DDRAM_BURSTCNT,DDRAM_ADDR,DDRAM_DIN,DDRAM_BE,DDRAM_WE,DDRAM_RD} = '0;
`endif
endmodule
`default_nettype wire

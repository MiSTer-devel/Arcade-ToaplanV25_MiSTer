// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// Game board only: no HPS, scaler, SDRAM pins or MiSTer menu dependencies.
module toaplan_board #(
    parameter NITRO_FILE="rtl/toaplanv25/nitro.hex",
    parameter TURBO_FILE="rtl/toaplanv25/turbo.hex",
    parameter bit CPU_STATE_SERVICE=1'b0,
    parameter bit BOARD_STATE_SERVICE=1'b0
) (
    input  wire logic                 clk, rst, sound_reset, pause_request,
    input  wire logic                 raster_rst,     // platform reset: raster and display syncs run through board resets
    output logic                 frame_start,    // the raster entering line 0, g 0
    output logic                 paused,
    input  wire logic                 cpu_state_start, cpu_state_resume,
    input  wire logic [3:0]           cpu_state_index,
    input  wire logic                 cpu_state_capture, cpu_state_restore,
    input  wire logic [63:0]          cpu_state_data,
    output logic                 cpu_state_held, cpu_state_busy, cpu_state_fault, cpu_state_valid, cpu_state_ready,
    output logic [63:0]          cpu_state_q,
    input  wire logic                 state_pause, stream_owns, stream_capture, stream_restore,
    input  wire logic [14:0]          stream_index,
    input  wire logic [63:0]          stream_data,
    output logic                 stream_valid, stream_ready,
    output logic [14:0]          stream_words,
    output logic [63:0]          stream_q,
    output logic                 eep_state_hold, eep_state_capture, eep_state_restore,
    output logic [4:0]           eep_state_index,
    input  wire logic                 eep_state_valid, eep_state_ready,
    input  wire logic [63:0]          eep_state_q,
    input  wire logic                 work_req, work_write,
    input  wire logic [14:0]          work_addr,
    input  wire logic [15:0]          work_data,
    input  wire logic [1:0]           work_lanes,
    output logic                 work_ready, work_done, cpu_work_written,
    output logic [15:0]          work_q,
    output logic [14:0]          cpu_work_word,
    input  var toaplan_profiles::board_t board_id,
    input  wire logic [7:0]           player1, player2, player3, system_inputs, dip_a, dip_b, region,
    input  wire logic [7:0]           system_b,
    input  wire logic                 seat, font_wr,
    input  wire logic [13:0]          font_addr,
    input  wire logic [15:0]          font_data,
    output wire [1:0][23:0]     cabinet_rgb,
    output wire                  sub_rd,
    output wire [17:0]           sub_addr, oki_b_addr,
    input  wire logic                 sub_dst, sub_busy, oki_b_ok,
    input  wire logic [7:0]           oki_b_data,
    input  wire logic                 eeprom_do,
    output logic                 eeprom_cs, eeprom_sk, eeprom_di, text_fault,
    output logic [14:0]          sound_rom_addr,
    input  wire logic [7:0]           sound_rom_data,
    output logic                 pixel_ce, de, hs, vs,
    output wire                  raster_stub, raster_frame_long,
    output wire [8:0]            x, y,
    output logic                 hblank, vblank,
    output logic [23:0]          rgb,
    output logic signed [15:0]   mono,
    // Program fetch through SDRAM slot 0; the unit invalidates with the memory's reset and is busy while it sweeps.
    input  wire logic                 fetch_inval,
    output logic                 fetch_busy,
    output logic                 s0_rd,
    output logic [17:0]          s0_addr,
    input  wire logic                 s0_dst, s0_busy,
    input  wire logic [15:0]          s0_rdata,
    output wire [1:0][1:0] gfx_plane,
    output logic [3:0]           gfx_request,
    input  wire logic [3:0]           gfx_ready,
    output logic [3:0][21:0]     gfx_addr,
    output logic [3:0][7:0]      gfx_tag,
    input  wire logic [3:0]           gfx_response,
    output logic [3:0]           gfx_consume,
    input  wire logic [3:0][31:0]     gfx_data,
    input  wire logic [3:0][7:0]      gfx_response_tag,
    output logic [17:0]          oki_addr,
    input  wire logic [7:0]           oki_data,
    input  wire logic                 oki_ok,
    output logic [1:0]           tile_miss, object_miss,
    output logic [1:0][14:0]     video_fault,
    output logic                 sound_fault, ym_overrun,
    output toaplan_probe_pkg::board_probe_t probe
);
    wire irq4, irq_state_restore, visible, hsync_n, vsync_n, vblank_start;
    logic sync_hold, serial_pause, v25_pause_request;
    wire dt7 = board_id==toaplan_profiles::DT7;
    wire road_safe, road_paused, extra_safe, extra_paused;
    wire main_safe, sound_safe, audio_safe, sound_frozen;
    wire [15:0] gp_status, vdp_count;
    wire [1:0] gp_ack, present;
    toaplan_raster raster (
        .clk(clk),.rst(raster_rst),.irq_clear(rst),.frame_long(raster_frame_long),.gp0_irq_ack(gp_ack[0]),
        .irq_hold(main_paused || cpu_state_held),.irq_restore(irq_state_restore),.saved_irq(stream_data[63]),
        .gp_ce(),.pixel_ce(pixel_ce),.g(),.line(),.stub(raster_stub),.hs_n(),.vs_n(),.fblank_n(),.frame_start(frame_start),
        .x(x),.y(y),.visible(visible),.hsync_n(hsync_n),.vsync_n(vsync_n),.vblank_start(vblank_start),.irq4(irq4),
        .gp_status(gp_status),.vdp_count(vdp_count)
    );
    always_ff @(posedge clk) begin
        if (raster_rst) {hblank,vblank} <= 2'b11;
        else if (pixel_ce) begin
            hblank <= x>=9'd320;
            vblank <= y>=9'd240;
        end
    end

    wire req_write, peripheral_reset, main_paused, sound_paused, audio_paused;
    // A state command promotes an existing user pause to a full architectural park.
    wire service = ((CPU_STATE_SERVICE || BOARD_STATE_SERVICE) && cpu_state_start) ||
                   (BOARD_STATE_SERVICE && state_pause);
    wire road_reset = rst || peripheral_reset || !dt7;
    wire attached_safe = !dt7 || (extra_safe && (road_reset || road_safe));
    wire park_request = pause_request && (service || serial_pause);
    wire hold_next = pause_request && !park_request &&
                     (sync_hold || (main_safe && sound_safe && audio_safe && attached_safe && !v25_pause_request));
    logic hold_request;
    always_ff @(posedge clk) begin
        serial_pause <= !rst && park_request;
        sync_hold <= !rst && hold_next;
        hold_request <= !rst && (park_request || (hold_request && sound_frozen));
    end
    assign paused = main_paused && sound_paused && audio_paused && (!dt7 || ((road_paused || road_reset) && extra_paused));
    toaplan_profiles::features_t straps;
    assign straps = toaplan_profiles::features(board_id);
    wire fixeight = straps.fx_io;
    wire owns_state = BOARD_STATE_SERVICE && stream_owns && cpu_state_held;
    wire [6:0] owner;
    wire [13:0] owner_index;
    wire [6:0] cap_ready,restore_ready;
    wire [6:0][63:0] state_q;
    wire ram_req,ram_write,ram_ready,ram_done;
    wire [1:0] ram_bank;
    wire [14:0] ram_addr;
    wire [15:0] ram_data,ram_q;
    wire snd_req,snd_commit,snd_ack;
    wire [63:0] snd_q;
    generate if (BOARD_STATE_SERVICE) begin : board_state
        wire [6:0] decode_owner;
        wire [13:0] decode_index;
        logic [6:0] selected_owner;
        logic [13:0] selected_index;
        toaplan_state_map layout (
            .clk(clk),.rst(rst),.index(stream_index),.board_id(board_id),.words(stream_words),
            .select_owner(decode_owner),.owner_index(decode_index)
        );
        // Retire the device on its reply, then return the two local readback
        // groups to the file port. Never reissue while the reply is in flight.
        wire captured = stream_capture && (|(owner & cap_ready));
        logic reply;
        logic [63:0] main_q, aux_q;
        assign owner = owns_state ? selected_owner : 7'd0;
        assign owner_index = selected_index;
        assign stream_valid = owns_state && stream_capture && reply;
        assign stream_q = main_q | aux_q;
        always_ff @(posedge clk) begin
            reply <= !rst && captured;
            main_q <= ({64{owner[0]}} & state_q[0]) | ({64{owner[1]}} & state_q[1]) |
                      ({64{owner[2]}} & state_q[2]) | ({64{owner[3]}} & state_q[3]);
            aux_q  <= ({64{owner[4]}} & state_q[4]) | ({64{owner[5]}} & state_q[5]) |
                      ({64{owner[6]}} & state_q[6]);
            if (rst || !owns_state || captured || reply || stream_ready || !(stream_capture || stream_restore))
                selected_owner <= '0;
            else if (selected_owner==0) begin
                selected_owner <= decode_owner;
                selected_index <= decode_index;
            end
        end
        toaplan_state_main_ram ram (
            .clk(clk),.rst(rst),.owned(owns_state),.board_id(board_id),.word_count(),.word_index(owner_index),
            .capture_request(owner[1] && stream_capture),.restore_valid(owner[1] && stream_restore),.restore_word(stream_data),
            .capture_valid(cap_ready[1]),.restore_ready(restore_ready[1]),.capture_word(state_q[1]),
            .state_req(ram_req),.state_write(ram_write),.state_bank(ram_bank),.state_addr(ram_addr),.state_data(ram_data),
            .state_ready(ram_ready),.state_done(ram_done),.state_q(ram_q)
        );
        // Native V25 requests are single pulses; internal state RAM can
        // take multiple clocks. Retire each beat only on the chip's ack.
        wire snd_valid = owner[4] && (stream_capture || stream_restore);
        wire snd_final_write = stream_restore && owner_index==14'(toaplan_profiles::SOUND_CPU_WORDS)-14'd1;
        logic snd_sent, commit_pending;
        assign snd_req = snd_valid && sound_paused && !snd_sent;
        assign snd_commit = commit_pending;
        assign restore_ready[4] = snd_final_write ? commit_pending : snd_ack;
`ifdef TOAPLAN_PROTOCOL_CHECKS
        logic expect_commit, waiting;
        logic [14:0] index_q;
        logic [63:0] data_q;
        logic writing_q;
        always_ff @(posedge clk) begin
            if (!rst) begin
                if (!$onehot0(owner) || (stream_capture && stream_restore))
                    $fatal(1,"Conflicting state stream owners");
                if (waiting && ({stream_restore,stream_index}!=={writing_q,index_q} ||
                    !(stream_capture || stream_restore) || (writing_q && stream_data!==data_q)))
                    $fatal(1,"State payload changed before acknowledgement");
                if (snd_req && (snd_sent || snd_ack || !sound_paused)) $fatal(1,"Repeated sound request");
                if (snd_ack && (!snd_sent || !snd_valid)) $fatal(1,"Unowned sound ACK");
                if (snd_commit!==expect_commit || (snd_commit && (!sound_paused || snd_req || snd_ack)))
                    $fatal(1,"Sound commit outside final ACK gap");
            end
            waiting <= !rst && owns_state && ((stream_capture && !stream_valid) || (stream_restore && !stream_ready));
            index_q <= stream_index;
            data_q <= stream_data;
            writing_q <= stream_restore;
            expect_commit <= !rst && snd_ack && snd_valid && snd_final_write;
        end
`endif
        always_ff @(posedge clk) begin
            // The final word stays owned through the registered commit edge.
            commit_pending <= !rst && snd_valid && snd_final_write && snd_ack;
            if (rst || !snd_valid || commit_pending || (snd_ack && !snd_final_write)) snd_sent <= 0;
            else if (snd_req) snd_sent <= 1;
        end

        // Release one edge after the shift finishes, when the restored pins and enables are visible.
        logic serial_hold;
        assign eep_state_hold = serial_hold || (sync_hold && fixeight);
        always_ff @(posedge clk) begin
            if (rst || !fixeight) serial_hold <= 0;
            else if (owns_state && sound_paused) serial_hold <= 1;
            else if (!state_pause && !cpu_state_held && !v25_pause_request && !sound_frozen) serial_hold <= 0;
        end
    end else begin : no_board_state
        assign stream_valid = 1'b0;
        assign stream_q = '0;
        assign {owner,owner_index,stream_words,ram_req,ram_write,ram_bank,ram_addr,ram_data,
            cap_ready[1],restore_ready[1],restore_ready[4],state_q[1],snd_req,snd_commit}='0;
        assign eep_state_hold = sync_hold && fixeight;
    end endgenerate
    assign eep_state_index = owner_index[4:0];
    assign eep_state_capture = owner[5] && stream_capture;
    assign eep_state_restore = owner[5] && stream_restore;
    assign cap_ready[5] = eep_state_valid;
    assign restore_ready[5] = eep_state_ready;
    assign state_q[5] = eep_state_q;
    assign cap_ready[0] = cpu_state_valid;
    assign restore_ready[0] = cpu_state_ready;
    // Bit 63 of the last 68000 word is padding in the architectural image.
    wire cpu_last_word = owner_index[3:0]==4'd9;
    assign state_q[0] = cpu_last_word ? {irq4,cpu_state_q[62:0]} : cpu_state_q;
    assign irq_state_restore = owner[0] && stream_restore && cpu_state_ready && cpu_last_word;
    assign cap_ready[4] = snd_ack;
    assign state_q[4] = snd_q;
    assign stream_ready = stream_restore && (|(owner & restore_ready));
    toaplan_probe_pkg::m68k_probe_t cpu_probe;
    wire [1:0] tile_done, object_done;
    toaplan_probe_pkg::v25_probe_t v25_probe;
    wire [23:0] req_addr;
    wire [15:0] req_data, gp_data, mem_data;
    wire [1:0] req_lanes;
    wire gp_req, gp_ready, gp_rsp, gp_pop, mem_req, mem_ready, mem_rsp, mem_pop;
    wire cpu_addr_valid, cpu_bus_write, cpu_as, fetch_ready, fetch_hold;
    wire v25_hold_req, v25_hldak, v25_ack, v25_busy;
    wire [23:1] cpu_eab;
    wire [15:0] fetch_word;
    wire local_ready, local_rsp, link_ready, link_rsp;
    wire [15:0] local_q, link_q;
    wire link = dt7 && req_addr[23:16]==8'h50;
    assign mem_ready = link ? link_ready : local_ready;
    assign mem_rsp = link ? link_rsp : local_rsp;
    assign mem_data = link ? link_q : local_q;
    toaplan_main_bus #(.STATE_SERVICE(CPU_STATE_SERVICE || BOARD_STATE_SERVICE)) cpu (
        .clk(clk),.rst(rst),.pause_request(hold_request),.paused(main_paused),
        .sync_hold(sync_hold),.pause_safe(main_safe),
        .state_start(cpu_state_start),.state_resume(cpu_state_resume),
        .state_index(BOARD_STATE_SERVICE ? owner_index[3:0] : cpu_state_index),
        .capture_request(BOARD_STATE_SERVICE ? owner[0] && stream_capture : cpu_state_capture),
        .restore_valid(BOARD_STATE_SERVICE ? owner[0] && stream_restore : cpu_state_restore),
        .restore_word(BOARD_STATE_SERVICE ? stream_data : cpu_state_data),
        .state_held(cpu_state_held),.state_busy(cpu_state_busy),.state_fault(cpu_state_fault),.capture_valid(cpu_state_valid),
        .restore_ready(cpu_state_ready),.capture_word(cpu_state_q),
        .board_id(board_id),.ipl_n({!irq4,2'b11}),.iack(),.peripheral_reset(peripheral_reset),
        .req_write(req_write),.req_addr(req_addr),.req_data(req_data),.req_lanes(req_lanes),
        .gp_req_valid(gp_req),.gp_req_ready(gp_ready),.gp_rsp_valid(gp_rsp),.gp_rsp_ready(gp_pop),.gp_rsp_data(gp_data),
        .mem_req_valid(mem_req),.mem_req_ready(mem_ready),.mem_rsp_valid(mem_rsp),.mem_rsp_ready(mem_pop),.mem_rsp_data(mem_data),
        .cpu_addr_valid(cpu_addr_valid),.cpu_bus_write(cpu_bus_write),.cpu_as(cpu_as),.cpu_eab(cpu_eab),
        .rom_ready(fetch_ready),.rom_hold(fetch_hold),.rom_data(fetch_word),
        .v25_hold_req(v25_hold_req),.v25_ack(v25_ack),.v25_busy(v25_busy),
        .probe(cpu_probe)
    );
    // TP-023 U68 samples the grant twice at 6.75 MHz before acknowledging the 68000.
    logic v25_ack_q1, v25_ack_q2;
    always_ff @(posedge clk) begin
        if (rst) {v25_ack_q1, v25_ack_q2} <= 2'b00;
        else if (pixel_ce) {v25_ack_q1, v25_ack_q2} <= {v25_hldak, v25_ack_q1};
    end
    // A withdrawn grant must block SEND immediately. Keep sampling U68
    // through the release so that a regrant needs two fresh samples.
    assign v25_ack = v25_hold_req && v25_hldak && v25_ack_q1 && v25_ack_q2;
    assign v25_busy = v25_hold_req || v25_hldak || v25_ack_q1 || v25_ack_q2;

    // Knuckle Bash must finish any outstanding V25 bus grant before requesting a snapshot.
    always_ff @(posedge clk) begin
        v25_pause_request <= !rst && park_request &&
            (!toaplan_profiles::v25_bus_hold(board_id) ||
             (hold_request && (v25_pause_request || main_paused)));
    end

    // The program ROM: a direct-mapped cache of four-word lines; a miss holds DTACK until its word (debt).
    wire main_sweep, road_sweep;
    wire [14:0] scan_addr;
    wire [15:0] scan_q;
    wire scan_en, cabinet_en;
    wire [14:0] cabinet_addr;
    wire [15:0] cabinet_data;
    wire [1:0] cabinet_lanes;
    assign fetch_busy = main_sweep || (dt7 && road_sweep);
    toaplan_dt7_link cabinet (
        .clk(clk),.rst(rst),.sub_reset(road_reset),.pause_request(hold_request),.sync_hold(sync_hold),
        .safe(road_safe),.paused(road_paused),.irq4(irq4),.inval(fetch_inval),.sweeping(road_sweep),
        .rd(sub_rd),.rom_addr(sub_addr),.dst(sub_dst),.busy(sub_busy),.rom_bus(s0_rdata),
        .valid(mem_req && link),.wr(req_write),.addr(req_addr),.data(req_data),.lanes(req_lanes),
        .ready(link_ready),.response(link_rsp),.pop(mem_pop && link),.reply(link_q),
        .ram_en(cabinet_en),.ram_addr(cabinet_addr),.ram_data(cabinet_data),.ram_lanes(cabinet_lanes)
    );
    t2_prog_fetch fetch (
        .clk(clk),.rst(rst),.inval(fetch_inval),.busy(main_sweep),.addr_valid(cpu_addr_valid),.eab(cpu_eab),
        .rw_n(!cpu_bus_write),.rom_rd(),.rom_ready(fetch_ready),.rom_data(fetch_word),.rom_hold(fetch_hold),
        .s0_rd(s0_rd),.s0_addr(s0_addr),.s0_dst(s0_dst),.s0_busy(s0_busy),.s0_rdata(s0_rdata),
        .n_miss(),.st_load(1'b0),.st_in(32'd0),.st_out()
    );
    wire [1:0][255:0] gp_registers;
    wire [1:0][15:0] gp_flip;
    // Chip 1 sets the frame length: register 0x0E bit 9.
    assign raster_frame_long = gp_registers[0][16*14+9];
    wire [1:0][2:0] tile_read, tile_valid;
    wire [1:0][2:0][9:0] tile_index;
    wire [1:0][2:0][31:0] tile_pair;
    wire [1:0] object_read, object_valid;
    wire [1:0][7:0] object_index;
    wire [1:0][63:0] object_entry;
    toaplan_gp_frontend #(.STATE_SERVICE(BOARD_STATE_SERVICE)) gp (
        .clk(clk),.rst(rst),.board_id(board_id),.quiesce(1'b0),.req_valid(gp_req),.req_ready(gp_ready),
        .req_write(req_write),.req_addr(req_addr),.req_data(req_data),.req_lanes(req_lanes),.req_tag(8'd0),
        .rsp_valid(gp_rsp),.rsp_fault(),.rsp_ready(gp_pop),.rsp_data(gp_data),.rsp_tag(),.gp_status({gp_status,gp_status}),
        .gp_present(present),.irq_ack(gp_ack),.gp_pointer(),.gp_selector(),.gp_registers(gp_registers),.gp_flip(gp_flip),.gp_written(),
        .tile_read(tile_read),.tile_index(tile_index),.tile_valid(tile_valid),.tile_pair(tile_pair),
        .object_read(object_read),.object_index(object_index),.object_valid(object_valid),.object_entry(object_entry),
        .state_owns(owns_state),.capture_request(owner[2] && stream_capture),.restore_valid(owner[2] && stream_restore),
        .state_index(owner_index[11:0]),.restore_word(stream_data),.state_word_count(),
        .capture_valid(cap_ready[2]),.restore_ready(restore_ready[2]),.capture_word(state_q[2])
    );

    wire [10:0] palette_addr, gp_palette_addr, text_pixel;
    wire [15:0] palette_word;
    wire text_access;
    wire [15:0] text_word;
    // The OKI-fitted flag, registered at the board boundary: static after reset, kept off the V25 read path.
    logic has_oki;
    always_ff @(posedge clk) has_oki <= toaplan_profiles::has_oki(board_id);
    wire [1:0][10:0] cabinet_index, cabinet_color;
    wire [15:0] palette_b;
    wire [23:0] primary_rgb, right_rgb;
    logic right_seat;
    always_ff @(posedge clk) begin
        if (rst) right_seat <= 0;
        else if (vblank_start) right_seat <= dt7 && seat;
    end
    toaplan_dt7_overlay signage (
        .clk(clk),.reset(rst || !dt7),.visible(visible),.pixel_ce(pixel_ce),.x(x),.y(y),
        .request(scan_en),.address(scan_addr),.word_q(scan_q),.background(cabinet_index),.color(cabinet_color),
        .load(font_wr),.offset(font_addr),.data(font_data)
    );
    assign palette_addr = dt7 ? cabinet_color[0] :
                          fixeight && text_pixel[3:0]!=0 ? text_pixel : gp_palette_addr;
    toaplan_text #(.STATE_SERVICE(BOARD_STATE_SERVICE)) text_layer (
        .clk(clk),.rst(rst || !fixeight),.pixel_ce(pixel_ce),.x(x),.y(y),
        .cpu_access(text_access),.cpu_write(req_write),.cpu_addr(req_addr),.cpu_data(req_data),.cpu_lanes(req_lanes),
        .cabinet_mode(dt7),.cabinet_en(cabinet_en),.cabinet_addr(cabinet_addr),
        .cabinet_data(cabinet_data),.cabinet_lanes(cabinet_lanes),.cabinet_q(link_q),
        .scan_en(scan_en),.scan_addr(scan_addr),.scan_q(scan_q),
        .cpu_word(text_word),.pixel(text_pixel),.fault(text_fault),
        .state_owns(owns_state && fixeight),.capture_request(owner[3] && stream_capture),
        .restore_valid(owner[3] && stream_restore),.state_index(owner_index),.restore_word(stream_data),
        .capture_valid(cap_ready[3]),.restore_ready(restore_ready[3]),.capture_word(state_q[3])
    );
    wire sound_release, shared_valid, shared_write;
    wire [14:0] shared_addr;
    wire [7:0] shared_wdata, shared_rdata;
    toaplan_main_memory memory (
        .clk(clk),.rst(rst),.board_id(board_id),.req_valid(mem_req && !link),.req_ready(local_ready),
        .req_write(req_write),.req_addr(req_addr),.req_data(req_data),.req_lanes(req_lanes),
        .rsp_valid(local_rsp),.rsp_ready(mem_pop && !link),.rsp_data(local_q),
        .player1(player1),.player2(player2),.player3(player3),.system_inputs(system_inputs),.vdp_count(vdp_count),
        .cpu_as(cpu_as),.cpu_eab(cpu_eab),.peripheral_reset(peripheral_reset),.coin_control(),.sound_release(sound_release),
        .palette_read(visible),
        .palette_addr(palette_addr),.palette_word(palette_word),
        .seat_b_addr(cabinet_color[1]),.seat_b_word(palette_b),
        .text_access(text_access),.text_word(text_word),
        .sound_valid(shared_valid),.sound_write(shared_write),.sound_ready(),.sound_addr(shared_addr),
        .sound_wdata(shared_wdata),.sound_read_valid(),.sound_rdata(shared_rdata),
        .work_service_req(work_req),.work_service_write(work_write),.work_service_owns(paused),
        .work_service_addr(work_addr),.work_service_data(work_data),.work_service_lanes(work_lanes),
        .work_service_ready(work_ready),.work_service_done(work_done),.work_service_q(work_q),
        .cpu_work_written(cpu_work_written),.cpu_work_word(cpu_work_word),
        .state_owns(owns_state),.state_req(ram_req),.state_write(ram_write),.state_bank(ram_bank),
        .state_addr(ram_addr),.state_data(ram_data),.state_ready(ram_ready),.state_done(ram_done),.state_q(ram_q)
    );
    toaplan_video video (
        .clk(clk),.rst(rst),.sync_rst(raster_rst),.pixel_ce(pixel_ce),.board_id(board_id),.gp_present(present),.x(x),.y(y),
        .visible(visible),.hsync_n(hsync_n),.vsync_n(vsync_n),.vblank_start(vblank_start),
        .gp_registers(gp_registers),.gp_flip(gp_flip),.tile_read(tile_read),.tile_index(tile_index),
        .tile_valid(tile_valid),.tile_pair(tile_pair),.object_read(object_read),.object_index(object_index),
        .object_valid(object_valid),.object_entry(object_entry),.gfx_plane(gfx_plane),.gfx_req_valid(gfx_request),.gfx_req_ready(gfx_ready),
        .gfx_byte_addr(gfx_addr),.gfx_req_tag(gfx_tag),.gfx_rsp_valid(gfx_response),.gfx_rsp_ready(gfx_consume),
        .gfx_rsp_data(gfx_data),.gfx_rsp_tag(gfx_response_tag),.tile_miss(tile_miss),.object_miss(object_miss),
        .fault(video_fault),.palette_addr(gp_palette_addr),.monitors(cabinet_index),.palette_word(palette_word),.rgb(primary_rgb),.de(de),.hs(hs),.vs(vs),
        .tile_done(tile_done),.object_done(object_done)
    );

    toaplan_rgb second_monitor (
        .clk(clk),.rst(rst || !dt7),.sync_rst(raster_rst),.pixel_ce(pixel_ce),.visible(visible),
        .hsync_n(hsync_n),.vsync_n(vsync_n),.color(palette_b),.rgb(right_rgb),.de(),.hs(),.vs()
    );
    assign cabinet_rgb = {right_rgb,primary_rgb};
    assign rgb = right_seat ? right_rgb : primary_rgb;

    wire signed [15:0] audio_a, audio_b;
    wire ym_b_write, oki_b_write, overrun_a, overrun_b;
    wire [7:0] ym_b_status, oki_b_status;
    assign mono = right_seat ? audio_b : audio_a;
    assign ym_overrun = overrun_a || (dt7 && overrun_b);
    wire ym_write, oki_write, ym_a0, oki_sample, ym_sample, mono_sample;
    wire [7:0] ym_status, oki_status, audio_data;
    // The ROM profile settles in reset; the two live reset sources stay immediate.
    logic sound_uses_peripheral_reset;
    always_ff @(posedge clk) if (rst) sound_uses_peripheral_reset <= straps.kb_io;
    toaplan_sound_bus #(.NITRO_FILE(NITRO_FILE),.TURBO_FILE(TURBO_FILE)) sound (
        .clk(clk),.rst(sound_reset),.pause_request(v25_pause_request),.paused(sound_paused),
        .sync_hold(sync_hold),.pause_safe(sound_safe),.frozen(sound_frozen),
        .irq4(irq4),.cabinet_a(system_inputs),.cabinet_b(system_b),
        .ym_b_write(ym_b_write),.oki_b_write(oki_b_write),.ym_b_status(ym_b_status),.oki_b_status(oki_b_status),
        .release_cpu(sound_uses_peripheral_reset ? !peripheral_reset : sound_release),
        .board_id(board_id),.dip_a(dip_a),.dip_b(dip_b),.region(region),
        .sound_rom_addr(sound_rom_addr),.sound_rom_data(sound_rom_data),
        .v25_hold_req(v25_hold_req),.v25_hldak(v25_hldak),
        .player1(player1),.player2(player2),.player3(player3),.eeprom_do(eeprom_do),
        .eeprom_cs(eeprom_cs),.eeprom_sk(eeprom_sk),.eeprom_di(eeprom_di),
        .shared_valid(shared_valid),.shared_write(shared_write),.shared_addr(shared_addr),.shared_wdata(shared_wdata),
        .shared_rdata(shared_rdata),.ym_status(ym_status),.oki_status(oki_status),.ym_write(ym_write),.oki_write(oki_write),
        .ym_data_port(ym_a0),.device_data(audio_data),.fault(sound_fault),.debug_pc(),
        .state_req(snd_req),.state_write(stream_restore),.state_commit(snd_commit),
        .state_addr(owner_index[5:0]),.state_data(stream_data),.state_ack(snd_ack),.state_q(snd_q),
        .probe(v25_probe)
    );
    toaplan_audio #(.STATE_SERVICE(BOARD_STATE_SERVICE)) audio (
        .clk(clk),.rst(rst),.pause_request(hold_next || (audio_paused && sound_frozen) ||
            (v25_pause_request && sound_paused && (main_paused || (BOARD_STATE_SERVICE && state_pause)))),
        .paused(audio_paused),.pause_safe(audio_safe),
        .state_owns(owns_state),.capture_request(owner[6] && stream_capture),.restore_valid(owner[6] && stream_restore),
        .state_index(owner_index[5:0]),.restore_word(stream_data),
        .capture_valid(cap_ready[6]),.restore_ready(restore_ready[6]),.capture_word(state_q[6]),
        .has_oki(has_oki),.oki_dt7(dt7),
        .oki_dogyuun(straps.oki_dogyuun),.oki_1mhz(straps.oki_1mhz),
        .ym_write(ym_write),.ym_a0(ym_a0),.oki_write(oki_write),.data(audio_data),
        .ym_status(ym_status),.oki_status(oki_status),.oki_rom_addr(oki_addr),.oki_rom_data(oki_data),.oki_rom_ok(oki_ok),
        .mono(audio_a),.sample(mono_sample),.ym_overrun(overrun_a),
        .probe_oki_sample(oki_sample),.probe_ym_sample(ym_sample)
    );

    toaplan_audio right_speaker (
        .clk(clk),.rst(rst || !dt7),.pause_request(hold_next || audio_paused),
        .paused(extra_paused),.pause_safe(extra_safe),
        .state_owns(1'b0),.capture_request(1'b0),.restore_valid(1'b0),.state_index('0),.restore_word('0),
        .capture_valid(),.restore_ready(),.capture_word(),
        .has_oki(dt7),.oki_dt7(dt7),.oki_dogyuun(1'b0),.oki_1mhz(1'b0),
        .ym_write(ym_b_write),.ym_a0(ym_a0),.oki_write(oki_b_write),.data(audio_data),
        .ym_status(ym_b_status),.oki_status(oki_b_status),.oki_rom_addr(oki_b_addr),
        .oki_rom_data(oki_b_data),.oki_rom_ok(oki_b_ok),.mono(audio_b),.sample(),.ym_overrun(overrun_b),
        .probe_oki_sample(),.probe_ym_sample()
    );

    // Keep the read-only taps in board_probe_t field order.
    assign probe = {cpu_probe, v25_probe, rst,
                    ym_write, oki_write, ym_a0, audio_data,
                    gp_req, gp_ready, req_write, req_addr[23:1], req_lanes, req_data, gp_rsp, gp_pop, gp_data,
                    vblank, pixel_ce, de, rgb, irq4, x, y, tile_miss, object_miss, tile_done, object_done,
                    oki_sample, ym_sample, mono_sample, mono,
                    player1, player2, player3, system_inputs, s0_rd};
endmodule
`default_nettype wire

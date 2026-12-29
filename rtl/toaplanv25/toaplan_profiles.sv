// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
package toaplan_profiles;
    typedef logic [2:0] board_t;
    localparam board_t BATSUGUN=3'd0, GRIND_STORMER=3'd1, DOGYUUN=3'd2, FIXEIGHT=3'd3, KNUCKLE_BASH=3'd4, DT7=3'd5;
    // Last pixel row of the 263-line GP9001 frame (y 0..262).
    localparam logic [8:0] RASTER_LAST_Y = 9'd262;
    // D2 includes the pin keepers in word 47 and reserves words 48 through 50.
    localparam logic [31:0] STATE_LAYOUT = 32'h3501_0002;
    localparam logic [5:0] SOUND_CPU_WORDS = 6'd51;

    function automatic logic supported(input board_t board);
        return board==BATSUGUN || board==GRIND_STORMER || board==DOGYUUN || board==FIXEIGHT || board==KNUCKLE_BASH || board==DT7;
    endfunction

    function automatic logic dual_gp(input board_t board);
        return board==DT7 || board==BATSUGUN || board==DOGYUUN;
    endfunction

    function automatic logic has_oki(input board_t board);
        return supported(board) && board!=GRIND_STORMER;
    endfunction

    // Board straps. Consumers on the V25 read path latch these under reset.
    typedef struct packed {
        logic fx_io, kb_io, swap_dips, plain_opcodes, early_oki;
        logic oki_dogyuun, oki_1mhz;
        logic third_player, third_action, solo_start, gp_overlay, swap_graphics;
    } features_t;
    function automatic features_t features(input board_t board);
        features_t f;
        f = '0;
        case (board)
            BATSUGUN: begin
                f.plain_opcodes = 1;
                f.early_oki = 1;
                f.third_action = 1;
                f.solo_start = 1;
            end
            DOGYUUN: begin
                f.swap_dips = 1;
                f.oki_dogyuun = 1;
                f.early_oki = 1;
                f.third_action = 1;
                f.gp_overlay = 1;
                f.swap_graphics = 1;
            end
            FIXEIGHT: begin
                f.fx_io = 1;
                f.oki_1mhz = 1;
                f.third_player = 1;
            end
            KNUCKLE_BASH: begin
                f.kb_io = 1;
                f.oki_1mhz = 1;
            end
            DT7: f.third_action = 1;
            default: ;
        endcase
        return f;
    endfunction

    function automatic logic [16:0] work_bytes(input board_t board);
        return (board==BATSUGUN || board==DT7) ? 17'h10000 : 17'h04000;
    endfunction

    function automatic logic [15:0] shared_bytes(input board_t board);
        return board==KNUCKLE_BASH ? 16'h0800 : 16'h8000;
    endfunction

    function automatic logic [13:0] main_state_words(input board_t board);
        return 14'(work_bytes(board) >> 3) + 14'(shared_bytes(board) >> 3) +
               14'd512 + 14'(board!=KNUCKLE_BASH);
    endfunction

    function automatic logic [23:0] gp1_offset(input board_t board);
        if (board==DT7) return 24'h500000;
        return board==DOGYUUN ? 24'h280000 : 24'h480000;
    endfunction

    function automatic logic [23:0] oki_offset(input board_t board);
        case (board)
            DT7: return 24'h900000;
            FIXEIGHT: return 24'h480000;
            KNUCKLE_BASH: return 24'h880000;
            default: return 24'h680000;
        endcase
    endfunction

    function automatic logic [1:0] gp_rom_mask(input board_t board, input logic chip);
        if (board==DT7) return 2'b01;
        if (!chip && board==KNUCKLE_BASH) return 2'b11;
        return {1'b0,chip ? board==DOGYUUN : board==BATSUGUN || board==FIXEIGHT};
    endfunction

    // GP9001 acknowledge delay in whole 68000 clocks: unmeasured (O), 0 on all five boards.
    function automatic logic [1:0] gp_ack_wait(input board_t board);
        case (board)
            default: return 2'd0;
        endcase
    endfunction

    // TP-023 routes U35 (low-byte RAM) and the U33 input/coin window through the V25 bus.
    function automatic logic v25_bus_hold(input board_t board);
        return board==KNUCKLE_BASH;
    endfunction

    function automatic logic v25_side(input board_t board, input logic [23:1] addr, input logic low_lane);
        return v25_bus_hold(board) && ((addr[23:12]==12'h200 && low_lane) || addr[23:4]==20'h20801);
    endfunction

    // TP-023 raster-port word address: 0x800000 on FixEight, 0x700000 on the others.
    function automatic logic [23:1] raster_port(input board_t board);
        if (board==DT7) return 23'h1c0000;
        return board==FIXEIGHT ? 23'h400000 : 23'h380000;
    endfunction

    function automatic logic gp_port(input board_t board, input logic [23:1] addr);
        if (board==DT7) return addr[23:4]==20'h40000 || addr[23:4]==20'h48000;
        return addr[23:4]==20'h30000 || (board!=FIXEIGHT && addr[23:4]==20'h50000);
    endfunction

    typedef enum logic [2:0] {IO_OPEN_BUS, IO_RASTER, IO_P1, IO_P2, IO_P3, IO_SYSTEM, IO_COIN, IO_SOUND} io_port_t;
    function automatic io_port_t io_port(input board_t board, input logic [23:0] addr);
        if (!supported(board)) return IO_OPEN_BUS;
        if (addr[23:1]==raster_port(board)) return IO_RASTER;
        if (board==DT7) return IO_OPEN_BUS;
        if (board==FIXEIGHT) begin
            case (addr)
                24'h200000: return IO_P1;
                24'h200004: return IO_P2;
                24'h200008: return IO_P3;
                24'h200010: return IO_SYSTEM;
                24'h20001c: return IO_COIN;
                24'h700000: return IO_SOUND;
                default: return IO_OPEN_BUS;
            endcase
        end
        if (addr[23:4]!=(board==KNUCKLE_BASH ? 20'h20801 : 20'h20001)) return IO_OPEN_BUS;
        case (addr[3:0])
            4'h0: return IO_P1;
            4'h4: return IO_P2;
            4'h8: return IO_SYSTEM;
            4'hc: return IO_COIN;
            default: return IO_OPEN_BUS;
        endcase
    endfunction

    function automatic logic [7:0] release_mask(input board_t board, input io_port_t port_sel);
        case (board)
            BATSUGUN, DOGYUUN: return port_sel==IO_COIN ? 8'h20 : 8'h00;
            GRIND_STORMER: return port_sel==IO_COIN ? 8'h10 : 8'h00;
            FIXEIGHT: return port_sel==IO_SOUND ? 8'h08 : 8'h00;
            default: return 8'h00; // Knuckle Bash uses the CPU peripheral reset.
        endcase
    endfunction

    typedef struct packed {
        logic work_ram, shared, palette, text;
        logic [14:0] shared_addr;
    } main_select_t;
    function automatic main_select_t main_select(input board_t board, input logic [23:0] addr, input logic low_lane);
        main_select_t s;
        s = '0;
        if (board==DT7) begin
            s.work_ram = addr[23:16]==8'h10;
            s.shared = low_lane && addr[23:16]==8'h61;
            s.shared_addr = addr[15:1];
            s.palette = addr[23:12]==12'h200 || addr[23:12]==12'h280;
        end else if (supported(board)) begin
            s.work_ram = addr[23:16]==8'h10 && (board==BATSUGUN || addr[15:14]==0);
            s.shared = low_lane && (board==KNUCKLE_BASH ? addr[23:12]==12'h200 :
                                    addr[23:16]==(board==FIXEIGHT ? 8'h28 : 8'h21));
            s.shared_addr = board==KNUCKLE_BASH ? {4'd0,addr[11:1]} : addr[15:1];
            s.palette = addr[23:12]==12'h400;
            s.text = board==FIXEIGHT && (addr[23:13]==11'h280 || addr[23:9]==15'h2810 ||
                                         addr[23:9]==15'h2818 || addr[23:16]==8'h60);
        end
        return s;
    endfunction

    function automatic logic [7:0] cpu_phase_step(input board_t board);
        case (board)
            GRIND_STORMER: return 8'd20;
            DOGYUUN: return 8'd25;
            default: return 8'd32;
        endcase
    endfunction
endpackage

// Read-only board signals for simulation and optional monitoring.
package toaplan_probe_pkg;
    // 68000 pins as fx68k drives and receives them.
    typedef struct packed {
        logic        as_n, uds_n, lds_n, rw_n;
        logic [2:0]  fc;
        logic        dtack_n;
        logic [2:0]  ipl_n;
        logic [23:1] addr;
        logic [15:0] dout, din;
        logic [9:0]  owed;              // phases the repay owes
        logic        withheld, rom_held; // a DTACK-sampling phase held back; a ROM read held for its word
    } m68k_probe_t;
    // V25 bus and port 0 pins.
    typedef struct packed {
        logic        mreq_n, mstb_n, iostb_n, read, ready, drive;
        logic [19:0] addr;
        logic [7:0]  dout, din, port0, port0_oe;
    } v25_probe_t;
    // Combined view of one board.
    typedef struct packed {
        m68k_probe_t cpu;
        v25_probe_t  v25;
        logic        rst;
        logic        ym_write, oki_write, ym_a0;
        logic [7:0]  sound_data;
        logic        gp_req, gp_ready, gp_write;
        logic [23:1] gp_addr;
        logic [1:0]  gp_lanes;
        logic [15:0] gp_wdata;
        logic        gp_rsp, gp_pop;
        logic [15:0] gp_rdata;
        logic        vblank, pixel_ce, de;
        logic [23:0] rgb;
        logic        irq;
        logic [8:0]  x, y;
        logic [1:0]  tile_miss, object_miss, tile_done, object_done;
        logic        oki_sample, ym_sample, mono_sample;
        logic [15:0] mono;
        logic [7:0]  player1, player2, player3, system_inputs;
        logic        s0_miss;           // a program fetch miss requests slot 0
    } board_probe_t;
endpackage
`default_nettype wire

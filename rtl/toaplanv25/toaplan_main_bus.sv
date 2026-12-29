// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// One outstanding transfer. Both responders must share the synchronous reset.
module toaplan_main_bus #(
    parameter bit SECONDARY = 1'b0,
    parameter bit STATE_SERVICE = 1'b0
) (
    input  wire logic        clk, rst, pause_request,
    input  wire logic   sync_hold,
    output logic        paused, pause_safe,
    input  var toaplan_profiles::board_t board_id, // stable between resets
    input  wire logic [2:0]  ipl_n,
    output logic        iack,
    output logic        peripheral_reset,

    output logic        req_write,
    output logic [23:0] req_addr,
    output logic [15:0] req_data,
    output logic [1:0]  req_lanes,

    output logic        gp_req_valid,
    input  wire logic        gp_req_ready,
    input  wire logic        gp_rsp_valid,
    output logic        gp_rsp_ready,
    input  wire logic [15:0] gp_rsp_data,

    output logic        mem_req_valid,
    input  wire logic        mem_req_ready,
    input  wire logic        mem_rsp_valid,
    output logic        mem_rsp_ready,
    input  wire logic [15:0] mem_rsp_data,

    // The fetch unit: the game's cycle address and write flag out, the program word back. AS for the raster port.
    output logic        cpu_addr_valid, cpu_bus_write, cpu_as,
    output logic [23:1] cpu_eab,
    input  wire logic        rom_ready, rom_hold,
    input  wire logic [15:0] rom_data,

    output logic             v25_hold_req,
    input  wire logic        v25_ack, v25_busy,

    input  wire logic        state_start, state_resume,
    output logic        state_held, state_busy, state_fault,
    input  wire logic [3:0]  state_index,
    input  wire logic        capture_request, restore_valid,
    input  wire logic [63:0] restore_word,
    output logic        capture_valid, restore_ready,
    output logic [63:0] capture_word,
    output toaplan_probe_pkg::m68k_probe_t probe
);
    localparam logic [1:0] ROM_ACK_AT = 2'd2;  // clocks into the ROM state before a hit's DTACK may assert
    logic [6:0] fraction;
    // The schedule: twice the CPU clock in enables. fx68k gets phi1/phi2 from t2_cpu_repay below.
    logic phase, sched_phi1, sched_phi2;
    wire phi1, phi2;
    logic [9:0] repay_owed;
    wire [7:0] fraction_next = {1'b0, fraction} + toaplan_profiles::cpu_phase_step(board_id);
    wire nominal_phase = fraction_next>=8'd81;
    wire hold_phases;
    // A private state entry can park on the very edge that queued the
    // next phase. Keep it until the first running edge, even across a load.
    wire load_clock = STATE_SERVICE && restore_ready && state_index==4'd9;
    wire [31:0] repay_image;
    wire [31:0] repay_load = {6'd0,restore_word[36:27],14'd0,restore_word[26:25]};
    always_ff @(posedge clk) begin
        if (rst) begin
            fraction <= 7'd0;
            phase <= 1'b0;
            sched_phi1 <= 1'b0;
            sched_phi2 <= 1'b0;
        end else if (load_clock) begin
            {phase,fraction} <= restore_word[23:16];
            sched_phi1 <= restore_word[24] && restore_word[23];
            sched_phi2 <= restore_word[24] && !restore_word[23];
        end else if (!hold_phases) begin
            fraction <= nominal_phase ? 7'(fraction_next - 8'd81) : fraction_next[6:0];
            sched_phi1 <= nominal_phase && !phase;
            sched_phi2 <= nominal_phase && phase;
            if (nominal_phase) phase <= !phase;
        end
    end

    wire as_n, uds_n, lds_n, rw_n;
    wire [2:0] fc;
    wire [23:1] cpu_addr;
    wire [15:0] cpu_dout;
    logic [15:0] cpu_din;
    wire cpu_reset_n;
    assign peripheral_reset = rst || !cpu_reset_n;
    wire state_nmi, state_owns_bus, state_irq_entry, state_stop_wait, state_dtack_n, state_vpa_n;
    assign state_busy = state_nmi || state_owns_bus;
    wire [15:0] state_bus_data;
    wire [2:0] state_irq_mask;
    wire game_irq_eligible = (~ipl_n)>state_irq_mask;
    logic yield_game_irq;
    always_ff @(posedge clk) begin
        if (rst || !state_nmi || (&ipl_n)) yield_game_irq <= 1'b0;
        else if (game_irq_eligible) yield_game_irq <= 1'b1;
    end
    // Let the real IRQ wake STOP or finish a serviceable pending request.
    // A pending but masked game IRQ need not prevent saving.
    wire inject_nmi = state_nmi && !state_stop_wait && !game_irq_eligible && !(yield_game_irq && !(&ipl_n));
    wire [2:0] cpu_ipl_n = state_owns_bus ? 3'b111 : inject_nmi ? 3'b000 : ipl_n;
    wire data_cycle = !state_owns_bus && !as_n && !(uds_n && lds_n);
    wire cpu_active = data_cycle && !iack;

    typedef enum logic [2:0] {IDLE, SEND, RECEIVE, ACK, ROM} state_t;
    state_t state;
    // AS can span both strobes of a read-modify-write; also drain any withheld CPU phases.
    logic parked;
    assign pause_safe = state==IDLE && as_n && !sched_phi1 && !sched_phi2 && repay_owed==10'd0 && cpu_reset_n &&
                        !v25_busy && !state_owns_bus && !state_nmi;
    wire park = state_held || (pause_request && !state_owns_bus && !state_nmi && (parked || pause_safe));
    assign hold_phases = sync_hold || park;
    assign paused = sync_hold || parked;
    always_ff @(posedge clk) parked <= !rst && park;
    logic gp_selected, v25_selected;
    // The cycle IDLE took is still on the bus: set at the take, cleared when the strobes rise.
    logic open;
    logic held_write;
    logic [23:0] held_addr;
    logic [15:0] held_data;
    logic [1:0] held_lanes;
    assign req_write = held_write;
    assign req_addr = held_addr;
    assign req_data = held_data;
    assign req_lanes = held_lanes;
    wire cpu_gp = !SECONDARY && toaplan_profiles::gp_port(board_id,cpu_addr);
    assign iack = !rst && !state_owns_bus && !as_n && fc==3'b111 && cpu_addr[23:4]==20'hfffff;
    wire cpu_v25 = toaplan_profiles::v25_side(board_id, cpu_addr, !lds_n);
    // A posted write can outlive its data strobes. Hold ownership until its descriptor drains.
    always_ff @(posedge clk) begin
        if (rst || state_owns_bus) v25_hold_req <= 1'b0;
        else if (cpu_active && cpu_v25) v25_hold_req <= 1'b1;
        else if (!cpu_active && state==IDLE) v25_hold_req <= 1'b0;
    end
    // Program-ROM reads go to the fetch unit, not to a responder.
    wire cpu_rom = rw_n && (SECONDARY ? cpu_addr[23:20]==0 : cpu_addr[23:19]==0);
    // A ROM read's DTACK: at ROM_ACK_AT unless the fetch unit holds the cycle, then at its word.
    logic [1:0] rom_cnt;
    logic rom_ack;
    always_ff @(posedge clk) begin
        if (rst || state!=ROM) begin
            rom_cnt <= 2'd0;
            rom_ack <= 1'b0;
        end else begin
            if (rom_cnt!=ROM_ACK_AT) rom_cnt <= rom_cnt + 2'd1;
            if ((rom_cnt==ROM_ACK_AT && !rom_hold) || rom_ready) rom_ack <= 1'b1;
        end
    end
    // Phases delivered with AS low, for the GP9001's board wait.
    logic [3:0] as_ph;
    always_ff @(posedge clk) begin
        if (rst || as_n) as_ph <= 4'd0;
        else if ((phi1 || phi2) && as_ph!=4'hf) as_ph <= as_ph + 4'd1;
    end
    // A GP9001 cycle waits N whole CPU clocks on the board: no DTACK before 2N+1 phases with AS low.
    wire [1:0] gp_wait = toaplan_profiles::gp_ack_wait(board_id);
    wire board_wait_ok = (!cpu_gp || gp_wait==2'd0 || as_ph>={1'b0,gp_wait,1'b0}+4'd1) && (!cpu_v25 || v25_ack);
    // Reads acknowledge with their own reply; writes from AS, as the board's DTACK gather does. A cycle that
    // starts while an earlier write is still in flight gets no DTACK until IDLE has taken it.
    wire read_ack = cpu_active && open && !held_write && (state==ACK || (state==ROM && rom_ack));
    wire write_ack = !state_owns_bus && !as_n && !rw_n && !iack && (state==IDLE || open);
    wire dtack_n = rst || !((read_ack || write_ack) && board_wait_ok);
    // fx68k samples DTACK at the phi2 after two phases with AS low and at every second phase while it waits:
    // withhold that phi2 while DTACK is late through the core's doing (Toaplan2 B10); a board wait is not debt.
    wire dtack_late = cpu_active && as_ph>=4'd2 && !as_ph[0] && dtack_n && board_wait_ok;
    assign gp_req_valid = !rst && state==SEND && gp_selected;
    assign mem_req_valid = !rst && state==SEND && !gp_selected && (!v25_selected || v25_ack);
    assign gp_rsp_ready = !rst && state==RECEIVE && gp_selected;
    assign mem_rsp_ready = !rst && state==RECEIVE && !gp_selected;
`ifdef TOAPLAN_PROTOCOL_CHECKS
    logic check_gp, check_mem;
    logic [42:0] request_q;
    always_ff @(posedge clk) begin
        if (!rst) begin
            if ((gp_req_valid && mem_req_valid) || (gp_rsp_ready && mem_rsp_ready))
                $fatal(1,"Two main-bus owners");
            if (check_gp && !gp_req_valid) $fatal(1,"GP request withdrawn under stall");
            if (check_mem && !mem_req_valid && !(v25_selected && !v25_ack))
                $fatal(1,"Memory request withdrawn under stall");
            if ((check_gp || check_mem) && request_q!=={req_write,req_lanes,req_addr,req_data})
                $fatal(1,"Main request changed under stall");
            if (sync_hold && (phi1 || phi2 || !as_n || repay_owed!=0 || v25_busy))
                $fatal(1,"Suspended with live bus or phase debt");
        end
        request_q <= {req_write,req_lanes,req_addr,req_data};
        check_gp <= !rst && gp_req_valid && !gp_req_ready;
        check_mem <= !rst && mem_req_valid && !mem_req_ready;
    end
`endif

    generate if (STATE_SERVICE) begin : cpu_state
        wire [63:0] architectural;
        // Spare bits above the low PC. The board adds IRQ4 at bit 63.
        // The repay intent clears while parked; debt and parity survive.
        assign capture_word = capture_valid && state_index==4'd9 ?
            {27'd0,repay_image[25:16],repay_image[1:0],sched_phi1 || sched_phi2,
             phase,fraction,architectural[15:0]} : architectural;
        // RESET holds the peripherals, but the session has already issued its single request.
        logic deferred_start;
        always_ff @(posedge clk)
            deferred_start <= !rst && !cpu_reset_n && (state_start || deferred_start);
        toaplan_fx68k_state snapshot (
            .clk(clk),.rst(rst),.start(cpu_reset_n && (state_start || deferred_start)),.resume(state_resume),
            .private_entry(state_irq_entry),.game_idle(state==IDLE && as_n),
            .nmi(state_nmi),.owns_bus(state_owns_bus),.held(state_held),.fault(state_fault),
            .as_n(as_n),.uds_n(uds_n),.lds_n(lds_n),.rw_n(rw_n),.fc(fc),.addr({cpu_addr,1'b0}),.cpu_data(cpu_dout),
            .dtack_n(state_dtack_n),.vpa_n(state_vpa_n),.bus_data(state_bus_data),.word_index(state_index),
            .capture_request(capture_request),.restore_valid(restore_valid),.restore_word(restore_word),
            .capture_valid(capture_valid),.restore_ready(restore_ready),.capture_word(architectural)
        );
    end else begin : no_cpu_state
        assign {state_nmi,state_owns_bus,state_held,state_fault,capture_valid,restore_ready,capture_word} = '0;
        assign {state_dtack_n,state_vpa_n,state_bus_data} = '0;
    end endgenerate

    // Next state and the held cycle.
    state_t state_d;
    logic gp_selected_d, v25_selected_d, open_d, held_write_d;
    logic [23:0] held_addr_d;
    logic [15:0] held_data_d, cpu_din_d;
    logic [1:0] held_lanes_d;
    always_comb begin
        state_d = state;
        gp_selected_d = gp_selected;
        v25_selected_d = v25_selected;
        open_d = cpu_active && (open || state==IDLE);
        held_addr_d = held_addr;
        held_write_d = held_write;
        held_data_d = held_data;
        held_lanes_d = held_lanes;
        cpu_din_d = cpu_din;
        case (state)
            IDLE: if (cpu_active) begin
                gp_selected_d = cpu_gp;
                v25_selected_d = cpu_v25;
                held_addr_d = {cpu_addr, 1'b0};
                held_write_d = !rw_n;
                held_data_d = cpu_dout;
                held_lanes_d = {!uds_n, !lds_n};
                state_d = cpu_rom ? ROM : SEND;
            end
            SEND: if ((gp_req_valid && gp_req_ready) || (mem_req_valid && mem_req_ready)) state_d = RECEIVE;
            RECEIVE: if (gp_selected ? gp_rsp_valid : mem_rsp_valid) begin
                cpu_din_d = gp_selected ? gp_rsp_data : mem_rsp_data;
                // A posted write whose cycle has already ended goes straight back to IDLE.
                state_d = open && cpu_active ? ACK : IDLE;
            end
            ACK: if (!cpu_active) state_d = IDLE;
            ROM: if (!cpu_active) state_d = IDLE;
            default: state_d = IDLE;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            gp_selected <= 1'b0;
            v25_selected <= 1'b0;
            held_addr <= '0;
            held_write <= 1'b0;
            held_data <= '0;
            held_lanes <= '0;
            cpu_din <= '0;
            open <= 1'b0;
        end else begin
            state <= state_d;
            gp_selected <= gp_selected_d;
            v25_selected <= v25_selected_d;
            held_addr <= held_addr_d;
            held_write <= held_write_d;
            held_data <= held_data_d;
            held_lanes <= held_lanes_d;
            cpu_din <= cpu_din_d;
            open <= open_d;
        end
    end

    wire cpu_dtack_n = state_owns_bus ? state_dtack_n : dtack_n;
    // The CPU's phases: the schedule's, the DTACK-sampling phi2 withheld while DTACK is late, then repay phases.
    t2_cpu_repay repay (
        .clk(clk),.rst(rst),.run(!hold_phases),.hold2(dtack_late),.sched(sched_phi1 || sched_phi2),
        .sched_phi2(sched_phi2),.sched_next(nominal_phase && !hold_phases),.as_n(as_n),.strobe_n({uds_n,lds_n}),
        .dtack_n(cpu_dtack_n),.phi1(phi1),.phi2(phi2),.owed(repay_owed),.owed_max(),.n_repaid(),
        .st_load(load_clock),.st_in(repay_load),.st_out(repay_image)
    );
    wire [15:0] cpu_bus_in = state_owns_bus ? state_bus_data : state==ROM ? rom_data : cpu_din;
    // Cycles the state service answers never start a fetch.
    wire addr_valid;
    assign cpu_addr_valid = addr_valid && !state_owns_bus;
    assign cpu_as = !as_n && !state_owns_bus;
    assign cpu_eab = cpu_addr;
    fx68k u_cpu (
        .s4_repeat(),.bus_start(),.addr_valid(addr_valid),.bus_write(cpu_bus_write),.state_irq_entry(state_irq_entry),.state_stop_wait(state_stop_wait),.state_irq_mask(state_irq_mask),
        .clk(clk), .HALTn(1'b1), .extReset(rst), .pwrUp(rst), .enPhi1(phi1), .enPhi2(phi2),
        .eRWn(rw_n), .ASn(as_n), .LDSn(lds_n), .UDSn(uds_n), .E(), .VMAn(),
        .FC0(fc[0]), .FC1(fc[1]), .FC2(fc[2]), .BGn(), .oRESETn(cpu_reset_n), .oHALTEDn(),
        .DTACKn(cpu_dtack_n), .VPAn(state_owns_bus ? state_vpa_n : !iack),
        .BERRn(1'b1), .BRn(1'b1), .BGACKn(1'b1),
        .IPL0n(cpu_ipl_n[0]), .IPL1n(cpu_ipl_n[1]), .IPL2n(cpu_ipl_n[2]),
        .iEdb(cpu_bus_in), .oEdb(cpu_dout), .eab(cpu_addr)
    );
    // CPU bus pins and ROM wait accounting.
    assign probe = {as_n, uds_n, lds_n, rw_n, fc, cpu_dtack_n, cpu_ipl_n, cpu_addr, cpu_dout, cpu_bus_in,
                    repay_owed, dtack_late, state==ROM && rom_hold};
endmodule
`default_nettype wire

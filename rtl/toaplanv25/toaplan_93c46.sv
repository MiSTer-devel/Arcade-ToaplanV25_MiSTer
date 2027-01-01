// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// Microwire x16 (93C46 or 93C66). The host owns the RAM only while the board is stopped.
module toaplan_93c46 #(
    parameter int ADDR_BITS = 6,
    parameter int PROGRAM_CLOCKS = 324000,
    parameter int BULK_CLOCKS = 486000,
    parameter bit STATE_SERVICE = 1'b0
) (
    input  wire logic        clk, cold_reset, host_owns,
    input  wire logic        cs, sk, di,
    output logic        serial_out, busy, modified,
    input  wire logic        host_read, host_write,
    input  wire logic [ADDR_BITS-1:0]  host_addr,
    input  wire logic [15:0] host_data,
    output logic [15:0] host_q,
    input  wire logic [ADDR_BITS-1:0]  inspect_addr,
    input  wire logic        inspect_read,
    output logic [15:0] inspect_q,

    input  wire logic        state_hold, capture_request, restore_valid,
    input  wire logic [4:0]  state_index,
    input  wire logic [63:0] restore_word,
    output logic        capture_valid, restore_ready,
    output logic [63:0] capture_word
);
    localparam int TIMER_BITS = $clog2(1+(PROGRAM_CLOCKS>BULK_CLOCKS ? PROGRAM_CLOCKS : BULK_CLOCKS));
    typedef enum logic [2:0] {START, HEADER, READ, WRITE, ARMED, PROGRAM, DONE} state_t;
    state_t state;
    logic sk_q, unlocked, bulk;
    wire rise = sk && !sk_q;
    logic [3:0] remaining;
    logic [ADDR_BITS+1:0] header;
    wire [ADDR_BITS+1:0] command = {header[ADDR_BITS:0],di};
    logic [ADDR_BITS-1:0] address, program_addr;
    logic [15:0] shift, program_data, ram_q;
    wire [15:0] memory_q;
    logic [TIMER_BITS-1:0] timer;
    logic read_bit, read_prefetch;
    wire snapshot = !cold_reset && !host_owns && state_hold;
    wire active = !cold_reset && !host_owns && !snapshot;
    wire commit = active && state==PROGRAM && (timer==0 || (bulk && program_addr!={ADDR_BITS{1'b1}}));
    wire state_ram_read,state_ram_write,state_serial_write,state_program_write;
    wire [ADDR_BITS-1:0] state_ram_addr;
    wire [15:0] state_ram_data;
    wire [63:0] serial_word = {(34-3*ADDR_BITS)'(0),shift,program_addr,address,header,remaining,
                              read_prefetch,read_bit,bulk,unlocked,sk_q,state};
    wire [63:0] program_word = {32'(timer),program_data,memory_q};
    wire [ADDR_BITS-1:0] memory_addr = host_owns ? host_addr : state_ram_write ? state_ram_addr : commit ? program_addr : address;
    wire memory_write = (host_owns && host_write && !cold_reset) || commit || state_ram_write;
    wire memory_read = !memory_write && !snapshot && (!host_owns || host_read);
    (* ramstyle = "M10K" *) logic [15:0] memory [0:(1<<ADDR_BITS)-1];

    generate if (STATE_SERVICE) begin : eeprom_state
        typedef enum logic [1:0] {IDLE, ISSUE, RESPONSE, COMPLETE} phase_t;
        phase_t phase;
        logic writing;
        logic [1:0] beat;
        logic [ADDR_BITS-1:0] cell_addr;
        logic use_restored_prefetch=1'b0;
        logic [15:0] restored_prefetch;
        assign memory_q = use_restored_prefetch ? restored_prefetch : ram_q;
        // Keep the restored value until a normal read replaces the RAM output.
        always_ff @(posedge clk) begin
            if (state_program_write) begin
                use_restored_prefetch <= 1'b1;
                restored_prefetch <= restore_word[15:0];
            end else if (memory_read) use_restored_prefetch <= 1'b0;
        end
        assign state_ram_addr = cell_addr;
        assign state_ram_data = capture_word[15:0];
        assign state_ram_read = snapshot && phase==ISSUE && !writing;
        assign state_ram_write = snapshot && phase==ISSUE && writing;
        assign state_serial_write = snapshot && phase==IDLE && restore_valid && state_index==5'd16;
        assign state_program_write = snapshot && phase==IDLE && restore_valid && state_index==5'd17;
        assign capture_valid = snapshot && phase==COMPLETE && !writing;
        assign restore_ready = snapshot && phase==COMPLETE && writing;
        always_ff @(posedge clk) begin
            if (!snapshot) phase <= IDLE;
            else case (phase)
                IDLE: if ((capture_request || restore_valid) && state_index<5'd18) begin
                    writing <= restore_valid;
                    beat <= 0;
                    cell_addr <= {state_index[3:0],2'b00};
                    capture_word <= restore_valid ? restore_word : state_index==5'd16 ? serial_word : program_word;
                    phase <= state_index[4] ? COMPLETE : ISSUE;
                end
                ISSUE: phase <= RESPONSE;
                RESPONSE: begin
                    capture_word <= writing ? capture_word>>16 : {inspect_q,capture_word[63:16]};
                    if (beat==3) phase <= COMPLETE;
                    else begin beat <= beat+1'b1; cell_addr <= cell_addr+1'b1; phase <= ISSUE; end
                end
                COMPLETE: phase <= IDLE;
            endcase
        end
    end else begin : no_eeprom_state
        assign memory_q = ram_q;
        assign {state_ram_read,state_ram_write,state_serial_write,state_program_write,state_ram_addr,state_ram_data,
                capture_valid,restore_ready,capture_word}='0;
    end endgenerate

    initial for (int i=0; i<(1<<ADDR_BITS); i++) memory[i] = 16'hffff;
    // A paused upload sees the accepted program's final value; state capture always reads the physical cells.
    logic [15:0] inspect_ram_q;
    logic inspect_program;
    assign inspect_q = inspect_program ? program_data : inspect_ram_q;
    always @(posedge clk) begin
        if (memory_write) memory[memory_addr] <= host_owns ? host_data : state_ram_write ? state_ram_data : program_data;
        if (memory_read) ram_q <= memory[memory_addr];
        if (state_ram_read || inspect_read) begin
            inspect_ram_q <= memory[state_ram_read ? state_ram_addr : inspect_addr];
            inspect_program <= !state_ram_read && snapshot && busy && (bulk || program_addr==inspect_addr);
        end
    end
    assign host_q = memory_q;
    assign busy = state==PROGRAM;
    assign serial_out = !cs || host_owns || cold_reset ? 1'b1 : !busy && (state!=READ || read_bit);

    always_ff @(posedge clk) begin
        modified <= commit;
        if (!snapshot) sk_q <= sk;
        if (cold_reset || host_owns) begin
            state <= START;
            unlocked <= 1'b0;
            read_prefetch <= 1'b0;
            bulk <= 1'b0;
            timer <= '0;
        end else if (snapshot) begin
            if (state_serial_write) begin
                {shift,program_addr,address,header,remaining,read_prefetch,read_bit,bulk,unlocked,sk_q} <= restore_word[29+3*ADDR_BITS:3];
                state <= state_t'(restore_word[2:0]);
            end
            if (state_program_write) begin
                program_data <= restore_word[31:16];
                timer <= restore_word[32+:TIMER_BITS];
            end
        end else if (state==PROGRAM) begin
            if (timer!=0) timer <= timer-1'b1;
            if (commit) begin
                if (bulk && program_addr!={ADDR_BITS{1'b1}}) program_addr <= program_addr+1'b1;
                else if (cs) state <= DONE;
                else state <= START;
            end
        end else if (!cs) begin
            read_prefetch <= 1'b0;
            if (state==ARMED && unlocked) begin
                timer <= TIMER_BITS'(bulk ? BULK_CLOCKS-1 : PROGRAM_CLOCKS-1);
                state <= PROGRAM;
            end else state <= START;
        end else begin
            case (state)
                START: if (rise && di) begin
                    remaining <= 4'(ADDR_BITS+1);
                    header <= '0;
                    state <= HEADER;
                end
                HEADER: if (rise) begin
                    header <= command;
                    remaining <= remaining-4'd1;
                    if (remaining==0) begin
                        program_addr <= command[ADDR_BITS-1:0];
                        bulk <= 1'b0;
                        case (command[ADDR_BITS+:2])
                            2'b10: begin
                                address <= command[ADDR_BITS-1:0];
                                read_bit <= 1'b0;
                                read_prefetch <= 1'b1;
                                remaining <= 4'd15;
                                state <= READ;
                            end
                            2'b01: begin
                                remaining <= 4'd15;
                                state <= WRITE;
                            end
                            2'b11: begin
                                program_data <= 16'hffff;
                                state <= ARMED;
                            end
                            default: case (command[ADDR_BITS-1-:2])
                                2'b00: begin unlocked <= 1'b0; state <= DONE; end
                                2'b11: begin unlocked <= 1'b1; state <= DONE; end
                                2'b10: begin
                                    bulk <= 1'b1;
                                    program_addr <= '0;
                                    program_data <= 16'hffff;
                                    state <= ARMED;
                                end
                                2'b01: begin
                                    bulk <= 1'b1;
                                    program_addr <= '0;
                                    remaining <= 4'd15;
                                    state <= WRITE;
                                end
                            endcase
                        endcase
                    end
                end
                READ: if (rise) begin
                    read_bit <= read_prefetch ? memory_q[15] : shift[15];
                    shift <= read_prefetch ? {memory_q[14:0],1'b0} : {shift[14:0],1'b0};
                    remaining <= remaining-4'd1;
                    read_prefetch <= remaining==0;
                    if (remaining==0) address <= address+1'b1;
                end
                WRITE: if (rise) begin
                    shift <= {shift[14:0],di};
                    remaining <= remaining-4'd1;
                    if (remaining==0) begin
                        program_data <= {shift[14:0],di};
                        state <= ARMED;
                    end
                end
                default: ; // ARMED/DONE wait for chip select to drop.
            endcase
        end
    end
endmodule
`default_nettype wire

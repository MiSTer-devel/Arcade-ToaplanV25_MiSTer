// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// TP-026 RAM adapter for the independent Raizing text producer and scanout.
module toaplan_text #(
    parameter bit STATE_SERVICE=1'b0
) (
    input  wire logic        clk, rst, pixel_ce,
    input  wire logic [8:0]  x, y,
    input  wire logic        cpu_access, cpu_write,
    input  wire logic [23:0] cpu_addr,
    input  wire logic [15:0] cpu_data,
    input  wire logic [1:0]  cpu_lanes,
    output logic [15:0] cpu_word,
    input  wire logic        cabinet_mode, cabinet_en, scan_en,
    input  wire logic [14:0] cabinet_addr, scan_addr,
    input  wire logic [15:0] cabinet_data,
    input  wire logic [1:0]  cabinet_lanes,
    output logic [15:0] cabinet_q, scan_q,
    output logic [10:0] pixel,
    output logic        fault,
    input  wire logic        state_owns, capture_request, restore_valid,
    input  wire logic [13:0] state_index,
    input  wire logic [63:0] restore_word,
    output logic        capture_valid, restore_ready,
    output logic [63:0] capture_word
);
    wire private_owner = STATE_SERVICE && state_owns;
    wire state_access, state_write;
    wire [23:0] state_addr;
    wire [15:0] state_data;
    generate if (STATE_SERVICE) begin : text_state
        toaplan_state_text snapshot (
            .clk(clk),.rst(rst),.owned(private_owner),.word_index(state_index),
            .capture_request(capture_request),.restore_valid(restore_valid),.restore_word(restore_word),
            .capture_valid(capture_valid),.restore_ready(restore_ready),.capture_word(capture_word),
            .text_access(state_access),.text_write(state_write),.text_addr(state_addr),
            .text_data(state_data),.text_q(cpu_word)
        );
    end else begin : no_text_state
        assign {state_access,state_write,state_addr,state_data,capture_valid,restore_ready,capture_word}='0;
    end endgenerate
    wire port_access = private_owner ? state_access : cpu_access;
    wire [23:0] port_addr = private_owner ? state_addr : cpu_addr;
    wire [15:0] port_data = private_owner ? state_data : cpu_data;
    function automatic logic [3:0] banks(input logic [23:0] addr);
        return {addr[23:16]==8'h60, addr[23:9]==15'h2818,
                addr[23:9]==15'h2810, addr[23:13]==11'h280};
    endfunction
    // Bank enables do not need to wait for the shared address mux.
    wire [3:0] cpu_bank = (!private_owner && cpu_access) ? banks(cpu_addr) : 4'b0;
    wire [3:0] state_bank = (private_owner && state_access) ? banks(state_addr) : 4'b0;
    wire [3:0] bank_access = cpu_bank | state_bank;
    logic [3:0] reply;
    wire [3:0][15:0] cpu_q;
    always_ff @(posedge clk) if (port_access) reply <= bank_access;
    assign cpu_word = reply[0] ? cpu_q[0] : reply[1] ? cpu_q[1] : reply[2] ? cpu_q[2] : cpu_q[3];

    wire sel_req, scr_req, txt_req, gly_req;
    wire [8:0] sel_addr, scr_addr;
    wire [11:0] txt_addr;
    wire [9:0] gly_code;
    wire [2:0] gly_row;
    wire [15:0] sel_word, scr_word, txt_word;
    wire [31:0] glyph_word;
    logic [3:0] response;
    logic forward_pose=1'b0;
    wire [1:0] lanes = private_owner ? {2{state_write}} : cpu_write ? cpu_lanes : 2'b00;
    always_ff @(posedge clk) begin
        response <= rst ? 4'b0 : {gly_req,txt_req,scr_req,sel_req};
        if (bank_access[1] && port_addr[8:1]==0 && lanes[1]) forward_pose <= port_data[15];
    end

    toaplan_text_ram #(.AW(12)) map (
        .clk(clk),.cpu_en(bank_access[0]),.cpu_addr(port_addr[12:1]),
        .cpu_data(port_data),.cpu_lanes(lanes),.cpu_q(cpu_q[0]),
        .video_en(txt_req),.video_addr({1'b0,txt_addr[10:0]}),.video_q(txt_word)
    );
    toaplan_text_ram #(.AW(8)) line_select (
        .clk(clk),.cpu_en(bank_access[1]),.cpu_addr(port_addr[8:1]),
        .cpu_data(port_data),.cpu_lanes(lanes),.cpu_q(cpu_q[1]),
        .video_en(sel_req),.video_addr(sel_addr[7:0]),.video_q(sel_word)
    );
    toaplan_text_ram #(.AW(8)) line_scroll (
        .clk(clk),.cpu_en(bank_access[2]),.cpu_addr(port_addr[8:1]),
        .cpu_data(port_data),.cpu_lanes(lanes),.cpu_q(cpu_q[2]),
        .video_en(scr_req),.video_addr(scr_addr[7:0]),.video_q(scr_word)
    );
    wire [12:0] glyph_addr = {gly_code,gly_row};
    // Each glyph row uses the low byte of four 68K words.
    wire [3:0][15:0] glyph_cpu_q, glyph_video;
    // The four 16 KiB character banks on FixEight double as DT7's
    // 0x500000-0x50ffff window. Board selection is fixed during play.
    // Both clients use a byte-enabled CPU port and a read-only scan port.
    wire [14:0] word_addr = cabinet_mode ? cabinet_addr : port_addr[15:1];
    wire [15:0] word_data = cabinet_mode ? cabinet_data : port_data;
    wire [1:0] word_lanes = cabinet_mode ? cabinet_lanes : lanes;
    logic [1:0] glyph_select, scan_bank;
    always_ff @(posedge clk) begin
        if (cabinet_mode ? cabinet_en : bank_access[3]) glyph_select <= word_addr[1:0];
        if (scan_en) scan_bank <= scan_addr[1:0];
    end
    assign cpu_q[3] = glyph_cpu_q[glyph_select];
    assign cabinet_q = cpu_q[3];
    assign scan_q = glyph_video[scan_bank];
    genvar i;
    generate for (i=0; i<4; i=i+1) begin : glyph_lane
        localparam logic [1:0] WORD_INDEX=2'(i);
        wire fx_en = (cpu_bank[3] && cpu_addr[2:1]==WORD_INDEX) ||
                     (state_bank[3] && state_addr[2:1]==WORD_INDEX);
        wire enable = cabinet_mode ? cabinet_en && cabinet_addr[1:0]==WORD_INDEX : fx_en;
        wire scan = cabinet_mode ? scan_en && scan_addr[1:0]==WORD_INDEX : gly_req;
        toaplan_text_ram #(.AW(13)) bank (
            .clk(clk),.cpu_en(enable),.cpu_addr(word_addr[14:2]),
            .cpu_data(word_data),.cpu_lanes(word_lanes),.cpu_q(glyph_cpu_q[i]),
            .video_en(scan),.video_addr(cabinet_mode ? scan_addr[14:2] : glyph_addr),.video_q(glyph_video[i])
        );
        assign glyph_word[31-i*8-:8] = glyph_video[i][7:0];
    end endgenerate

    wire [8:0] next_y = y==toaplan_profiles::RASTER_LAST_Y ? 9'd0 : y+9'd1;
    wire start = !rst && pixel_ce && x==0 && next_y<9'd240;
    wire publish = !rst && pixel_ce && x==9'd431 && next_y<9'd240;
    wire producer_ready, scanout_ready, producer_fault, scanout_fault;
    wire pixel_valid, opaque, line_done;
    wire [15:0] pixel_tag;
    wire [8:0] pixel_x;
    wire [10:0] palette;
    logic missed_start;
    always_ff @(posedge clk) begin
        if (rst) missed_start <= 1'b0;
        else if (start && !(producer_ready && scanout_ready)) missed_start <= 1'b1;
    end
    assign fault = producer_fault || scanout_fault || missed_start;

    // TP-026 scrolls by 0x1d5 forward and 0x16a reversed: start at X 0 or 319 modulo 512.
    txrow_engine #(.POSE1_XOFF(9'd43),.POSE0_XOFF(9'd469)) producer (
        .clk(clk),.rst(rst),.drain(1'b0),.flush(1'b0),.idle(),.busy(),.proto_err(producer_fault),
        .line_valid(start && scanout_ready),.line_ready(producer_ready),.line_y(next_y),.line_job({7'd0,next_y}),
        .sel_req_valid(sel_req),.sel_req_ready(1'b1),.sel_req_addr(sel_addr),
        .sel_rsp_valid(response[0]),.sel_rsp_data({forward_pose,7'd0,sel_word[7:0]}),
        .scr_req_valid(scr_req),.scr_req_ready(1'b1),.scr_req_addr(scr_addr),
        .scr_rsp_valid(response[1]),.scr_rsp_data(scr_word),
        .txt_req_valid(txt_req),.txt_req_ready(1'b1),.txt_req_addr(txt_addr),
        .txt_rsp_valid(response[2]),.txt_rsp_data(txt_word),
        .gly_req_valid(gly_req),.gly_req_ready(1'b1),.gly_req_code(gly_code),.gly_req_row(gly_row),
        .gly_rsp_valid(response[3]),.gly_rsp_data(glyph_word),
        .pix_valid(pixel_valid),.pix_job(pixel_tag),.pix_x(pixel_x),.pix_pal(palette),.pix_opaque(opaque),.line_done(line_done)
    );
    rztext_scanout lines (
        .clk(clk),.reset(rst),.drain(1'b0),.row_valid(start && producer_ready),.row_tag({7'd0,next_y}),
        .row_y(next_y),.row_ready(scanout_ready),.pix_valid(pixel_valid),.pix_tag(pixel_tag),.pix_x(pixel_x),
        .pix_pal(palette),.pix_opaque(opaque),.line_done(line_done),.producer_fault(producer_fault),
        .publish(publish),.publish_y(next_y),.scan_y(y),.scan_x(x),.active(1'b1),
        .pixel_ce(1'b1),.text_pixel(pixel),.idle(),.fault(scanout_fault)
    );
endmodule

module toaplan_text_ram #(parameter int AW=8) (
    input  wire logic          clk, cpu_en, video_en,
    input  wire logic [AW-1:0] cpu_addr, video_addr,
    input  wire logic [15:0]   cpu_data,
    input  wire logic [1:0]    cpu_lanes,
    output logic [15:0]   cpu_q, video_q
);
`ifdef TOAPLAN_M10K
    // CPU port never reads its own write; scanout reads the old word.
    altsyncram #(
        .intended_device_family("Cyclone V"),.ram_block_type("M10K"),.operation_mode("BIDIR_DUAL_PORT"),
        .width_a(16),.widthad_a(AW),.numwords_a(1<<AW),.width_byteena_a(2),.byte_size(8),
        .width_b(16),.widthad_b(AW),.numwords_b(1<<AW),.width_byteena_b(2),
        .address_reg_b("CLOCK0"),.rdcontrol_reg_b("CLOCK0"),
        .indata_reg_b("CLOCK0"),.wrcontrol_wraddress_reg_b("CLOCK0"),.byteena_reg_b("CLOCK0"),
        .outdata_reg_a("UNREGISTERED"),.outdata_reg_b("UNREGISTERED"),
        .power_up_uninitialized("FALSE"),.read_during_write_mode_mixed_ports("OLD_DATA"),
        .read_during_write_mode_port_a("DONT_CARE"),.read_during_write_mode_port_b("DONT_CARE")
    ) storage (
        .clock0(clk),.address_a(cpu_addr),.data_a(cpu_data),.byteena_a(cpu_lanes),
        .wren_a(cpu_en && |cpu_lanes),.rden_a(cpu_en && cpu_lanes==0),.q_a(cpu_q),
        .address_b(video_addr),.data_b(16'd0),.byteena_b(2'b11),.wren_b(1'b0),.rden_b(video_en),.q_b(video_q)
    );
`else
    logic [15:0] memory [0:(1<<AW)-1];
    initial for (int i=0; i<(1<<AW); i++) memory[i]='0;
    always @(posedge clk) begin
        if (cpu_en) begin
            if (cpu_lanes==0) cpu_q <= memory[cpu_addr];
            else for (int i=0; i<2; i++)
                if (cpu_lanes[i]) memory[cpu_addr][8*i+:8] <= cpu_data[8*i+:8];
        end
        if (video_en) video_q <= memory[video_addr];
    end
`endif
endmodule
`default_nettype wire

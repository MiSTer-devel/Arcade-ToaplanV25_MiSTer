// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
// Pack adjacent source scanlines into a single DDR word. In portrait
// coordinates these are horizontal neighbours. The first 120 words of
// each output row hold the first monitor and the next 120 hold the other.
module toaplan_dt7_pair (
    input wire logic clk, reset, pixel_ce, display_blank,
    input wire logic [8:0] x, y,
    input wire logic [1:0][23:0] rgb,
    input wire logic drained, drop,
    output logic enabled, write,
    output logic [31:0] base,
    output logic [28:0] addr,
    output logic [63:0] data
);
    // Screen rotation owns 0x24000000..0x257fffff. Use three 1 MiB pages
    // above the stock 320x240 image and publish complete banks at VBL.
    localparam logic [11:0] PAGE = 12'h244;
    logic [1:0] front, back, posted;
    logic complete, captured, blank_q, damaged;
    wire swap = display_blank && !blank_q && complete;
    assign base = {PAGE+{10'd0,front},20'd0};

    (* ramstyle="M10K" *) logic [47:0] previous[0:319];
    logic [1:0][23:0] even;
    logic [8:0] column, line;
    logic dot;
    logic [1:0] send;
    logic [1:0][63:0] packed_pixels;
    logic [16:0] line_word;
    wire [8:0] row = column;
    wire visible = column<320 && line<240;
    function automatic logic [31:0] pixel(input logic [23:0] c);
        return {8'd0,c[7:0],c[15:8],c[23:16]};
    endfunction
    assign write = !reset && (|send);
    assign data = packed_pixels[send[1]];
    assign addr = {PAGE+{10'd0,back},line_word+(send[1] ? 17'd120 : 17'd0)};
    always_ff @(posedge clk) begin
        dot <= pixel_ce && !reset;
        if (pixel_ce) begin
            column <= x;
            line <= y;
            if (x<320 && y[0]) even <= previous[x];
        end
        if (dot && visible && !line[0]) previous[column] <= rgb;
        if (dot && visible && line[0]) begin
            line_word <= {row,8'd0}-{4'd0,row,4'd0}+(17'd119-{9'd0,line[8:1]});
            for (int p=0; p<2; p++)
                packed_pixels[p] <= {pixel(even[p]),pixel(rgb[p])};
        end
        blank_q <= display_blank;
        if (reset) begin
            send <= 0;
            enabled <= 0;
            captured <= 0;
            complete <= 0;
            damaged <= 0;
            front <= 0;
            back <= 1;
            posted <= 2;
        end else begin
            send <= {send[0],dot && visible && line[0] && captured};
            if (drop) damaged <= 1;
            if (swap) begin
                front <= posted;
                enabled <= 1;
                complete <= 0;
            end
            if (pixel_ce && x==0 && y==0) begin
                captured <= 1;
                damaged <= 0;
            end
            if (pixel_ce && x==431 && y==239 && captured) begin
                captured <= 0;
                if (drained && !damaged && !drop) begin
                    posted <= back;
                    complete <= 1;
                    // Bank indices sum to three. Reuse an unpresented bank
                    // if the HDMI scan is slower than the native raster.
                    back <= 2'd3-back-(swap ? posted : front);
                end
            end
        end
    end
endmodule
`default_nettype wire

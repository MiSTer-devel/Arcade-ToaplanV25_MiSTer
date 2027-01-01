// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
module toaplan_video (
    input  wire logic                     clk, rst, pixel_ce,
    input  wire logic                     sync_rst,       // platform reset for the display syncs
    input  var toaplan_profiles::board_t  board_id,
    input  wire logic [1:0]               gp_present,
    input  wire logic [8:0]               x, y,
    input  wire logic                     visible, hsync_n, vsync_n, vblank_start,
    input  wire logic [1:0][255:0]        gp_registers,
    input  wire logic [1:0][15:0]         gp_flip,
    output logic [1:0][2:0]          tile_read,
    output logic [1:0][2:0][9:0]     tile_index,
    input  wire logic [1:0][2:0]          tile_valid,
    input  wire logic [1:0][2:0][31:0]    tile_pair,
    output logic [1:0]               object_read,
    output logic [1:0][7:0]          object_index,
    input  wire logic [1:0]               object_valid,
    input  wire logic [1:0][63:0]         object_entry,
    output wire [1:0][1:0] gfx_plane,
    output logic [3:0]               gfx_req_valid,
    input  wire logic [3:0]               gfx_req_ready,
    output logic [3:0][21:0]         gfx_byte_addr,
    output logic [3:0][7:0]          gfx_req_tag,
    input  wire logic [3:0]               gfx_rsp_valid,
    output logic [3:0]               gfx_rsp_ready,
    input  wire logic [3:0][31:0]         gfx_rsp_data,
    input  wire logic [3:0][7:0]          gfx_rsp_tag,
    output logic [1:0]               tile_miss, object_miss,
    output logic [1:0][14:0]         fault,
    output wire [1:0][10:0]      monitors,
    output logic [10:0]              palette_addr,
    input  wire logic [15:0]              palette_word,
    output logic [23:0]              rgb,
    output logic                     de, hs, vs,
    output logic [1:0]               tile_done, object_done
);
    logic [1:0][10:0] index;
    genvar g;
    generate for (g=0; g<2; g=g+1) begin : gp_worker
        wire gp_reset = rst || !gp_present[g];
        wire [1:0] rom_high_mask = toaplan_profiles::gp_rom_mask(board_id,1'(g));
        wire [14:0] tile, sprite;
        // Independent ordered lanes. Low bit selects the GP on either pair.
        localparam int SPRITE = g, TILE = g+2;
        wire request_tile, request_sprite;
        assign gfx_req_valid[SPRITE] = !gp_reset && request_sprite;
        assign gfx_req_valid[TILE] = !gp_reset && request_tile;
        wire flip_x = gp_flip[g][6];
        wire flip_y = gp_flip[g][7];
        wire [8:0] origin_x = flip_x ? 9'h17b : 9'h1cc;
        wire [8:0] origin_y = flip_y ? 9'h108 : 9'h1ef;
        // The tile layers take the live scroll and flip registers on every board (B19).
        wire [101:0] tile_pose = {gp_flip[g][5:0],gp_registers[g][95:0]};

        toaplan_tile_scan tiles (
            .clk(clk),.rst(gp_reset),.enabled(gp_present[g]),.pixel_ce(pixel_ce),.x(x),.y(y),
            .rom_high_mask(rom_high_mask),.scroll(tile_pose[95:0]),.flip(tile_pose[101:96]),
            .desc_en(tile_read[g]),.desc_index(tile_index[g]),.desc_valid(tile_valid[g]),.desc_pair(tile_pair[g]),
            .gfx_req_valid(request_tile),.gfx_req_ready(gfx_req_ready[TILE]),.gfx_req_plane(gfx_plane[g]),
            .gfx_byte_addr(gfx_byte_addr[TILE]),.gfx_req_tag(gfx_req_tag[TILE]),
            .gfx_rsp_valid(gfx_rsp_valid[TILE]),.gfx_rsp_ready(gfx_rsp_ready[TILE]),
            .gfx_rsp_data(gfx_rsp_data[TILE]),.gfx_rsp_tag(gfx_rsp_tag[TILE]),
            .pixel(tile),.source_id(),.missed(tile_miss[g]),.fault(fault[g][12:0]),.probe_finished(tile_done[g])
        );
        toaplan_object_video objects (
            .clk(clk),.rst(gp_reset),.pixel_ce(pixel_ce),.rom_high_mask(rom_high_mask),.x(x),.y(y),
            .capture_start(vblank_start),.scroll_x(gp_registers[g][111:96]),.scroll_y(gp_registers[g][127:112]),
            .flip_x(flip_x),.flip_y(flip_y),.origin_x(origin_x),.origin_y(origin_y),
            .live_read(object_read[g]),.live_index(object_index[g]),.live_valid(object_valid[g]),.live_entry(object_entry[g]),
            .gfx_valid(request_sprite),.gfx_ready(gfx_req_ready[SPRITE]),.gfx_addr(gfx_byte_addr[SPRITE]),
            .gfx_tag(gfx_req_tag[SPRITE]),.gfx_response(gfx_rsp_valid[SPRITE]),.gfx_consume(gfx_rsp_ready[SPRITE]),
            .gfx_data(gfx_rsp_data[SPRITE]),.gfx_response_tag(gfx_rsp_tag[SPRITE]),
            .pixel(sprite),.missed(object_miss[g]),.fault(fault[g][13]),.probe_finished(object_done[g])
        );
        // Keep the stray-response diagnostic, now per independent owner.
        wire [1:0] take = {gfx_req_valid[SPRITE] && gfx_req_ready[SPRITE],
                           gfx_req_valid[TILE] && gfx_req_ready[TILE]};
        wire [1:0] pop = {gfx_rsp_valid[SPRITE] && gfx_rsp_ready[SPRITE],
                          gfx_rsp_valid[TILE] && gfx_rsp_ready[TILE]};
        logic [1:0] live;
        always_ff @(posedge clk) begin
            if (gp_reset) begin
                live <= '0;
                fault[g][14] <= 1'b0;
            end else begin
                live <= (live & ~pop) | take;
                if (|(pop & ~live)) fault[g][14] <= 1'b1;
            end
        end
        // Tile winner already carries an even priority. The sprite's full
        // priority selected it within the object line before this comparison.
        // Register the within-GP winner before the board mixer. Line RAM
        // outputs settle early in the 12-clock dot; palette reads stay live.
        always_ff @(posedge clk) begin
            if (gp_reset) index[g] <= 11'd0;
            else index[g] <= sprite[3:0]!=0 && (tile[3:0]==0 || sprite[14:11]>=tile[14:11]) ?
                             sprite[10:0] : tile[10:0];
        end
    end endgenerate
    toaplan_profiles::features_t straps;
    assign straps = toaplan_profiles::features(board_id);
    assign monitors = index;
    wire dogyuun_overlay = straps.gp_overlay;
    toaplan_pixel_mix mix (.gp1_present(gp_present[1]),.gp0_overlay(dogyuun_overlay),
        .gp0_index(index[0]),.gp1_index(index[1]),.index(palette_addr));
    toaplan_rgb output_dot (.clk(clk),.rst(rst),.sync_rst(sync_rst),.pixel_ce(pixel_ce),.visible(visible),
        .hsync_n(hsync_n),.vsync_n(vsync_n),.color(palette_word),.rgb(rgb),.de(de),.hs(hs),.vs(vs));
endmodule
`default_nettype wire

// SPDX-License-Identifier: GPL-3.0-or-later
`default_nettype none
module toaplan_controls (
    input  wire logic                   clk, rst,
    input  var toaplan_profiles::board_t board_id,
    input  wire logic                   service_test,
    input  wire logic [10:0]            ps2_key,
    input  wire logic [2:0][31:0]       joy,
    output logic [7:0]             player1, player2, player3, system_inputs,
    output logic [7:0]             system_b,
    output logic                   pause_button
);
    import toaplan_profiles::*;
    localparam int START=7, COIN=8, PAUSE=9, SOLO_START=14;
    // The loader settles the profile in reset; live controls remain combinational.
    features_t straps;
    always_ff @(posedge clk) if (rst) straps <= features(board_id);
    logic [2:0][6:0] keys;
    logic [2:0] key_start, key_coin;
    logic test_key, service2;
    logic key_pause, tilt, service, last_key;
    wire pressed=ps2_key[9];
    always_ff @(posedge clk) begin
        last_key <= ps2_key[10];
        if (rst) begin
            {test_key,service2} <= '0;
            keys <= '0;
            key_start <= '0;
            key_coin <= '0;
            {key_pause,tilt,service} <= '0;
        end else if (ps2_key[10]!=last_key) begin
            case (ps2_key[8:0])
                9'h174: keys[0][0] <= pressed; // Arrow keys, Ctrl, Alt, Space.
                9'h16b: keys[0][1] <= pressed;
                9'h172: keys[0][2] <= pressed;
                9'h175: keys[0][3] <= pressed;
                9'h014: keys[0][4] <= pressed;
                9'h011: keys[0][5] <= pressed;
                9'h029: keys[0][6] <= pressed;
                9'h034: keys[1][0] <= pressed; // G/D/F/R, A/S/Q.
                9'h023: keys[1][1] <= pressed;
                9'h02b: keys[1][2] <= pressed;
                9'h02d: keys[1][3] <= pressed;
                9'h01c: keys[1][4] <= pressed;
                9'h01b: keys[1][5] <= pressed;
                9'h015: keys[1][6] <= pressed;
                9'h04b: keys[2][0] <= pressed; // L/J/K/I, right Ctrl/Shift.
                9'h03b: keys[2][1] <= pressed;
                9'h042: keys[2][2] <= pressed;
                9'h043: keys[2][3] <= pressed;
                9'h114: keys[2][4] <= pressed;
                9'h059: keys[2][5] <= pressed;
                9'h016: key_start[0] <= pressed; // 1-3: Start. 5-7: Coin.
                9'h01e: key_start[1] <= pressed;
                9'h026: key_start[2] <= pressed;
                9'h02e: key_coin[0] <= pressed;
                9'h036: key_coin[1] <= pressed;
                9'h03d: key_coin[2] <= pressed;
                9'h04d: key_pause <= pressed;
                9'h02c: tilt <= pressed;
                9'h046: service <= pressed;
                9'h045: service2 <= pressed;
                9'h006: test_key <= pressed;
                default: ;
            endcase
        end
    end

    logic [2:0][6:0] play;
    logic [2:0] start,coin;
    always_comb begin
        for (int p=0; p<3; p++) begin
            play[p] = keys[p];
            if (&keys[p][1:0]) play[p][1:0] = 0;
            if (&keys[p][3:2]) play[p][3:2] = 0;
            play[p] = play[p] | joy[p][6:0];
            start[p] = key_start[p] || joy[p][START];
            coin[p] = key_coin[p] || joy[p][COIN];
        end
    end

    wire extra_start = straps.solo_start && joy[0][SOLO_START];
    wire claimed = start[1] || (|play[1]);
    logic solo, last_extra;
    always_ff @(posedge clk) begin
        last_extra <= extra_start;
        if (rst || !straps.solo_start || start[0] || claimed) solo <= 1'b0;
        else if (extra_start && !last_extra) solo <= 1'b1;
    end
    wire solo_active = solo && !start[0] && !claimed;

    // Board ports stay in cabinet coordinates, independent of HDMI presentation.
    function automatic logic [3:0] directions(input logic [3:0] d);
        return {d[0],d[1],d[2],d[3]};
    endfunction
    wire [6:0] p1 = solo_active ? 7'd0 : play[0];
    wire [6:0] p2 = solo_active ? play[0] : play[1];
    wire dt7 = board_id==DT7;
    assign player1 = {dt7 && start[0],straps.third_action && p1[6],p1[5:4],directions(p1[3:0])};
    assign player2 = {dt7 && start[1],straps.third_action && p2[6],p2[5:4],directions(p2[3:0])};
    assign player3 = straps.third_player ? {service,start[2],play[2][5:4],directions(play[2][3:0])} : 8'd0;
    // Coin 1 and 2 belong to the first seat, coin 3 and 4 to the second.
    assign system_b = {1'b0,tilt,1'b0,joy[1][10] || service2,3'b000,key_coin[2] || joy[1][COIN]};
    assign system_inputs = dt7 ? {service_test || test_key,tilt,1'b0,service || joy[0][10],1'b0,key_coin[1],1'b0,coin[0]} :
                           {1'b0,start[1] || extra_start,start[0],coin[1:0],service_test,tilt,
                            straps.third_player ? coin[2] : service};
    assign pause_button = key_pause || joy[0][PAUSE] || joy[1][PAUSE] || joy[2][PAUSE];
endmodule
`default_nettype wire

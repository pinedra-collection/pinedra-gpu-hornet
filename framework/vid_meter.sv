// vid_meter.sv - What the core's video looks like, for main
// Changed for this core (framework/README.md).
// (doc/FRAMEWORK_INTERFACE.md section 3.1)
//
// Main asks with command 0x23 and reads eighteen words; from them it reports the mode and
// sets the HDMI mode again when the core's video has changed. All of it is counted here, on the
// core's 64 MHz, the times in steps of 10 ns (`tk`): a time is right within one step.
//
//   W1         [7:0] a counter that goes up once the width, the height or the framebuffer's
//              size (the "new mode" of section 13.3), or the core's line or field length
//              (`retimed`, section 25), or whether it reports a ratio for the picture
//              (`fill`, section 26), has changed and then stayed for 15 fields; [8]
//              interlaced: one of the last two fields was the one of the lower lines; [9]
//              rotated: never
//   W2, W3     pixels of the field's first active line
//   W4, W5     active lines: of the field, or of the last two when interlaced
//   W6, W7     clocks from one horizontal sync to the next
//   W8, W9     clocks from one vertical sync to the next
//   W10, W11   clocks the first active line's data enable lasts
//   W12, W13   clocks from one vertical sync of HDMI to the next
//   W14, W15   the same as W10 in this clock
//              (both to the nearest 16 clocks)
//   W16        clocks a pixel
//   W17        clocks from the horizontal sync's end to the first active line's start
//   W18        horizontal syncs that end between the vertical sync's end and the field's first
//              active pixel; interlaced: the smaller count of the last two fields (the two
//              fields' syncs lie half a line apart, so their counts differ by one, and main,
//              which reads the words once at the core's start, is to find one number whichever
//              field has just ended: 16 at 480i, 19 at 576i)
//
// The words change together, when a field ends, and not while `hold` says main is talking:
// main reads them as they stood.
//
//
// The "new mode" (13.3) is a change of `key` from one field's end to the next: `nm` toggles
// when the framebuffer's size changes (as before section 25), `rt` when the core says with
// `retimed` (a clock's pulse, at most one a field) that its video's line or field length has
// changed. Two bits, so that a size change and a pulse in the same field (a program's start
// may bring both) cannot cancel. A third, `pf`, is the core's level `fill` itself ("Full
// screen", section 26: no ratio reported for the picture), a clock late: it changes, either
// way, exactly when the level does, as a toggle would, and cannot cancel the other two
// either. (The level back where it was by the field's end is no change, as for the toggles.)

module vid_meter #(
    parameter int CLK_MHZ = 64                       // the clock's rate, 51 to 99
) (
    input  logic         clk,
    input  logic         rst,
    input  logic         ce,                         // its pixels
    input  logic         hs, vs, de, f1,             // the core's video: positive syncs
    input  logic         hdmi_vs,                    // any clock
    input  logic [11:0]  fb_w, fb_h,
    input  logic         retimed,                    // the core's video timing changed (a clock's pulse)
    input  logic         fill,                       // no ratio reported for the picture (a level, section 26)
    input  logic         hold,
    output logic [287:0] vmeas
);
    logic        hs_q, vs_q, de_q;
    logic [2:0]  hv;
    logic [27:0] th, tv, thd;                        // clocks since the last sync
    logic [27:0] hp, vp, hdp;                        // the periods
    logic        seen;                               // the field's first active line is over
    logic        in1;                                // it is under way
    logic [13:0] bp1;
    logic [11:0] ln, ln_f, ln_p;                     // active lines: counted, of the last field, of the one before
    logic [7:0]  top, top1;                          // horizontal syncs ended since the vertical sync's end
    logic [7:0]  top_a, top_b;                       // top1 of the last field and of the one before
    logic        f_a, f_b;                           // the last two fields were of the lower lines
    logic [11:0] w_q, h_q;
    logic        nm;                                 // toggles when the framebuffer's size changes
    logic        rt;                                 // toggles with each `retimed` pulse (section 25)
    logic        pf;                                 // `fill`, a clock late: changes with each change of it (section 26)
    logic [31:0] key, key_q;
    logic [3:0]  same;
    logic        pend;
    logic [7:0]  count;
    logic        fresh;                              // a field has ended: the words are due

    wire         il    = f_a | f_b;
    wire  [12:0] lines = il ? {1'b0, ln_f} + {1'b0, ln_p} : {1'b0, ln_f};
    logic [15:0] pix, pc, dv, dv1, bv;               // the first line's pixels; its clocks, and those before it
    logic [3:0]  rep, rc;                            // clocks a pixel

    // W10 and W14: main takes the video clock's rate from their ratio for the colour carrier (section 19.2), which has to be
    // exact: 16 clocks are 25 steps, so the clocks are given to the nearest 16
    wire  [15:0] dvr = (dv1 + 16'd8) & 16'hFFF0;

    // the 10 ns steps a clock is worth: 1 or 2, 100 in every CLK_MHZ clocks
    logic [1:0] tk = 2'd1;
    logic [7:0] ta = 8'd0;
    wire  [7:0] tn = ta + 8'(100 - CLK_MHZ);
    always_ff @(posedge clk)
        if (tn >= 8'(CLK_MHZ)) begin ta <= tn - 8'(CLK_MHZ); tk <= 2'd2; end
        else begin ta <= tn; tk <= 2'd1; end
    wire  [27:0] t28 = {26'd0, tk};

    always_ff @(posedge clk) begin
        hs_q <= hs; vs_q <= vs; de_q <= de;
        hv   <= {hv[1:0], hdmi_vs};

        th  <= (!(&th[27:1]))  ? th  + t28 : th;
        tv  <= (!(&tv[27:1]))  ? tv  + t28 : tv;
        thd <= (!(&thd[27:1])) ? thd + t28 : thd;
        if (hs && !hs_q) begin hp <= th; th <= t28; end
        if (!hs && hs_q && top != 8'hFF) top <= top + 8'd1;
        if (!vs && vs_q) top <= 8'd0;
        if (hv[1] && !hv[2]) begin hdp <= thd; thd <= t28; end

        // the first active line
        if (!hs && hs_q) bv <= 16'd1;
        else if (bv != 16'hFFFF) bv <= bv + 16'd1;
        rc <= ce ? 4'd1 : rc + 4'd1;
        if (de && !de_q && !seen) begin
            in1  <= 1'b1;
            dv   <= 16'd1;
            pc   <= {15'd0, ce};
            bp1  <= bv[13:0];
            top1 <= top;
        end else if (in1) begin
            dv  <= dv + 16'd1;
            pc  <= pc + {15'd0, ce};
            if (ce) rep <= rc;
        end
        if (!de && de_q) begin
            if (in1) begin
                in1  <= 1'b0;
                seen <= 1'b1;
                dv1  <= dv;
                pix  <= pc;
            end
            if (ln != 12'hFFF) ln <= ln + 12'd1;
        end

        // the framebuffer's size, the core's word that its video's timing changed, and whether
        // it reports a ratio for the picture
        w_q <= fb_w; h_q <= fb_h;
        if (w_q != fb_w || h_q != fb_h) nm <= ~nm;
        if (retimed) rt <= ~rt;
        pf <= fill;

        // a field ends
        if (vs && !vs_q) begin
            vp <= tv; tv <= t28;
            ln_f <= ln; ln_p <= ln_f; ln <= 12'd0;
            f_a <= f1; f_b <= f_a;
            top_a <= top1; top_b <= top_a;
            seen <= 1'b0; in1 <= 1'b0;
            fresh <= 1'b1;
        end

        // the words, a clock behind the field's end and not while main talks
        key <= {pf, rt, nm, pix, lines};
        if (fresh && !hold && !(vs && !vs_q)) begin
            fresh <= 1'b0;
            key_q <= key;
            if (key != key_q) begin
                same <= 4'd0;
                pend <= 1'b1;
            end else if (same != 4'd15) begin
                same <= same + 4'd1;
                if (same == 4'd14 && pend) begin
                    pend  <= 1'b0;
                    count <= count + 8'd1;
                end
            end
            vmeas[15:0]    <= {6'd0, 1'b0, il, (same == 4'd14 && pend && key == key_q) ? count + 8'd1 : count};
            vmeas[47:16]   <= {16'd0, pix};
            vmeas[79:48]   <= {19'd0, lines};
            vmeas[111:80]  <= {4'd0, hp};
            vmeas[143:112] <= {4'd0, vp};
            vmeas[175:144] <= {16'd0, dvr + {1'b0, dvr[15:1]} + {4'd0, dvr[15:4]}};
            vmeas[207:176] <= {4'd0, hdp};
            vmeas[239:208] <= {16'd0, dvr};
            vmeas[271:256] <= {2'd0, bp1};
            vmeas[255:240] <= {12'd0, rep};
            vmeas[287:272] <= {8'd0, (il && top_b < top_a) ? top_b : top_a};
        end

        if (rst) begin
            count <= 8'd0; pend <= 1'b0; same <= 4'd0;
            seen <= 1'b0; in1 <= 1'b0; fresh <= 1'b0;
            vmeas <= '0;
            nm <= 1'b0; rt <= 1'b0;
        end
    end
endmodule

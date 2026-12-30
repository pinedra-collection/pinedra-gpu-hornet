// tb_scan: framework/scanout.sv behind framework/scan_port.sv and pic_port, against run.py's reference
// (made from Pinedra GPU's sim/scanout/tb_scanout.sv). The memory has 3 bytes a pixel as pic_writer
// stores them; pixel (buffer, line, column) is the hash of the address the scanout has for it, buffer * 2 MB +
// line * 4096 + column * 4. A second reader and a writer keep the port busy, their data and commands checked.
// The output is dumped once per pixel clock, run-length encoded, from the first active pixel of a field for
// +fields= fields.
`timescale 1ns/1ps
module tb_scan;
    logic clk = 0, rst = 1;
    always #7.8125 clk = ~clk;
    logic mclk = 0;
    always #5 mclk = ~mclk;

    logic        cfg_31k, cfg_50hz;
    logic [1:0]  cfg_lines;
    logic [4:0]  cfg_hpos, cfg_vpos;
    logic [1:0]  cfg_blend;
    logic [79:0] cfg_scan;
    logic [4:0]  cfg_area;
    logic [31:0] fb_base;
    logic [11:0] fb_w, fb_h;
    logic [13:0] fb_stride;
    logic        m_rd, m_busy, m_dout_ready;
    logic [28:0] m_addr;
    logic [7:0]  m_bcnt;
    logic [63:0] m_dout;
    logic [7:0]  vid_r, vid_g, vid_b;
    logic        vid_hs, vid_vs, vid_de, vid_f1, vid_ce, underrun, soon;
    logic [31:0] shown_base;
    logic        taken, retimed;
    scanout dut (.*);

    logic idle, y_rd, y_busy, y_dr, r_rd = 0, r_busy, r_dr, w_req = 0, w_gnt, w_we = 0, w_busy, w_last;
    logic p_rd, p_we, p_busy = 1, p_dr = 0;
    logic [27:0] y_addr, r_addr = 0, p_addr;
    logic [7:0]  y_bcnt, r_bcnt = 0, p_bcnt;
    logic [127:0] p_dout = 0;
    logic mrst = 1;
    initial begin repeat (6) @(posedge mclk); mrst = 0; end
    scan_port u_port (.clk, .rst, .s_rd(m_rd), .s_addr(m_addr), .s_bcnt(m_bcnt), .s_busy(m_busy), .s_dout(m_dout),
        .s_dout_ready(m_dout_ready), .idle, .mclk, .mrst, .m_rd(y_rd), .m_addr(y_addr), .m_bcnt(y_bcnt), .m_busy(y_busy),
        .m_dout(p_dout), .m_dout_ready(y_dr));
    pic_port u_p0 (.clk(mclk), .rst(mrst), .r_rd, .r_addr, .r_bcnt, .r_busy, .r_dr, .s_rd(y_rd), .s_addr(y_addr), .s_bcnt(y_bcnt),
        .s_busy(y_busy), .s_dr(y_dr), .w_req, .w_gnt, .w_we, .w_addr(28'h2F0_0000), .w_bcnt(8'd16), .w_busy, .w_last,
        .p_rd, .p_we, .p_addr, .p_bcnt, .p_busy, .p_dr);
    int retimes = 0;
    always_ff @(posedge clk) if (retimed) retimes <= retimes + 1;

    function automatic logic [31:0] hsh(input logic [31:0] a);
        logic [31:0] x;
        x = a * 32'h9E37_79B1; x = x ^ (x >> 16);
        x = x * 32'h85EB_CA6B; x = x ^ (x >> 13);
        return x;
    endfunction

    int lat = 14, busy_pct = 25, fields = 3;
    typedef struct { logic [28:0] a; int n; longint t; } rq_t;
    rq_t rq [$];
    longint cyc = 0;
    int nbeat = 0, underruns = 0;

    always_ff @(posedge clk) begin cyc <= cyc + 1; if (underrun) underruns <= underruns + 1; end

    // the pixel bytes at byte address a: the hash of the scanout's own address for the pixel
    function automatic logic [7:0] bat(input logic [31:0] a);
        int col, k; logic [31:0] h;
        if (a < 32'h2000_0000 || a >= 32'h2080_0000 || a[20:11] == 0) return 8'hEE;
        col = int'(a[10:0]) / 3; k = int'(a[10:0]) % 3;
        h = hsh({9'd0, a[22:21], 21'd0} + (32'(a[20:11]) - 32'd1) * 32'd4096 + 32'(col * 4));
        return k == 0 ? h[23:16] : k == 1 ? h[15:8] : h[7:0];
    endfunction
    longint mcyc = 0;
    int bad = 0, wbeats = 0, others = 1;
    always_ff @(posedge mclk) begin
        mcyc <= mcyc + 1;
        p_busy <= ($urandom_range(99) < busy_pct);
        if (p_rd && p_we) bad <= bad + 1;
        if (p_rd && !p_busy) rq.push_back('{{1'b0, p_addr}, int'(p_bcnt), mcyc + lat});
        if (p_we && !p_busy && p_addr != 28'h2F0_0000) bad <= bad + 1;
        p_dr <= 1'b0;
        if (rq.size() > 0 && rq[0].t <= mcyc && $urandom_range(3) != 0) begin
            logic [31:0] ba;
            ba = {rq[0].a[27:0], 4'd0} + 32'(16 * nbeat);
            for (int i = 0; i < 16; i++) p_dout[8*i +: 8] <= bat(ba + 32'(i));
            p_dr <= 1'b1;
            if (nbeat + 1 == rq[0].n) begin nbeat = 0; void'(rq.pop_front()); end
            else nbeat = nbeat + 1;
        end
    end
    // the output's reader: bursts of 32 of buffer 3, checked; about HDMI's share
    logic [31:0] eq [$];
    int rgap = 0;
    always_ff @(posedge mclk) if (!mrst) begin
        if (r_rd && !r_busy) begin
            for (int i = 0; i < int'(r_bcnt); i++) eq.push_back({r_addr, 4'd0} + 32'(16 * i));
            r_rd <= 1'b0; rgap <= $urandom_range(120);
        end else if (!r_rd && others != 0) begin
            if (rgap != 0) rgap <= rgap - 1;
            else if (eq.size() < 64) begin r_rd <= 1'b1; r_addr <= 28'h206_0080 + 28'($urandom_range(300) * 128); r_bcnt <= 8'd32; end
        end
        if (r_dr) begin
            if (eq.size() == 0) bad <= bad + 1;
            else begin
                logic [31:0] ea;
                ea = eq.pop_front();
                if (p_dout[7:0] !== bat(ea) || p_dout[127:120] !== bat(ea + 32'd15)) bad <= bad + 1;
            end
        end
    end
    // the writer: bursts of 16
    int wn = 0, wgap = 0;
    assign w_last = w_we && !w_busy && wn == 15;
    always_ff @(posedge mclk) if (!mrst) begin
        if (w_we && !w_busy) begin wbeats <= wbeats + 1; wn <= wn + 1; if (wn == 15) begin w_we <= 1'b0; w_req <= 1'b0; wgap <= $urandom_range(200); end end
        else if (w_gnt && w_req && !w_we) begin w_we <= 1'b1; wn <= 0; end
        else if (!w_req && !w_gnt && others != 0) begin if (wgap != 0) wgap <= wgap - 1; else w_req <= 1'b1; end
    end

    // the timing in core clocks, over the dumped fields: the line sync's rises (each line's length)
    // and the field sync's (each field's), their shortest and longest
    longint hs_t = -1, vs_t = -1, hmin = 1 << 30, hmax = 0, vmin = 1 << 40, vmax = 0;
    logic hs_dd = 1'b0, vs_dd = 1'b0;
    always_ff @(posedge clk) begin
        hs_dd <= vid_hs; vs_dd <= vid_vs;
        if (starts >= 1 && starts <= fields) begin
            if (vid_hs && !hs_dd) begin
                if (hs_t >= 0) begin hmin <= (cyc - hs_t < hmin) ? cyc - hs_t : hmin; hmax <= (cyc - hs_t > hmax) ? cyc - hs_t : hmax; end
                hs_t <= cyc;
            end
            if (vid_vs && !vs_dd) begin
                if (vs_t >= 0) begin vmin <= (cyc - vs_t < vmin) ? cyc - vs_t : vmin; vmax <= (cyc - vs_t > vmax) ? cyc - vs_t : vmax; end
                vs_t <= cyc;
            end
        end
    end

    // output: one sample per pixel clock (vid_ce), run-length encoded
    int fd, armed = 0, starts = 0, run = 0, vsyncs = 0, skip = 0;
    logic vs_d = 1'b0;
    always_ff @(posedge clk) begin vs_d <= vid_vs; if (vid_vs && !vs_d) vsyncs <= vsyncs + 1; end
    logic [27:0] cur, prev, rv;
    always_ff @(posedge clk) if (vid_ce && !rst) begin
        cur = {vid_hs, vid_vs, vid_de, vid_f1, vid_r, vid_g, vid_b};
        if (vid_vs) armed = 1;                         // a field starts with the first active pixel after a vsync
        if (armed != 0 && vid_de && !prev[25] && starts <= fields && vsyncs > skip) begin
            if (starts == 0) $fdisplay(fd, "first_field %0d", vid_f1);
            starts = starts + 1;
            armed = 0;
        end
        if (starts >= 1 && starts <= fields) begin
            if (run > 0 && cur != rv) begin $fdisplay(fd, "%0d %07h", run, rv); run = 0; end
            rv = cur;
            run = run + 1;
        end
        prev = cur;
    end

    initial begin
        int v31, v50, vl, vw, vh, vs, vb, vhp, vvp, vbl, va, sc [5];
        string out;
        if (!$value$plusargs("m31=%d", v31)) v31 = 1;
        if (!$value$plusargs("pal=%d", v50)) v50 = 0;
        if (!$value$plusargs("lines=%d", vl)) vl = 0;
        if (!$value$plusargs("w=%d", vw)) vw = 640;
        if (!$value$plusargs("h=%d", vh)) vh = 480;
        if (!$value$plusargs("stride=%d", vs)) vs = 4096;
        if (!$value$plusargs("base=%h", vb)) vb = 32'h0020_0000;
        if (!$value$plusargs("hpos=%d", vhp)) vhp = 0;               // steps, -16 to 15
        if (!$value$plusargs("vpos=%d", vvp)) vvp = 0;
        if (!$value$plusargs("blend=%d", vbl)) vbl = 0;              // 0 not, 1 three to one, 2 half and half
        if (!$value$plusargs("out=%s", out)) out = "dump.txt";
        void'($value$plusargs("lat=%d", lat));
        void'($value$plusargs("busy=%d", busy_pct));
        void'($value$plusargs("fields=%d", fields));
        if (!$value$plusargs("area=%d", va)) va = 0;
        void'($value$plusargs("others=%d", others));
        cfg_area = va[4:0];
        cfg_31k = v31[0]; cfg_50hz = v50[0]; cfg_lines = vl[1:0];
        cfg_hpos = vhp[4:0]; cfg_vpos = vvp[4:0]; cfg_blend = vbl[1:0];
        // +scan0= to +scan4=: the refresh table's 16-bit entries (480p, 480i, 240p, 576i, 288p), hex
        if (!$value$plusargs("scan0=%h", sc[0])) sc[0] = 0;
        if (!$value$plusargs("scan1=%h", sc[1])) sc[1] = 0;
        if (!$value$plusargs("scan2=%h", sc[2])) sc[2] = 0;
        if (!$value$plusargs("scan3=%h", sc[3])) sc[3] = 0;
        if (!$value$plusargs("scan4=%h", sc[4])) sc[4] = 0;
        cfg_scan = {sc[4][15:0], sc[3][15:0], sc[2][15:0], sc[1][15:0], sc[0][15:0]};
        fb_w = vw[11:0]; fb_h = vh[11:0]; fb_stride = vs[13:0]; fb_base = vb;
        prev = '0;
        // +pre=1: run the other scan rate first and switch after two vsyncs
        if ($value$plusargs("pre=%d", skip) && skip != 0) begin
            cfg_31k = !v31[0];
            skip = 4;
        end
        fd = $fopen(out, "w");
        repeat (8) @(posedge clk);
        rst = 0;
        if (skip != 0) begin
            wait (vsyncs == 2);
            cfg_31k = v31[0];
        end
        wait (starts > fields);
        if (run > 0) $fdisplay(fd, "%0d %07h", run, rv);
        $fdisplay(fd, "underruns %0d", underruns);
        $fdisplay(fd, "hper %0d %0d", hmin, hmax);
        $fdisplay(fd, "vper %0d %0d", vmin, vmax);
        $fdisplay(fd, "bad %0d", bad + (others != 0 && wbeats == 0 ? 1 : 0));
        $fdisplay(fd, "retimed %0d", retimes);
        $fclose(fd);
        $display("tb_scan: %0d fields, %0d clocks, %0d underruns", fields, cyc, underruns);
        $finish;
    end
endmodule

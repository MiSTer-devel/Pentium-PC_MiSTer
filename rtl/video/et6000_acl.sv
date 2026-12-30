// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 bender
//
// Tseng Labs ET6000 ACL (Accelerator) 2D Graphics Engine & MMU Controller:
//   - MMU Base Pointers MBP0..MBP2 (0x00..0x0B) & MMU_CONTROL (0x13, masked 0x70 readback)
//   - Double-buffered Queued + Working Register Architecture (0x80..0xB7, 0xA3 trigger)
//   - 256-entry ternary Microsoft ROP3 (0x00..0xFF) with zero-waste operand read skipping
//   - Screen-to-Screen BitBLT (+X/-X, +Y/-Y), Solid & 8x8 Pattern Fill (incl. 0x3D 24-bpp wrap)
//   - Src == Pat Color-Key Transparency (0x13) across 8/16/24/32-bpp pixels
//   - Bit-Addressable VRAM Mix-Map Monochrome-to-Color Expansion (0x32/0xB2/0x08/0x88) &
//     MMU2 Host-to-Screen Streaming Color Expansion / Image Write (0x01/0x02/0x12/0x82)
//   - Hardware Bresenham Line Draw, Horizontal StretchBlt (0x9D=0xE1), and
//     Dual-Edge Hardware Trapezoid Fill (0x8F[6], 0x93, 0xB2..0xB7)
//   - 1-Qword Read Latches + 64-Bit Write Coalescer over coherent acl_mem_* port.
// Reference: Tseng Labs ET6000 Graphics and Multimedia Accelerator Data Book (1996),
//            Tseng Labs ET4000/W32p Data Book (1994).

module et6000_acl
    import et6000_pkg::*, et6000_00_pkg::*;
(
    input  logic        clk_cpu,
    input  logic        pci_ce,
    input  logic        rst,

    // MMIO Register Slave (256 B at BAR0 + 0x3FFF00 or legacy 0xBFF00 / 0xAFF00)
    input  logic        reg_valid,
    input  logic        reg_we,
    input  logic [7:0]  reg_addr,
    input  logic [31:0] reg_wdata,
    input  logic [3:0]  reg_be,
    output logic [31:0] reg_rdata,
    output logic        reg_ready,

    // Shared pci_cfg_ram[7'h60..7'h6D] M10K Queued-Register Pop Port
    output logic        q_pop_req_o,
    input  logic        q_pop_grant_i,
    output logic [3:0]  q_pop_raddr_o,
    input  logic [31:0] q_pop_rdata_i,

    // MMU2 Host-to-Screen Data Streaming Port (0xBC000..0xBDFFF / BAR0 + 0x200000)
    output logic        host_stream_active,
    input  logic        host_data_valid,
    input  logic [31:0] host_data_wdata,
    input  logic [3:0]  host_data_be,
    output logic        host_data_ready,

    // Exported MMU Base Pointers, WC Sync & IRQ
    output logic [21:0] mmu_mbp0_o,
    output logic [21:0] mmu_mbp1_o,
    output logic [21:0] mmu_mbp2_o,
    output logic [2:0]  mmu_apt_o,
    output logic        acl_busy_o,
    output logic        acl_start_flush_o,
    input  logic        wc_busy_i,
    output logic        acl_irq_o,

    // Coherent 64-bit ACL Memory Port to et6000_mdram_ctrl (clk_cpu)
    output logic        acl_mem_valid,
    output logic        acl_mem_we,
    output logic [21:3] acl_mem_qw_addr,
    output logic [63:0] acl_mem_wdata,
    output logic [7:0]  acl_mem_be,
    input  logic        acl_mem_ready,
    input  logic        acl_mem_rvalid,
    input  logic [63:0] acl_mem_rdata
);

    // -------------------------------------------------------------------------
    // MMU, Non-Queued Status/Control, Queued (q_*), and Working (w_*) Registers
    // -------------------------------------------------------------------------
    logic [21:0] mbp0_q, mbp1_q, mbp2_q;
    logic [2:0]  mmu_apt_q;

    logic        suspend_q;
    logic        start_on_dst_q;
    logic [2:0]  irq_mask_q;
    logic [1:0]  irq_stat_q;

    // Queued register state (0x80..0xB7 stored in et6000_top pci_cfg_ram[7'h60..7'h6D] M10K)
    logic [3:0]  q_pop_idx_q;
    logic        q_pending_q;
    logic [7:0]  q_mix_ctrl_q;

    // Working register set popped when execution begins
    logic [21:0] w_pat_init_q, w_src_init_q;
    logic [12:0] w_pat_stride_q, w_src_stride_q, w_dst_stride_q;
    logic [14:0] w_mix_yoff_q;
    logic [1:0]  w_bpp_m1_q;
    logic [7:0]  w_xydir_q, w_sec_xydir_q;
    logic [6:0]  w_pat_wrap_q, w_src_wrap_q;
    logic        w_xfer_dis0_q;
    logic [11:0] w_x_cnt_q;
    logic [7:0]  w_mix_ctrl_q;
    logic [7:0]  w_step_inh_q;
    logic [7:0]  w_bg_rop_q, w_fg_rop_q;
    logic        w_fg_need_src_q, w_bg_need_src_q;
    logic        w_fg_need_pat_q, w_bg_need_pat_q;
    logic        w_fg_need_dst_q, w_bg_need_dst_q;
    logic [11:0] w_delta_min_q, w_delta_maj_q;
    logic [11:0] w_sec_dmin_q, w_sec_dmaj_q;
    wire [12:0] acl_div3_n_w = {1'b0, w_x_cnt_q} + 13'd2;
    (* multstyle = "dsp" *) wire [28:0] acl_div3_prod_w = acl_div3_n_w * 16'd21845;

    assign mmu_mbp0_o = mbp0_q;
    assign mmu_mbp1_o = mbp1_q;
    assign mmu_mbp2_o = mbp2_q;
    assign mmu_apt_o  = mmu_apt_q;
    assign acl_irq_o  = |(irq_stat_q & irq_mask_q[1:0]);

    // -------------------------------------------------------------------------
    // Host-to-Screen 2-Dword FIFO for W32p/ET6K CPU Streaming Modes (0x01 / 0x02)
    // -------------------------------------------------------------------------
    logic [31:0] hfifo_dw0_q, hfifo_dw1_q;
    logic [3:0]  hfifo_be0_q, hfifo_be1_q;
    logic [1:0]  hfifo_wr_ptr_q, hfifo_rd_ptr_q;
    logic [2:0]  hfifo_bit_idx_q;
    wire         hfifo_empty     = (hfifo_wr_ptr_q == hfifo_rd_ptr_q);
    wire         hfifo_full      = (hfifo_wr_ptr_q[0] == hfifo_rd_ptr_q[0]) &&
                                   (hfifo_wr_ptr_q[1] != hfifo_rd_ptr_q[1]);
    wire  [3:0]  hfifo_cur_be    = hfifo_rd_ptr_q[0] ? hfifo_be1_q : hfifo_be0_q;
    wire  [31:0] hfifo_cur_dw    = hfifo_rd_ptr_q[0] ? hfifo_dw1_q : hfifo_dw0_q;
    wire  [1:0]  hfifo_cur_lane  = hfifo_cur_be[0] ? 2'd0 :
                                   hfifo_cur_be[1] ? 2'd1 :
                                   hfifo_cur_be[2] ? 2'd2 : 2'd3;
    wire  [3:0]  hfifo_nxt_be    = hfifo_cur_be & (hfifo_cur_be - 4'd1);
    wire  [7:0]  hfifo_head_byte = hfifo_cur_dw[{hfifo_cur_lane, 3'b000} +: 8];

    // -------------------------------------------------------------------------
    // Working Execution State Machine & 1-Qword Read Caches / Write Coalescer
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        ACL_IDLE      = 4'd0,
        ACL_POP       = 4'd1,
        ACL_WAIT_WC   = 4'd2,
        ACL_PIX_START = 4'd3,
        ACL_BYTE_STEP = 4'd4,
        ACL_ROP_CALC  = 4'd5,
        ACL_LINE_STEP = 4'd6,
        ACL_NEXT_ROW  = 4'd7,
        ACL_TRAP_STEP = 4'd8,
        ACL_STR_SKIP  = 4'd9,
        ACL_RD_REQ    = 4'd10,
        ACL_RD_RSP    = 4'd11,
        ACL_WR_FLUSH  = 4'd12,
        ACL_FINAL_WR  = 4'd13
    } acl_st_e;

    typedef enum logic [1:0] {
        RDTGT_MIX = 2'd0,
        RDTGT_SRC = 2'd1,
        RDTGT_PAT = 2'd2,
        RDTGT_DST = 2'd3
    } rd_tgt_e;

    typedef enum logic [1:0] {
        CHAN_STEP_X      = 2'd0,
        CHAN_STEP_Y      = 2'd1,
        CHAN_STEP_PX     = 2'd2,
        CHAN_STEP_STRIDE = 2'd3
    } chan_step_e;

    acl_st_e     acl_st_q, rd_ret_st_q;
    rd_tgt_e     rd_tgt_q;
    logic [21:3] rd_req_qw_q;

    // 1-qword read caches (reset-free wire-to-FF data registers pack into empty ALM FF halves)
    logic        src_cv_q, pat_cv_q, dst_cv_q, mix_cv_q;
    logic [21:3] src_ctag_q, pat_ctag_q, dst_ctag_q, mix_ctag_q;
    logic [63:0] src_cqw_q, pat_cqw_q, dst_cqw_q, mix_cqw_q;

    // 1-qword write coalescer + pixel commit drain state
    logic        wr_bv_q;
    logic [21:3] wr_btag_q;
    logic [63:0] wr_bqw_q;
    logic [7:0]  wr_bbe_q;

    logic        pend_wr_active_q;
    logic [1:0]  pend_wr_last_q, pend_wr_idx_q;
    logic        post_commit_next_line_q;
    logic        post_commit_done_q;

    // Active address & pixel/line counters (cur_dst_row_q also serves as linedraw pixel origin)
    logic [21:0] cur_src_row_q, cur_pat_row_q, cur_dst_row_q;
    logic [24:0] cur_mix_row_q;
    logic [21:0] cur_src_q, cur_pat_q, cur_dst_q;
    logic [24:0] cur_mix_q;
    logic [4:0]  src_x_mod24_q, pat_x_mod24_q;
    logic [2:0]  src_y_wrap_cnt_q, pat_y_wrap_cnt_q;

    logic [11:0] rem_x_q, rem_y_q;
    logic [11:0] line_steps_rem_q;
    logic signed [15:0] bres_err_q, sec_err_q;
    logic signed [13:0] trap_x_cnt_q;
    logic               trap_pri_done_q, trap_sec_done_q, row_pat_ph_q;

    logic [1:0]  px_bidx_q;
    logic        px_mix_bit_q;
    logic        px_src_eq_pat_q;
    logic [7:0]  rop_sb_q, rop_pb_q;
    logic [21:0] rop_dst_addr_q, px_dst0_addr_q;
    logic        rop_end_of_x_q, rop_last_px_byte_q;
    logic [7:0]  px_out_byte_q [0:3];

    wire mem_inflight = (acl_st_q == ACL_RD_REQ) || (acl_st_q == ACL_RD_RSP) ||
                        (acl_st_q == ACL_WR_FLUSH) || (acl_st_q == ACL_FINAL_WR);
    wire st_active    = (acl_st_q != ACL_IDLE);
    wire rdst_status  = (st_active || q_pending_q) && !(suspend_q && !mem_inflight);
    wire wrst_status  = q_pending_q;

    wire stream_ctrl_w = (w_mix_ctrl_q == 8'h01) || ((w_mix_ctrl_q & 8'h6F) == 8'h02);
    wire stream_ctrl_q = (q_mix_ctrl_q == 8'h01) || ((q_mix_ctrl_q & 8'h6F) == 8'h02);

    logic host_stream_active_q;
    always_ff @(posedge clk_cpu) begin
        if (rst) host_stream_active_q <= 1'b0;
        else     host_stream_active_q <= (st_active && stream_ctrl_w) || (q_pending_q && stream_ctrl_q);
    end

    assign acl_busy_o         = st_active || q_pending_q;
    assign host_stream_active = host_stream_active_q;
    assign host_data_ready    = !host_stream_active_q || (!hfifo_full && !q_pending_q && (acl_st_q != ACL_POP));
    wire   hfifo_push         = !rst && pci_ce && host_data_valid && host_data_ready &&
                                host_stream_active && (host_data_be != 4'b0000);

    wire is_linedraw     = w_xydir_q[7];
    wire is_trapezoid    = !w_xydir_q[7] && w_xydir_q[6];
    wire is_stretch_line = is_linedraw && (w_step_inh_q[7:5] == 3'b111) && w_step_inh_q[0];
    wire dst_x_step_inh  = w_step_inh_q[0] && !is_stretch_line;
    wire span_x_dec      = is_trapezoid ? 1'b0 : w_xydir_q[0];

    // Shared 22-bit destination byte +/-1 and row/line +/-stride steppers across mutually exclusive states
    wire [21:0] dst_step1_base  = (acl_st_q == ACL_PIX_START) ? px_dst0_addr_q : cur_dst_q;
    wire [21:0] dst_step1_val   = dst_step1_base + (span_x_dec ? 22'h3F_FFFF : 22'd1);

    wire [21:0]         line_bpp_bytes  = {20'd0, w_bpp_m1_q} + 22'd1;
    wire                bres_use_sec    = (acl_st_q == ACL_TRAP_STEP) && trap_pri_done_q;
    wire signed [15:0]  bres_err_in     = bres_use_sec ? sec_err_q        : bres_err_q;
    wire [11:0]         bres_dmin_in    = bres_use_sec ? w_sec_dmin_q     : w_delta_min_q;
    wire [11:0]         bres_dmaj_in    = bres_use_sec ? w_sec_dmaj_q     : w_delta_maj_q;
    wire                bres_eq_under   = bres_use_sec ? w_sec_xydir_q[4] : w_xydir_q[4];
    wire signed [15:0]  pri_err_sub     = bres_err_in - $signed({3'd0, bres_dmin_in, 1'b0});
    wire                line_step_minor = (pri_err_sub < 16'sd0) ||
                                          ((pri_err_sub == 16'sd0) && bres_eq_under);
    wire signed [15:0]  pri_err_next    = line_step_minor
                                          ? (pri_err_sub + $signed({3'd0, bres_dmaj_in, 1'b0}))
                                          : pri_err_sub;
    wire [21:0] line_dx_raw     = cur_dst_row_q + (w_xydir_q[0] ? ~line_bpp_bytes : line_bpp_bytes) +
                                  {21'd0, w_xydir_q[0]};
    wire [21:0] line_dx_step    = (w_xydir_q[2] || line_step_minor) ? line_dx_raw : cur_dst_row_q;
    wire [21:0] dst_y_base      = (acl_st_q == ACL_LINE_STEP) ? line_dx_step : cur_dst_row_q;
    wire [21:0] dst_stride_ext  = {9'd0, w_dst_stride_q};
    wire [21:0] dst_y_raw       = dst_y_base + (w_xydir_q[1] ? ~dst_stride_ext : dst_stride_ext) +
                                  {21'd0, w_xydir_q[1]};

    // Pop queued registers directly from et6000_top pci_cfg_ram[7'h60..7'h6D] M10K
    wire [3:0]   q_next_pop_idx = (q_pop_idx_q == 4'h4) ? 4'h6 : (q_pop_idx_q + 4'd1);
    wire         q_pop_busy     = (acl_st_q == ACL_POP) || ((acl_st_q == ACL_IDLE) && q_pending_q && !suspend_q);
    wire         q_wr_stall     = reg_valid && reg_we && reg_addr[7] && q_pop_busy;
    wire         trig_dst_a3    = reg_valid && reg_we && (reg_addr[7:2] == 6'h28) && reg_be[3] && start_on_dst_q;
    assign       reg_ready      = !q_wr_stall && !(trig_dst_a3 && q_pending_q);
    assign       q_pop_req_o    = q_pop_busy;
    assign       q_pop_raddr_o  = (acl_st_q == ACL_IDLE) ? 4'h0 : q_next_pop_idx;
    wire [31:0]  q_ram_rd       = q_pop_rdata_i;

    wire         cqw_rd_fill = !rst && (
        ((acl_st_q == ACL_RD_REQ) && !(wr_bv_q && (wr_btag_q == rd_req_qw_q)) && acl_mem_ready && acl_mem_rvalid) ||
        ((acl_st_q == ACL_RD_RSP) && acl_mem_rvalid)
    );

    always_ff @(posedge clk_cpu) begin
        if (hfifo_push) begin
            if (hfifo_wr_ptr_q[0]) hfifo_dw1_q <= host_data_wdata;
            else                   hfifo_dw0_q <= host_data_wdata;
        end
        if (cqw_rd_fill) begin
            case (rd_tgt_q)
                RDTGT_MIX: mix_cqw_q <= acl_mem_rdata;
                RDTGT_SRC: src_cqw_q <= acl_mem_rdata;
                RDTGT_PAT: pat_cqw_q <= acl_mem_rdata;
                RDTGT_DST: dst_cqw_q <= acl_mem_rdata;
            endcase
        end
    end

    wire [7:0]   mix_byte_rd = mix_cqw_q[{cur_mix_q[5:3], 3'b000} +: 8];
    wire [7:0]   src_byte_rd = src_cqw_q[{cur_src_q[2:0], 3'b000} +: 8];
    wire [7:0]   pat_byte_rd = pat_cqw_q[{cur_pat_q[2:0], 3'b000} +: 8];
    wire [7:0]   dst_byte_rd = dst_cqw_q[{rop_dst_addr_q[2:0], 3'b000} +: 8];

    // -------------------------------------------------------------------------
    // Helper Functions: ROP3 Byte, Wrap Stepping, and Byte-Enable Merge
    // -------------------------------------------------------------------------
    function automatic logic [7:0] apply_rop3_8(
        input logic [7:0] rop,
        input logic [7:0] pat,
        input logic [7:0] src,
        input logic [7:0] dst
    );
        logic [31:0] r32;
        r32 = et6k_apply_rop3_32(rop, {24'd0, pat}, {24'd0, src}, {24'd0, dst});
        if (|r32[31:8]) begin end
        return r32[7:0];
    endfunction

    function automatic logic [21:0] step_chan_addr(
        input  chan_step_e  mode,
        input  logic [21:0] cur_addr,
        input  logic [21:0] row_base,
        input  logic [21:0] init_base,
        input  logic [12:0] stride,
        input  logic        span_dec,
        input  logic        x_dir_dec,
        input  logic        y_dir_dec,
        input  logic [6:0]  wrap_cfg,
        input  logic [1:0]  bpp_m1,
        input  logic [4:0]  mod24_cur,
        input  logic [2:0]  ycnt_cur,
        output logic [4:0]  mod24_nxt,
        output logic [2:0]  ycnt_nxt
    );
        logic [3:0]  x_wrap;
        logic [2:0]  y_wrap, ymask;
        logic [21:0] x_mask, x_slot_mask, row_mask, px_b, stride_ext, base_a, step_b, stepped;
        logic [9:0]  xy_mask10;
        logic [4:0]  off24;
        logic        stride_32b_aligned, has_pow2_x, has_pow2_slot, is_24, fast24, wrap24_dec, do_y_wrap, add_cin;

        mod24_nxt          = mod24_cur;
        ycnt_nxt           = ycnt_cur;
        x_wrap             = wrap_cfg[3:0];
        y_wrap             = wrap_cfg[6:4];
        ymask              = 3'd0;
        x_slot_mask        = 22'd0;
        row_mask           = 22'd0;
        xy_mask10          = 10'd0;
        off24              = 5'd0;
        has_pow2_slot      = 1'b0;
        do_y_wrap          = 1'b0;
        stride_32b_aligned = (stride[4:0] == 5'd0);
        is_24              = (x_wrap == 4'hD);
        px_b               = {20'd0, bpp_m1} + 22'd1;
        stride_ext         = {9'd0, stride};

        has_pow2_x = 1'b1;
        x_mask     = 22'd0;
        case (x_wrap)
            4'h0: x_mask = 22'h00_0000;
            4'h1: x_mask = 22'h00_0001;
            4'h2: x_mask = 22'h00_0003;
            4'h3: x_mask = 22'h00_0007;
            4'h4: x_mask = 22'h00_000F;
            4'h5: x_mask = 22'h00_001F;
            4'h6: x_mask = 22'h00_003F;
            default: has_pow2_x = 1'b0;
        endcase

        fast24     = is_24 && stride_32b_aligned && (cur_addr[4:0] <= 5'd23);
        wrap24_dec = (mode == CHAN_STEP_X) && is_24 && !fast24 && span_dec && (mod24_cur == 5'd0);

        case (mode)
            CHAN_STEP_Y: begin
                base_a  = row_base;
                step_b  = y_dir_dec ? ~stride_ext : stride_ext;
                add_cin = y_dir_dec;
            end
            CHAN_STEP_PX: begin
                base_a  = row_base;
                step_b  = x_dir_dec ? ~px_b : px_b;
                add_cin = x_dir_dec;
            end
            CHAN_STEP_STRIDE: begin
                base_a  = row_base;
                step_b  = stride_ext;
                add_cin = 1'b0;
            end
            default: begin
                base_a  = wrap24_dec ? row_base : cur_addr;
                step_b  = wrap24_dec ? 22'd23   : (span_dec ? 22'h3F_FFFF : 22'd1);
                add_cin = 1'b0;
            end
        endcase

        stepped = base_a + step_b + {21'd0, add_cin};

        case (mode)
            CHAN_STEP_Y: begin
                do_y_wrap     = (y_wrap <= 3'd3);
                has_pow2_slot = has_pow2_x || (is_24 && stride_32b_aligned);
                x_slot_mask   = (is_24 && stride_32b_aligned) ? 22'h00_001F : x_mask;
                case (y_wrap[1:0])
                    2'd0: ymask = 3'd0;
                    2'd1: ymask = 3'd1;
                    2'd2: ymask = 3'd3;
                    2'd3: ymask = 3'd7;
                endcase
                if (do_y_wrap && has_pow2_slot) begin
                    ycnt_nxt  = 3'd0;
                    xy_mask10 = (({4'd0, x_slot_mask[5:0]} + 10'd1) << y_wrap[1:0]) - 10'd1;
                    row_mask  = {12'd0, xy_mask10} & ~x_slot_mask;
                    return (row_base & ~row_mask) | (stepped & row_mask);
                end else if (do_y_wrap && (ycnt_cur == ymask)) begin
                    ycnt_nxt = 3'd0;
                    return init_base;
                end else begin
                    ycnt_nxt = ycnt_cur + 3'd1;
                    return stepped;
                end
            end

            CHAN_STEP_PX: begin
                if (is_24 && (row_base[4:0] <= 5'd23)) begin
                    if (!x_dir_dec) begin
                        off24 = (row_base[4:0] >= (5'd24 - px_b[4:0])) ? (row_base[4:0] + px_b[4:0] - 5'd24)
                                                                       : (row_base[4:0] + px_b[4:0]);
                    end else begin
                        off24 = (row_base[4:0] < px_b[4:0]) ? (row_base[4:0] + 5'd24 - px_b[4:0])
                                                            : (row_base[4:0] - px_b[4:0]);
                    end
                    return {row_base[21:5], off24};
                end else if (has_pow2_x) begin
                    return (row_base & ~x_mask) | (stepped & x_mask);
                end else begin
                    return stepped;
                end
            end

            CHAN_STEP_STRIDE: begin
                return stepped;
            end

            default: begin
                if (is_24) begin
                    if (fast24) begin
                        if (!span_dec) return (cur_addr[4:0] == 5'd23) ? {cur_addr[21:5], 5'd0}  : stepped;
                        else           return (cur_addr[4:0] == 5'd0)  ? {cur_addr[21:5], 5'd23} : stepped;
                    end else if (!span_dec) begin
                        if (mod24_cur == 5'd23) begin
                            mod24_nxt = 5'd0;
                            return row_base;
                        end else begin
                            mod24_nxt = mod24_cur + 5'd1;
                            return stepped;
                        end
                    end else begin
                        mod24_nxt = wrap24_dec ? 5'd23 : (mod24_cur - 5'd1);
                        return stepped;
                    end
                end else if (has_pow2_x) begin
                    return (cur_addr & ~x_mask) | (stepped & x_mask);
                end else begin
                    return stepped;
                end
            end
        endcase
    endfunction

    chan_step_e  chan_step_mode;
    wire         chan_use_pat = (acl_st_q == ACL_ROP_CALC) || row_pat_ph_q;
    logic [21:0] chan_nxt;
    logic [4:0]  chan_mod24_nxt;
    logic [2:0]  chan_ycnt_nxt;

    always_comb begin
        case (acl_st_q)
            ACL_NEXT_ROW:                chan_step_mode = CHAN_STEP_Y;
            ACL_TRAP_STEP:               chan_step_mode = CHAN_STEP_PX;
            ACL_LINE_STEP, ACL_STR_SKIP: chan_step_mode = CHAN_STEP_STRIDE;
            default:                     chan_step_mode = CHAN_STEP_X;
        endcase

        chan_nxt = step_chan_addr(
            chan_step_mode,
            chan_use_pat ? cur_pat_q        : cur_src_q,
            chan_use_pat ? cur_pat_row_q    : cur_src_row_q,
            chan_use_pat ? w_pat_init_q     : w_src_init_q,
            chan_use_pat ? w_pat_stride_q   : w_src_stride_q,
            span_x_dec, w_xydir_q[0], w_xydir_q[1],
            chan_use_pat ? w_pat_wrap_q     : w_src_wrap_q,
            w_bpp_m1_q,
            chan_use_pat ? pat_x_mod24_q    : src_x_mod24_q,
            chan_use_pat ? pat_y_wrap_cnt_q : src_y_wrap_cnt_q,
            chan_mod24_nxt, chan_ycnt_nxt
        );
    end

    // -------------------------------------------------------------------------
    // Dynamic Status Readback (0x30..0x37; all other MMIO regs read from pci_cfg_ram)
    // -------------------------------------------------------------------------
    always_comb begin
        if (!reg_addr[2]) begin
            reg_rdata = {16'd0, {3'd0, start_on_dst_q, 4'd0}, {7'd0, suspend_q}};
        end else begin
            reg_rdata = {8'd0, {5'd0, rdst_status, rdst_status, wrst_status},
                         {6'd0, irq_stat_q}, {5'd0, irq_mask_q}};
        end
    end

    // -------------------------------------------------------------------------
    // Combinational Memory Port & Operand Dependency Signals
    // -------------------------------------------------------------------------
    wire [7:0] active_rop     = px_mix_bit_q ? w_fg_rop_q : w_bg_rop_q;
    wire       is_transp_mode = (w_mix_ctrl_q == 8'h13);
    wire       is_cpu_src     = (w_mix_ctrl_q == 8'h01);
    wire       is_cpu_mix     = ((w_mix_ctrl_q & 8'h6F) == 8'h02);
    wire       is_vram_mix    = (w_mix_ctrl_q == 8'h32) || (w_mix_ctrl_q == 8'hB2) ||
                                (w_mix_ctrl_q == 8'h08) || (w_mix_ctrl_q == 8'h88);
    wire       mix_msb_first  = w_mix_ctrl_q[7];

    wire       need_src = px_mix_bit_q ? w_fg_need_src_q : w_bg_need_src_q;
    wire       need_pat = px_mix_bit_q ? w_fg_need_pat_q : w_bg_need_pat_q;
    wire       need_dst = px_mix_bit_q ? w_fg_need_dst_q : w_bg_need_dst_q;

    wire       src_hit  = src_cv_q && (src_ctag_q == cur_src_q[21:3]);
    wire       pat_hit  = pat_cv_q && (pat_ctag_q == cur_pat_q[21:3]);
    wire       dst_hit  = dst_cv_q && (dst_ctag_q == cur_dst_q[21:3]);
    wire       mix_hit  = mix_cv_q && (mix_ctag_q == cur_mix_q[24:6]);

    always_comb begin
        acl_mem_valid   = 1'b0;
        acl_mem_we      = 1'b0;
        acl_mem_qw_addr = rd_req_qw_q;
        acl_mem_wdata   = wr_bqw_q;
        acl_mem_be      = wr_bbe_q;

        case (acl_st_q)
            ACL_RD_REQ: begin
                acl_mem_valid   = 1'b1;
                acl_mem_we      = 1'b0;
                acl_mem_qw_addr = rd_req_qw_q;
                acl_mem_be      = 8'hFF;
            end
            ACL_WR_FLUSH, ACL_FINAL_WR: begin
                acl_mem_valid   = 1'b1;
                acl_mem_we      = 1'b1;
                acl_mem_qw_addr = wr_btag_q;
                acl_mem_wdata   = wr_bqw_q;
                acl_mem_be      = wr_bbe_q;
            end
            default: ;
        endcase
    end

    // -------------------------------------------------------------------------
    // Main Sequential Block: Register Writes, Host FIFO, and 2D Execution Engine
    // -------------------------------------------------------------------------
    always_ff @(posedge clk_cpu) begin
        acl_start_flush_o <= 1'b0;

        if (rst) begin
            mbp0_q            <= 22'd0;
            mbp1_q            <= 22'd0;
            mbp2_q            <= 22'd0;
            mmu_apt_q         <= 3'd0;
            suspend_q         <= 1'b0;
            start_on_dst_q    <= 1'b1;
            irq_mask_q        <= 3'd0;
            irq_stat_q        <= 2'd0;

            q_pending_q       <= 1'b0;
            q_pop_idx_q       <= 4'd0;
            q_mix_ctrl_q      <= 8'h33;

            hfifo_wr_ptr_q    <= 2'd0;
            hfifo_rd_ptr_q    <= 2'd0;
            hfifo_be0_q       <= 4'd0;
            hfifo_be1_q       <= 4'd0;
            hfifo_bit_idx_q   <= 3'd0;

            acl_st_q          <= ACL_IDLE;
            rd_ret_st_q       <= ACL_IDLE;
            rd_tgt_q          <= RDTGT_SRC;

            src_cv_q          <= 1'b0; pat_cv_q <= 1'b0; dst_cv_q <= 1'b0; mix_cv_q <= 1'b0;
            wr_bv_q           <= 1'b0;
            wr_bbe_q          <= 8'h00;

            pend_wr_active_q        <= 1'b0;
            pend_wr_last_q          <= 2'd0;
            pend_wr_idx_q           <= 2'd0;
            post_commit_next_line_q <= 1'b0;
            post_commit_done_q      <= 1'b0;
            px_bidx_q               <= 2'd0;
            px_mix_bit_q            <= 1'b1;
            px_src_eq_pat_q         <= 1'b1;
            row_pat_ph_q            <= 1'b0;
        end else begin
            logic hfifo_flush, hfifo_pop_byte;
            hfifo_flush    = 1'b0;
            hfifo_pop_byte = 1'b0;

            // 1. MMU & ACL Register Writes (on pci_ce)
            if (pci_ce && reg_valid && reg_we && reg_ready) begin
                case (reg_addr[7:2])
                    6'h00: begin
                        if (reg_be[0]) mbp0_q[7:0]   <= reg_wdata[7:0];
                        if (reg_be[1]) mbp0_q[15:8]  <= reg_wdata[15:8];
                        if (reg_be[2]) mbp0_q[21:16] <= reg_wdata[21:16];
                    end
                    6'h01: begin
                        if (reg_be[0]) mbp1_q[7:0]   <= reg_wdata[7:0];
                        if (reg_be[1]) mbp1_q[15:8]  <= reg_wdata[15:8];
                        if (reg_be[2]) mbp1_q[21:16] <= reg_wdata[21:16];
                    end
                    6'h02: begin
                        if (reg_be[0]) mbp2_q[7:0]   <= reg_wdata[7:0];
                        if (reg_be[1]) mbp2_q[15:8]  <= reg_wdata[15:8];
                        if (reg_be[2]) mbp2_q[21:16] <= reg_wdata[21:16];
                    end
                    6'h04: if (reg_be[3]) begin // 0x13 MMU_CONTROL
                        mmu_apt_q <= reg_wdata[26:24];
                    end
                    6'h0C: begin // 0x30..0x33
                        if (reg_be[0]) begin // 0x30 ACL_SUSPEND_TERMINATE
                            suspend_q <= reg_wdata[0];
                            if (reg_wdata[1] || reg_wdata[4]) begin
                                hfifo_flush = 1'b1;
                            end
                            if (reg_wdata[4]) begin
                                q_pending_q      <= 1'b0;
                                wr_bv_q          <= 1'b0;
                                pend_wr_active_q <= 1'b0;
                                row_pat_ph_q     <= 1'b0;
                                if (!mem_inflight) acl_st_q <= ACL_IDLE;
                            end
                        end
                        if (reg_be[1]) begin // 0x31 ACL_OPERATION_STATE
                            if (reg_wdata[12]) start_on_dst_q <= 1'b1;
                            if (reg_wdata[8] || reg_wdata[11]) suspend_q <= 1'b0;
                        end
                    end
                    6'h0D: begin // 0x34..0x37
                        if (reg_be[0]) irq_mask_q <= reg_wdata[2:0];
                        if (reg_be[1]) irq_stat_q <= irq_stat_q & ~reg_wdata[9:8];
                    end
                    6'h27: begin // 0x9C MIX_CTRL live shadow for stream_ctrl_q (full dword stored in q_ram)
                        if (reg_be[0]) q_mix_ctrl_q <= reg_wdata[7:0];
                    end
                    6'h28: begin // 0xA3 ACL_DESTINATION_ADDRESS[31:24] launches queued operation
                        if (reg_be[3] && start_on_dst_q) begin
                            q_pending_q <= 1'b1;
                        end
                    end
                    default: ;
                endcase
            end

            // 2. 2D Execution Engine FSM
            case (acl_st_q)
                ACL_IDLE: begin
                    if (q_pending_q && !suspend_q && q_pop_grant_i) begin
                        q_pending_q             <= 1'b0;
                        q_pop_idx_q             <= 4'd0;
                        irq_stat_q[0]           <= 1'b1;
                        acl_start_flush_o       <= 1'b1;
                        w_mix_ctrl_q            <= q_mix_ctrl_q;

                        src_x_mod24_q           <= 5'd0;
                        pat_x_mod24_q           <= 5'd0;
                        src_y_wrap_cnt_q        <= 3'd0;
                        pat_y_wrap_cnt_q        <= 3'd0;
                        trap_pri_done_q         <= 1'b0;
                        trap_sec_done_q         <= 1'b0;
                        row_pat_ph_q            <= 1'b0;

                        hfifo_flush             = 1'b1;
                        src_cv_q                <= 1'b0;
                        pat_cv_q                <= 1'b0;
                        dst_cv_q                <= 1'b0;
                        mix_cv_q                <= 1'b0;
                        wr_bv_q                 <= 1'b0;
                        wr_bbe_q                <= 8'h00;
                        pend_wr_active_q        <= 1'b0;
                        pend_wr_idx_q           <= 2'd0;
                        post_commit_next_line_q <= 1'b0;
                        post_commit_done_q      <= 1'b0;

                        acl_st_q                <= ACL_POP;
                    end
                end

                ACL_POP: begin
                    q_pop_idx_q <= q_next_pop_idx;
                    case (q_pop_idx_q)
                        4'h0: begin
                            w_pat_init_q  <= q_ram_rd[21:0];
                            cur_pat_row_q <= q_ram_rd[21:0];
                        end
                        4'h1: begin
                            w_src_init_q  <= q_ram_rd[21:0];
                            cur_src_row_q <= q_ram_rd[21:0];
                        end
                        4'h2: begin
                            w_pat_stride_q <= {1'b0, q_ram_rd[11:0]}  + 13'd1;
                            w_src_stride_q <= {1'b0, q_ram_rd[27:16]} + 13'd1;
                        end
                        4'h3: begin
                            w_dst_stride_q <= {1'b0, q_ram_rd[11:0]} + 13'd1;
                            w_bpp_m1_q     <= q_ram_rd[21:20];
                            w_xydir_q      <= q_ram_rd[31:24];
                        end
                        4'h4: begin
                            w_pat_wrap_q  <= q_ram_rd[6:0];
                            w_xfer_dis0_q <= q_ram_rd[8];
                            w_src_wrap_q  <= q_ram_rd[22:16];
                            w_sec_xydir_q <= q_ram_rd[31:24];
                        end
                        4'h6: begin
                            logic signed [13:0] trap_init_x;
                            trap_init_x      = (is_trapezoid && (q_ram_rd[11:0] >= 12'hFF0))
                                               ? $signed({2'b11, q_ram_rd[11:0]})
                                               : $signed({2'b00, q_ram_rd[11:0]});
                            w_x_cnt_q        <= q_ram_rd[11:0];
                            trap_x_cnt_q     <= trap_init_x;
                            rem_x_q          <= trap_init_x[13] ? 12'd0 : trap_init_x[11:0];
                            rem_y_q          <= q_ram_rd[27:16];
                            line_steps_rem_q <= q_ram_rd[27:16];
                        end
                        4'h7: begin
                            w_mix_ctrl_q    <= q_ram_rd[7:0];
                            w_step_inh_q    <= q_ram_rd[15:8];
                            w_bg_rop_q      <= q_ram_rd[23:16];
                            w_fg_rop_q      <= q_ram_rd[31:24];
                            w_fg_need_src_q <= (q_ram_rd[7:0] != 8'h01) &&
                                               ((q_ram_rd[7:0] == 8'h13) || et6k_rop3_uses_src(q_ram_rd[31:24]));
                            w_bg_need_src_q <= (q_ram_rd[7:0] != 8'h01) &&
                                               ((q_ram_rd[7:0] == 8'h13) || et6k_rop3_uses_src(q_ram_rd[23:16]));
                            w_fg_need_pat_q <= (q_ram_rd[7:0] == 8'h13) || et6k_rop3_uses_pat(q_ram_rd[31:24]);
                            w_bg_need_pat_q <= (q_ram_rd[7:0] == 8'h13) || et6k_rop3_uses_pat(q_ram_rd[23:16]);
                            w_fg_need_dst_q <= et6k_rop3_uses_dst(q_ram_rd[31:24]);
                            w_bg_need_dst_q <= et6k_rop3_uses_dst(q_ram_rd[23:16]);
                        end
                        4'h8: begin
                            cur_dst_row_q <= q_ram_rd[21:0];
                        end
                        4'h9: begin
                            cur_mix_row_q   <= q_ram_rd[24:0];
                            hfifo_bit_idx_q <= q_ram_rd[2:0];
                        end
                        4'hA: begin
                            w_mix_yoff_q <= q_ram_rd[14:0];
                            bres_err_q   <= $signed(q_ram_rd[31:16]);
                        end
                        4'hB: begin
                            w_delta_min_q <= q_ram_rd[11:0];
                            w_delta_maj_q <= q_ram_rd[27:16];
                            if (!w_xydir_q[5]) bres_err_q <= $signed({4'd0, q_ram_rd[27:16]});
                        end
                        4'hC: begin
                            sec_err_q <= $signed(q_ram_rd[31:16]);
                        end
                        default: begin
                            w_sec_dmin_q <= q_ram_rd[11:0];
                            w_sec_dmaj_q <= q_ram_rd[27:16];
                            if (!w_sec_xydir_q[5]) sec_err_q <= $signed({4'd0, q_ram_rd[27:16]});
                            acl_st_q     <= ACL_WAIT_WC;
                        end
                    endcase
                end

                ACL_WAIT_WC: begin
                    cur_pat_q <= cur_pat_row_q;
                    cur_src_q <= cur_src_row_q;
                    cur_dst_q <= cur_dst_row_q;
                    cur_mix_q <= cur_mix_row_q;
                    if ((w_xydir_q[7] && w_xydir_q[2]) || is_stretch_line) begin
                        case (w_bpp_m1_q)
                            2'd0:    line_steps_rem_q <= w_x_cnt_q;
                            2'd1:    line_steps_rem_q <= {1'b0, w_x_cnt_q[11:1]};
                            2'd2:    line_steps_rem_q <= acl_div3_prod_w[27:16] - 12'd1;
                            default: line_steps_rem_q <= {2'b00, w_x_cnt_q[11:2]};
                        endcase
                    end
                    if (!wc_busy_i && !suspend_q) begin
                        acl_st_q <= (is_stretch_line && !w_xydir_q[2]) ? ACL_STR_SKIP : ACL_PIX_START;
                    end
                end

                // Drain pending 1..4 pixel bytes into the 64-bit write coalescer,
                // or determine the Mix bit for the next pixel.
                ACL_PIX_START: begin
                    if (suspend_q) begin
                        // Stay quiescent while suspended
                    end else if (pend_wr_active_q) begin
                        logic [21:0] wa;
                        logic [7:0]  wb;
                        wa = px_dst0_addr_q;
                        wb = px_out_byte_q[pend_wr_idx_q];
                        if (!wr_bv_q || (wr_btag_q == wa[21:3])) begin
                            wr_bv_q                       <= 1'b1;
                            wr_btag_q                     <= wa[21:3];
                            if (!wr_bv_q) wr_bbe_q        <= (8'h01 << wa[2:0]);
                            else          wr_bbe_q[wa[2:0]] <= 1'b1;
                            wr_bqw_q[{wa[2:0], 3'b000} +: 8] <= wb;
                            // Keep read caches coherent if overlapping destination qword is modified
                            if (src_cv_q && (src_ctag_q == wa[21:3])) src_cv_q <= 1'b0;
                            if (dst_cv_q && (dst_ctag_q == wa[21:3])) dst_cv_q <= 1'b0;
                            if (pat_cv_q && (pat_ctag_q == wa[21:3])) pat_cv_q <= 1'b0;
                            if (!dst_x_step_inh) begin
                                px_dst0_addr_q <= dst_step1_val;
                            end
                            if (pend_wr_idx_q == pend_wr_last_q) pend_wr_active_q <= 1'b0;
                            else                                 pend_wr_idx_q    <= pend_wr_idx_q + 2'd1;
                        end else begin
                            acl_st_q <= ACL_WR_FLUSH;
                        end
                    end else if (post_commit_done_q) begin
                        post_commit_done_q <= 1'b0;
                        if (wr_bv_q) begin
                            acl_st_q <= ACL_FINAL_WR;
                        end else begin
                            irq_stat_q[1] <= 1'b1;
                            acl_st_q      <= ACL_IDLE;
                        end
                    end else if (post_commit_next_line_q) begin
                        post_commit_next_line_q <= 1'b0;
                        acl_st_q                <= ACL_NEXT_ROW;
                    end else if (is_trapezoid && (trap_x_cnt_q < 14'sd0)) begin
                        if (rem_y_q == 12'd0) post_commit_done_q <= 1'b1;
                        else                  acl_st_q           <= ACL_NEXT_ROW;
                    end else begin
                        // Start a new pixel! Resolve Mix bit first.
                        px_bidx_q       <= 2'd0;
                        px_src_eq_pat_q <= 1'b1;

                        if (is_vram_mix) begin
                            if (mix_hit) begin
                                logic [2:0] mb_idx;
                                mb_idx       = mix_msb_first ? (3'd7 - cur_mix_q[2:0]) : cur_mix_q[2:0];
                                px_mix_bit_q <= mix_byte_rd[mb_idx];
                                if (!w_step_inh_q[3]) cur_mix_q <= cur_mix_q + 25'd1;
                                acl_st_q     <= ACL_BYTE_STEP;
                            end else begin
                                rd_tgt_q    <= RDTGT_MIX;
                                rd_req_qw_q <= cur_mix_q[24:6];
                                rd_ret_st_q <= ACL_PIX_START;
                                acl_st_q    <= ACL_RD_REQ;
                            end
                        end else if (is_cpu_mix) begin
                            if (!hfifo_empty) begin
                                logic [2:0] cb_idx;
                                cb_idx       = mix_msb_first ? (3'd7 - hfifo_bit_idx_q) : hfifo_bit_idx_q;
                                px_mix_bit_q <= hfifo_head_byte[cb_idx];
                                if (hfifo_bit_idx_q == 3'd7) begin
                                    hfifo_bit_idx_q <= 3'd0;
                                    hfifo_pop_byte  = 1'b1;
                                end else begin
                                    hfifo_bit_idx_q <= hfifo_bit_idx_q + 3'd1;
                                end
                                acl_st_q <= ACL_BYTE_STEP;
                            end
                        end else begin
                            px_mix_bit_q <= 1'b1;
                            acl_st_q     <= ACL_BYTE_STEP;
                        end
                    end
                end

                ACL_BYTE_STEP: begin
                    if (suspend_q) begin
                        // Wait
                    end else if (is_cpu_src && hfifo_empty) begin
                        // Wait for host CPU write to MMU2
                    end else if (need_src && !src_hit) begin
                        rd_tgt_q    <= RDTGT_SRC;
                        rd_req_qw_q <= cur_src_q[21:3];
                        rd_ret_st_q <= ACL_BYTE_STEP;
                        acl_st_q    <= ACL_RD_REQ;
                    end else if (need_pat && !pat_hit) begin
                        rd_tgt_q    <= RDTGT_PAT;
                        rd_req_qw_q <= cur_pat_q[21:3];
                        rd_ret_st_q <= ACL_BYTE_STEP;
                        acl_st_q    <= ACL_RD_REQ;
                    end else if (need_dst && !dst_hit) begin
                        rd_tgt_q    <= RDTGT_DST;
                        rd_req_qw_q <= cur_dst_q[21:3];
                        rd_ret_st_q <= ACL_BYTE_STEP;
                        acl_st_q    <= ACL_RD_REQ;
                    end else begin
                        logic end_of_x, last_px_byte;

                        rop_sb_q <= is_cpu_src ? hfifo_head_byte : src_byte_rd;
                        rop_pb_q <= pat_byte_rd;
                        rop_dst_addr_q <= cur_dst_q;

                        if (is_cpu_src) hfifo_pop_byte = 1'b1;

                        end_of_x     = !is_linedraw && (rem_x_q == 12'd0);
                        last_px_byte = (px_bidx_q == w_bpp_m1_q) || end_of_x;
                        rop_end_of_x_q     <= end_of_x;
                        rop_last_px_byte_q <= last_px_byte;

                        // Advance SRC & DST X byte pointers here; PAT advances next cycle in ACL_ROP_CALC
                        if (!is_linedraw || !last_px_byte) begin
                            if (!w_step_inh_q[1]) begin
                                cur_src_q     <= chan_nxt;
                                src_x_mod24_q <= chan_mod24_nxt;
                            end
                            if (!dst_x_step_inh) cur_dst_q <= dst_step1_val;
                        end
                        if (!is_linedraw && (rem_x_q != 12'd0)) begin
                            rem_x_q <= rem_x_q - 12'd1;
                        end

                        acl_st_q <= ACL_ROP_CALC;
                    end
                end

                ACL_ROP_CALC: begin
                    logic [7:0] ob;
                    logic       eq_now;
                    ob     = apply_rop3_8(active_rop, rop_pb_q, rop_sb_q, dst_byte_rd);
                    eq_now = px_src_eq_pat_q && (rop_sb_q == rop_pb_q);

                    px_src_eq_pat_q          <= eq_now;
                    if (px_bidx_q == 2'd0) px_dst0_addr_q <= rop_dst_addr_q;
                    px_out_byte_q[px_bidx_q] <= ob;

                    if ((!is_linedraw || !rop_last_px_byte_q) && !w_step_inh_q[2]) begin
                        cur_pat_q     <= chan_nxt;
                        pat_x_mod24_q <= chan_mod24_nxt;
                    end

                    if (!rop_last_px_byte_q) begin
                        px_bidx_q <= px_bidx_q + 2'd1;
                        acl_st_q  <= ACL_BYTE_STEP;
                    end else begin
                        // Pixel complete: enqueue output bytes unless color-key transparent or NOP (0xAA)
                        if (!(is_transp_mode && eq_now) && (active_rop != 8'hAA) && !w_xfer_dis0_q) begin
                            pend_wr_active_q <= 1'b1;
                            pend_wr_last_q   <= px_bidx_q;
                            pend_wr_idx_q    <= 2'd0;
                        end

                        if (is_linedraw) begin
                            if (line_steps_rem_q == 12'd0) begin
                                post_commit_done_q <= 1'b1;
                                acl_st_q           <= ACL_PIX_START;
                            end else begin
                                acl_st_q           <= ACL_LINE_STEP;
                            end
                        end else if (rop_end_of_x_q) begin
                            if (rem_y_q == 12'd0) begin
                                post_commit_done_q <= 1'b1;
                            end else begin
                                post_commit_next_line_q <= 1'b1;
                            end
                            acl_st_q <= ACL_PIX_START;
                        end else begin
                            acl_st_q <= ACL_PIX_START;
                        end
                    end
                end

                ACL_LINE_STEP: begin
                    logic [21:0] dst_stepped, src_stepped;
                    line_steps_rem_q <= line_steps_rem_q - 12'd1;
                    cur_pat_q        <= cur_pat_row_q;
                    if (is_stretch_line) begin
                        dst_stepped   = line_dx_raw;
                        cur_dst_row_q <= dst_stepped;
                        cur_dst_q     <= dst_stepped;
                        if (w_xydir_q[2]) begin
                            bres_err_q    <= pri_err_next;
                            src_stepped   = line_step_minor ? chan_nxt : cur_src_row_q;
                            cur_src_row_q <= src_stepped;
                            cur_src_q     <= src_stepped;
                            acl_st_q      <= ACL_PIX_START;
                        end else begin
                            acl_st_q      <= ACL_STR_SKIP;
                        end
                    end else begin
                        bres_err_q    <= pri_err_next;
                        dst_stepped   = (!w_xydir_q[2] || line_step_minor) ? dst_y_raw : line_dx_step;
                        cur_dst_row_q <= dst_stepped;
                        cur_dst_q     <= dst_stepped;
                        cur_src_q     <= cur_src_row_q;
                        acl_st_q      <= ACL_PIX_START;
                    end
                end

                ACL_STR_SKIP: begin
                    bres_err_q    <= pri_err_next;
                    cur_src_row_q <= chan_nxt;
                    if (line_step_minor || (w_delta_min_q == 12'd0)) begin
                        cur_src_q <= cur_src_row_q;
                        acl_st_q  <= ACL_PIX_START;
                    end
                end

                ACL_NEXT_ROW: begin
                    if (!row_pat_ph_q) begin
                        if (!w_step_inh_q[1]) begin
                            cur_src_row_q    <= chan_nxt;
                            src_y_wrap_cnt_q <= chan_ycnt_nxt;
                        end
                        if (!w_step_inh_q[0]) cur_dst_row_q <= dst_y_raw;
                        src_x_mod24_q <= 5'd0;
                        pat_x_mod24_q <= 5'd0;

                        if (!w_step_inh_q[3] && !is_cpu_mix) begin
                            cur_mix_row_q <= cur_mix_row_q + {10'd0, w_mix_yoff_q};
                        end
                        if (is_cpu_mix) begin
                            if ((hfifo_bit_idx_q != 3'd0) && !hfifo_empty) hfifo_pop_byte = 1'b1;
                            hfifo_bit_idx_q <= cur_mix_row_q[2:0];
                        end
                        rem_y_q      <= rem_y_q - 12'd1;
                        row_pat_ph_q <= 1'b1;
                    end else begin
                        logic [21:0] np_row;
                        np_row = w_step_inh_q[2] ? cur_pat_row_q : chan_nxt;
                        if (!w_step_inh_q[2]) pat_y_wrap_cnt_q <= chan_ycnt_nxt;
                        cur_pat_row_q <= np_row;
                        cur_pat_q     <= np_row;
                        cur_src_q     <= cur_src_row_q;
                        cur_dst_q     <= cur_dst_row_q;
                        cur_mix_q     <= cur_mix_row_q;
                        row_pat_ph_q  <= 1'b0;

                        if (is_trapezoid) begin
                            trap_pri_done_q <= 1'b0;
                            trap_sec_done_q <= 1'b0;
                            acl_st_q        <= ACL_TRAP_STEP;
                        end else begin
                            rem_x_q  <= w_x_cnt_q;
                            acl_st_q <= ACL_PIX_START;
                        end
                    end
                end

                ACL_TRAP_STEP: begin
                    if (row_pat_ph_q) begin
                        row_pat_ph_q  <= 1'b0;
                        cur_pat_row_q <= chan_nxt;
                    end else if (trap_pri_done_q && trap_sec_done_q) begin
                        cur_dst_q <= cur_dst_row_q;
                        cur_pat_q <= cur_pat_row_q;
                        cur_src_q <= cur_src_row_q;
                        rem_x_q   <= trap_x_cnt_q[13] ? 12'd0 : trap_x_cnt_q[11:0];
                        acl_st_q  <= ACL_PIX_START;
                    end else begin
                        logic signed [13:0] bpp_pos, bpp_neg, edge_dx;
                        logic               edge_maj_x, edge_dec_x, edge_dmaj_nz, edge_step_x, edge_fin;

                        bpp_pos      = $signed({11'd0, line_bpp_bytes[2:0]});
                        bpp_neg      = -bpp_pos;
                        edge_maj_x   = bres_use_sec ? w_sec_xydir_q[2] : w_xydir_q[2];
                        edge_dec_x   = bres_use_sec ? w_sec_xydir_q[0] : w_xydir_q[0];
                        edge_dmaj_nz = (bres_dmaj_in != 12'd0);
                        edge_step_x  = edge_maj_x ? edge_dmaj_nz : line_step_minor;
                        edge_fin     = !edge_maj_x || !edge_dmaj_nz || line_step_minor;
                        edge_dx      = edge_step_x
                                       ? ((edge_dec_x ^ bres_use_sec) ? bpp_pos : bpp_neg)
                                       : 14'sd0;

                        if (!edge_maj_x || edge_dmaj_nz) begin
                            if (bres_use_sec) sec_err_q  <= pri_err_next;
                            else              bres_err_q <= pri_err_next;
                        end

                        if (!bres_use_sec && edge_step_x) begin
                            cur_dst_row_q <= line_dx_raw;
                            if (!w_step_inh_q[1]) cur_src_row_q <= chan_nxt;
                            if (!w_step_inh_q[2]) row_pat_ph_q  <= 1'b1;
                        end

                        trap_x_cnt_q <= trap_x_cnt_q + edge_dx;
                        if (edge_fin) begin
                            if (bres_use_sec) trap_sec_done_q <= 1'b1;
                            else              trap_pri_done_q <= 1'b1;
                        end
                    end
                end

                ACL_RD_REQ: begin
                    // If wr_buf holds dirty bytes for the exact qword we are about to read,
                    // flush wr_buf first so read-after-write is 100% coherent!
                    if (wr_bv_q && (wr_btag_q == rd_req_qw_q)) begin
                        acl_st_q <= ACL_WR_FLUSH;
                    end else if (acl_mem_ready) begin
                        if (acl_mem_rvalid) begin
                            case (rd_tgt_q)
                                RDTGT_MIX: begin mix_cv_q <= 1'b1; mix_ctag_q <= rd_req_qw_q; end
                                RDTGT_SRC: begin src_cv_q <= 1'b1; src_ctag_q <= rd_req_qw_q; end
                                RDTGT_PAT: begin pat_cv_q <= 1'b1; pat_ctag_q <= rd_req_qw_q; end
                                RDTGT_DST: begin dst_cv_q <= 1'b1; dst_ctag_q <= rd_req_qw_q; end
                            endcase
                            acl_st_q <= rd_ret_st_q;
                        end else begin
                            acl_st_q <= ACL_RD_RSP;
                        end
                    end
                end

                ACL_RD_RSP: begin
                    if (acl_mem_rvalid) begin
                        case (rd_tgt_q)
                            RDTGT_MIX: begin mix_cv_q <= 1'b1; mix_ctag_q <= rd_req_qw_q; end
                            RDTGT_SRC: begin src_cv_q <= 1'b1; src_ctag_q <= rd_req_qw_q; end
                            RDTGT_PAT: begin pat_cv_q <= 1'b1; pat_ctag_q <= rd_req_qw_q; end
                            RDTGT_DST: begin dst_cv_q <= 1'b1; dst_ctag_q <= rd_req_qw_q; end
                        endcase
                        acl_st_q <= rd_ret_st_q;
                    end
                end

                ACL_WR_FLUSH: begin
                    if (acl_mem_ready) begin
                        wr_bv_q  <= 1'b0;
                        wr_bbe_q <= 8'h00;
                        acl_st_q <= pend_wr_active_q ? ACL_PIX_START : ACL_RD_REQ;
                    end
                end

                ACL_FINAL_WR: begin
                    if (acl_mem_ready) begin
                        wr_bv_q       <= 1'b0;
                        wr_bbe_q      <= 8'h00;
                        irq_stat_q[1] <= 1'b1;
                        acl_st_q      <= ACL_IDLE;
                    end
                end

                default: acl_st_q <= ACL_IDLE;
            endcase

            // 3. Host-to-Screen MMU2 FIFO pointer & lane-mask update
            if (hfifo_flush) begin
                hfifo_wr_ptr_q  <= 2'd0;
                hfifo_rd_ptr_q  <= 2'd0;
                hfifo_bit_idx_q <= 3'd0;
            end else begin
                if (hfifo_push) begin
                    if (hfifo_wr_ptr_q[0]) hfifo_be1_q <= host_data_be;
                    else                   hfifo_be0_q <= host_data_be;
                    hfifo_wr_ptr_q <= hfifo_wr_ptr_q + 2'd1;
                end
                if (hfifo_pop_byte) begin
                    if (hfifo_nxt_be == 4'd0) begin
                        hfifo_rd_ptr_q <= hfifo_rd_ptr_q + 2'd1;
                    end else if (hfifo_rd_ptr_q[0]) begin
                        hfifo_be1_q <= hfifo_nxt_be;
                    end else begin
                        hfifo_be0_q <= hfifo_nxt_be;
                    end
                end
            end
        end
    end

    // Suppress unused-signal warnings on shadow-only control bits
    always_comb begin
        if (&{1'b0, reg_addr[1:0], irq_mask_q[2], w_xydir_q[3],
              w_sec_xydir_q[7:6], w_sec_xydir_q[3], w_sec_xydir_q[1], w_step_inh_q[4]}) begin
        end
    end

endmodule

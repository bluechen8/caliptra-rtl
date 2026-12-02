// SPDX-License-Identifier: Apache-2.0
// Level refresh from a q0-only ciphertext. Snapshot preserves q0
// coefficient-domain residues in the existing FFT real bank. Lift centers at
// q0/2, maps to each target limb's prime, and adds the SAME sampled error in each limb.
// No division, floating point or additional vector storage; the only
// multiplier is the snapshot ratio stage below.
// With the one-limb resident key, the K lane rebuilds the target limb's key
// in the same pass: it reads the ternary secret from K.sample at the same
// address and writes it, mapped to {0, k_scale, q - k_scale}, with the lift.
// zero_src lifts a zero message instead of the snapshot, so the pass writes
// the sampled error alone (an evaluation-key row, docs/fhe/21).
// The snapshot also applies REFRESH's output ratio: each q0 residue x, centred
// into (-q0/2, q0/2], becomes round_half_up(x * ratio_mul / 2^ratio_shift)
// mod q0, so the lift re-encrypts round(x * r) (docs/fhe/22). Three pipeline
// stages on |x| and its sign, used and clocked only in snapshot passes: the
// snapshot's writes come RATIO_LAT cycles later for every word, and lift
// passes keep their timing. ratio_mul = 2^20 and ratio_shift = 20 (r = 1)
// write x unchanged.
module CenterLift #(
    parameter int LOGN = 13,
    parameter int BRAM_RD_LAT = 2
)(
    input logic clk, rst, snapshot, zero_src,
    input logic [53:0] target_q,
    output logic [LOGN-1:0] rd_addr, wr_addr,
    input logic [63:0] msg0, msg1, saved,
    input logic [63:0] k0, k1,          // K rows read with msg0/msg1
    input logic [53:0] k_scale,
    input logic [20:0] ratio_mul,       // 2^20 + M; held for the pass
    input logic [6:0]  ratio_shift,     // min(20 - e, 67); held for the pass
    output logic [53:0] wr_data,
    output logic [53:0] k_data,         // K.low, written with wr_data
    output logic wr_en, done
);
    localparam logic [53:0] SOURCE_Q = 54'd70368593182721;
    // q0 = 2^46 - FOLD_C, so 2^46 = FOLD_C (mod q0).
    localparam logic [27:0] FOLD_C = 28'd150994943;   // 9 * 2^24 - 1
    localparam int RATIO_LAT = 3;
    logic issued_last;
    logic [LOGN-1:0] addr_pipe [0:BRAM_RD_LAT-1];
    logic [BRAM_RD_LAT-1:0] valid_pipe;
    logic [63:0] msg, k;
    logic [1:0] k_code;                 // K.sample of the row being written
    logic [53:0] source, lifted;
    logic [54:0] sum;
    logic [4:0] magnitude;
    // Snapshot ratio pipeline on |x| and its sign. |x| <= (q0 - 1)/2 < 2^45 and
    // ratio_mul < 2^21, so the product and the rounded quotient are below 2^66.
    logic [53:0] snap_in;
    logic        neg;
    logic [44:0] mag;
    logic [65:0] product_q, magn;
    logic [66:0] half, bias, biased;
    logic [47:0] fold1;
    logic [46:0] fold2;
    logic [46:0] fold2_q;
    logic [45:0] residue;
    logic [65:0] magn_q;
    logic        neg0_q, neg1_q, neg2_q;
    logic [RATIO_LAT-1:0] snap_valid;
    always_comb begin
        msg = addr_pipe[BRAM_RD_LAT-1][0] ? msg1 : msg0;
        k = addr_pipe[BRAM_RD_LAT-1][0] ? k1 : k0;
        source = zero_src ? 54'd0 : saved[53:0];
        lifted = source > (SOURCE_Q >> 1) ? target_q - (SOURCE_Q - source) : source;
        magnitude = msg[60:56];
        // Sign-magnitude CBD sample in M's high byte; magnitude <= 31.
        if (msg[61])
            sum = lifted >= magnitude ? {1'b0,lifted} - magnitude
                                      : {1'b0,lifted} + target_q - magnitude;
        else begin
            sum = {1'b0,lifted} + magnitude;
            if (sum >= {1'b0,target_q}) sum = sum - target_q;
        end
        // Stage 1: centre the residue as sign and magnitude, then multiply by
        // 2^20 + M. The input is held at 0 outside snapshot passes so the
        // centring and the multiplier do not toggle.
        snap_in = snapshot ? msg[53:0] : 54'd0;
        neg = snap_in > (SOURCE_Q >> 1);
        mag = neg ? 45'(SOURCE_Q - snap_in) : 45'(snap_in);
        // Stage 2: round half up, y = floor((x * mul + 2^(s-1)) / 2^s). For
        // x = -P that is -floor((P + 2^(s-1) - 1) / 2^s), so the magnitude's
        // bias is 2^(s-1), less 1 when negative; none when s = 0.
        half = 67'(68'(68'd1 << ratio_shift) >> 1);
        bias = half - 67'(neg0_q && half != '0);
        biased = 67'(product_q) + bias;
        magn = 66'(biased >> ratio_shift);
        // Stage 3: reduce |y| mod q0 by two folds of 2^46 = FOLD_C.
        fold1 = 48'(magn_q[45:0]) + 48'(magn_q[65:46]) * 48'(FOLD_C);
        fold2 = 47'(fold1[45:0]) + 47'(fold1[47:46]) * 47'(FOLD_C);
        // fold2_q < 2^46 + 2^31 < 2 q0: one subtraction, then the sign.
        residue = fold2_q >= 47'(SOURCE_Q) ? 46'(fold2_q - 47'(SOURCE_Q)) : fold2_q[45:0];
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            snap_valid <= '0;
            product_q <= '0;
            neg0_q    <= 1'b0;
            magn_q    <= '0;
            neg1_q    <= 1'b0;
            fold2_q   <= '0;
            neg2_q    <= 1'b0;
        end else if (snapshot) begin
            snap_valid <= {snap_valid[RATIO_LAT-2:0], valid_pipe[BRAM_RD_LAT-1]};
            product_q <= 66'(mag) * 66'(ratio_mul);
            neg0_q    <= neg;
            magn_q    <= magn;
            neg1_q    <= neg0_q;
            fold2_q   <= fold2;
            neg2_q    <= neg1_q;
        end
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            rd_addr <= '0;
            issued_last <= 1'b0;
            valid_pipe <= '0;
            wr_addr <= '0;
            wr_data <= '0;
            k_code <= '0;
            wr_en <= 1'b0;
            done <= 1'b0;
            for (int i=0; i<BRAM_RD_LAT; i++) addr_pipe[i] <= '0;
        end else begin
            if (!issued_last) begin
                if (&rd_addr) issued_last <= 1'b1;
                else rd_addr <= rd_addr + 1'b1;
            end
            addr_pipe[0] <= rd_addr;
            valid_pipe[0] <= !issued_last;
            for (int i=1; i<BRAM_RD_LAT; i++) begin
                addr_pipe[i] <= addr_pipe[i-1];
                valid_pipe[i] <= valid_pipe[i-1];
            end
            // Snapshot writes leave the ratio pipeline RATIO_LAT cycles later.
            // They are back to back from address 0, so a counter gives the
            // address.
            wr_addr <= snapshot ? wr_addr + LOGN'(wr_en) : addr_pipe[BRAM_RD_LAT-1];
            wr_data <= snapshot ? (neg2_q && residue != '0 ? 54'(SOURCE_Q) - 54'(residue) : 54'(residue))
                                : sum[53:0];
            k_code <= k[57:56];
            wr_en <= snapshot ? snap_valid[RATIO_LAT-1] : valid_pipe[BRAM_RD_LAT-1];
            // Completion follows the last committed SRAM write.
            if (wr_en && (&wr_addr)) done <= 1'b1;
        end
    end
    // Ternary sign-magnitude, as RNSErrorPolys maps it; target_q and k_scale
    // hold for the pass, so the map follows the 2-bit register.
    assign k_data = k_code[1] ? target_q - k_scale : (k_code[0] ? k_scale : 54'd0);
endmodule

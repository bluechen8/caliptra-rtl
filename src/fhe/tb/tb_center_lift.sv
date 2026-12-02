// SPDX-License-Identifier: Apache-2.0
// CenterLift with the REFRESH ratio stage (docs/fhe/22), against two references:
//   - snapshot passes: every written word against center_lift_vectors.py's
//     exact model, each address written once, done exactly RATIO_LAT = 3
//     cycles after the frozen CenterLift's, for every ratio;
//   - LIFT and LIFTZ passes: every output, every cycle, identical to the frozen
//     CenterLift (CenterLiftRef, built from the pre-ratio commit), with random
//     message, saved, sample and key words and a random ratio on the ports.
// Expect: "tb_center_lift: PASS".
module tb_center_lift;
  localparam int LOGN = `CL_LOGN;
  localparam int N = 1 << LOGN;
  localparam int LAT = 2;
  localparam int RATIO_LAT = 3;
  localparam int NCASE = `CL_NCASE;
  localparam logic [53:0] Q0 = 54'd70368593182721;
  localparam logic [53:0] QT = 54'd70368743653377;   // some other 46-bit limb prime

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst, snapshot, zero_src;
  logic [53:0] target_q, k_scale;
  logic [20:0] ratio_mul;
  logic [6:0]  ratio_shift;
  logic [63:0] msg0, msg1, saved, k0, k1;
  logic [LOGN-1:0] rd_addr, wr_addr, r_rd_addr, r_wr_addr;
  logic [53:0] wr_data, k_data, r_wr_data, r_k_data;
  logic wr_en, done, r_wr_en, r_done;

  CenterLift #(.LOGN(LOGN), .BRAM_RD_LAT(LAT)) dut (
    .clk, .rst, .snapshot, .zero_src, .target_q, .rd_addr, .wr_addr,
    .msg0, .msg1, .saved, .k0, .k1, .k_scale, .ratio_mul, .ratio_shift,
    .wr_data, .k_data, .wr_en, .done);
  CenterLiftRef #(.LOGN(LOGN), .BRAM_RD_LAT(LAT)) ref_cl (
    .clk, .rst, .snapshot, .zero_src, .target_q, .rd_addr(r_rd_addr), .wr_addr(r_wr_addr),
    .msg0, .msg1, .saved, .k0, .k1, .k_scale,
    .wr_data(r_wr_data), .k_data(r_k_data), .wr_en(r_wr_en), .done(r_done));

  // Synchronous SRAM model with LAT cycles of read latency.
  logic [63:0] mem_msg [N], mem_saved [N], mem_k [N];
  logic [LOGN-1:0] ad [LAT];
  always_ff @(posedge clk) begin
    ad[0] <= rd_addr;
    for (int i = 1; i < LAT; i++) ad[i] <= ad[i-1];
  end
  assign msg0  = mem_msg[ad[LAT-1]];
  assign msg1  = mem_msg[ad[LAT-1]];
  assign saved = mem_saved[ad[LAT-1]];
  assign k0    = mem_k[ad[LAT-1]];
  assign k1    = mem_k[ad[LAT-1]];

  logic [27:0] cases [NCASE];
  logic [55:0] vin [NCASE*N], vexp [NCASE*N];
  int errors = 0;

  task automatic fail(string what);
    errors++;
    if (errors <= 20) $display("tb_center_lift: MISMATCH %s", what);
  endtask

  // One pass; returns the cycles from reset release to done for both modules.
  task automatic pass(output int t_dut, output int t_ref, input bit compare_all,
                      ref logic [53:0] got [N], ref int writes [N]);
    int t;
    t_dut = -1; t_ref = -1;
    for (int i = 0; i < N; i++) writes[i] = 0;
    rst = 1'b1;
    repeat (3) @(posedge clk);
    #1 rst = 1'b0;
    for (t = 0; t < 4 * N && (t_dut < 0 || t_ref < 0); t++) begin
      @(posedge clk); #1;
      if (rd_addr != r_rd_addr) fail($sformatf("rd_addr at cycle %0d", t));
      if (wr_en) begin got[wr_addr] = wr_data; writes[wr_addr]++; end
      if (compare_all && {wr_en, done} != {r_wr_en, r_done})
        fail($sformatf("wr_en/done at cycle %0d", t));
      if (compare_all && wr_en && ({wr_addr, wr_data, k_data} != {r_wr_addr, r_wr_data, r_k_data}))
        fail($sformatf("write at cycle %0d: addr %0d data %h/%h k %h/%h",
                       t, wr_addr, wr_data, r_wr_data, k_data, r_k_data));
      if (done && t_dut < 0) t_dut = t;
      if (r_done && t_ref < 0) t_ref = t;
    end
    if (t_dut < 0 || t_ref < 0) fail("pass did not complete");
  endtask

  initial begin
    logic [53:0] got [N];
    int writes [N];
    int td, tr;
    $readmemh({`CL_VEC_DIR, "/cases.hex"}, cases);
    $readmemh({`CL_VEC_DIR, "/in.hex"}, vin);
    $readmemh({`CL_VEC_DIR, "/exp.hex"}, vexp);
    target_q = QT; k_scale = 54'h12345678;

    // Snapshot passes: the ratio stage against the exact model.
    snapshot = 1'b1; zero_src = 1'b0;
    for (int c = 0; c < NCASE; c++) begin
      {ratio_mul, ratio_shift} = cases[c];
      for (int i = 0; i < N; i++) begin
        // Canonical residue in [53:0]; junk in the high byte must be ignored.
        mem_msg[i] = {10'($urandom), vin[c*N + i][53:0]};
        mem_saved[i] = {$urandom, $urandom};
        mem_k[i] = {$urandom, $urandom};
      end
      pass(td, tr, 1'b0, got, writes);
      if (td != tr + RATIO_LAT)
        fail($sformatf("case %0d: snapshot done at %0d, frozen at %0d (want +%0d)", c, td, tr, RATIO_LAT));
      for (int i = 0; i < N; i++) begin
        if (writes[i] != 1) fail($sformatf("case %0d: address %0d written %0d times", c, i, writes[i]));
        else if (got[i] != vexp[c*N + i][53:0])
          fail($sformatf("case %0d (mul %h shift %0d) x[%0d] = %h: got %h want %h",
                         c, ratio_mul, ratio_shift, i, vin[c*N + i][53:0], got[i], vexp[c*N + i][53:0]));
      end
    end

    // LIFT and LIFTZ: identical to the frozen module whatever the ratio ports hold.
    snapshot = 1'b0;
    for (int c = 0; c < 8; c++) begin
      zero_src = c[0];
      ratio_mul = 21'($urandom); ratio_shift = 7'($urandom_range(0, 67));
      for (int i = 0; i < N; i++) begin
        logic [53:0] x;
        x = 54'({$urandom, $urandom}) % Q0;
        mem_msg[i] = {2'b0, 1'($urandom), 5'($urandom), 2'b0, 54'({$urandom, $urandom}) % QT};
        mem_saved[i] = {10'($urandom), x};
        mem_k[i] = {6'($urandom), 2'($urandom), 56'({$urandom, $urandom})};
      end
      pass(td, tr, 1'b1, got, writes);
      if (td != tr) fail($sformatf("lift %0d: done at %0d, frozen at %0d", c, td, tr));
      for (int i = 0; i < N; i++)
        if (writes[i] != 1) fail($sformatf("lift %0d: address %0d written %0d times", c, i, writes[i]));
    end

    if (errors == 0)
      $display("tb_center_lift: PASS (%0d snapshot ratios x %0d words, 8 lift passes)", NCASE, N);
    else
      $display("tb_center_lift: FAIL (%0d mismatches)", errors);
    $finish;
  end
endmodule

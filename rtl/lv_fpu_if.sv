// ============================================================================
// lv_fpu_if : attachment point for floating-point units of any latency
//
// Contract
//   * The latency of every (class, format) pair is a package parameter
//     (lv_pkg::FP_LAT_*).  Single and double precision are independent.
//   * Fixed-latency classes (FMA, CONV, MISC): a request accepted in cycle t
//     must drive rsp_* in cycle t + L - 1, where t is the first cycle in which
//     req is high and L = fp_latency(class, format), 2 <= L <= FP_LAT_MAX.
//     The unit has to be fully pipelined.  The core reserves the result bus
//     when it issues, so results of different latencies never collide, and it
//     wakes consumers early, so L is also the issue-to-issue latency.
//   * Variable-latency class (DIV): one operation at a time.  div_done stays
//     high with stable div_* data until div_take.
//   * The unit does not have to know about flushes: results of cancelled
//     operations are dropped by the core.  div_kill aborts the iterative unit.
//   * Operands and results are 64-bit registers; singles are NaN-boxed.
// ============================================================================
interface lv_fpu_if;
  logic       req;
  logic [5:0] op;  // lv_pkg::fpop_e
  logic       fmt;  // 0: single, 1: double
  logic [2:0] rm;  // resolved rounding mode (never DYN)
  logic [63:0] a, b, c;
  logic [63:0] ia;  // integer operand
  logic [63:0] rsp_data;  // result: of the units with a fixed latency, or of the divider with div_sel
  logic [63:0] rsp_int;  // the same if the result is an integer: these come from fewer units
  logic [4:0] rsp_flags;  // {NV, DZ, OF, UF, NX}
  // iterative unit
  logic div_done;
  logic [63:0] div_data;
  logic [4:0] div_flags;
  logic div_take;
  logic div_kill;
  logic div_sel;  // the result of this cycle is that of the divider

  modport core(
      output req, op, fmt, rm, a, b, c, ia, div_take, div_kill, div_sel,
      input rsp_data, rsp_int, rsp_flags, div_done, div_data, div_flags
  );
  modport unit(
      input req, op, fmt, rm, a, b, c, ia, div_take, div_kill, div_sel,
      output rsp_data, rsp_int, rsp_flags, div_done, div_data, div_flags
  );
endinterface

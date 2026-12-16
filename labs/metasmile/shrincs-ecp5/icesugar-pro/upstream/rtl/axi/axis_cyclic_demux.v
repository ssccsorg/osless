// axis_cyclic_demux.v -- one stream dealt to N, a frame at a time, in strict
// turn. Brought in as source from the Blitz card's project (its rtl/axis/,
// 2026-12-07). Project code here: changes are made in this copy (its reset is
// this design's: `rst`, high, taken on the clock).
//
// One pointer selects the output; every frame goes to the pointed output,
// whole; the pointer moves on to the next output with the frame's last beat
// (TLAST). No lock register: the pointer only moves on TLAST, so it is the
// frame lock.
//
// Why strict turns and not "whoever is ready": the consumers here run on one
// clock and every job costs the same fixed time, so dealing in turn gives
// the same throughput, and no valid depends on any ready
// (m_tvalid[sel] = s_tvalid, s_tready = m_tready[sel]).
//
// What it does when an output never becomes ready: the whole stream stalls.
// A consumer with a fixed service time that stops is a broken invariant, and
// the design fails loudly rather than working around it.
//
// It knows nothing of what it carries: W is the consumer's, and TLAST is the
// only framing knowledge. No fields, no beat counts.
//
// Flattened per-output buses: m_tvalid[N], m_tready[N], m_tdata[N*W],
// m_tlast[N] (data and tlast are broadcast; only the pointed output's valid
// is raised).

module axis_cyclic_demux #(parameter W = 8, parameter N = 2) (
      input  wire           clk,
      input  wire           rst,
      input  wire           s_tvalid,
      output wire           s_tready,
      input  wire [W-1:0]   s_tdata,
      input  wire           s_tlast,
      output wire [N-1:0]   m_tvalid,
      input  wire [N-1:0]   m_tready,
      output wire [N*W-1:0] m_tdata,
      output wire [N-1:0]   m_tlast);

   localparam LOG2N = (N <= 1) ? 1 : $clog2(N);
   localparam [31:0] LAST32 = N - 1;
   localparam [LOG2N-1:0] LAST = LAST32[LOG2N-1:0];

   reg [LOG2N-1:0] sel;

   assign s_tready = m_tready[sel];

   genvar g;
   generate for (g = 0; g < N; g = g + 1) begin: outp
      assign m_tvalid[g]       = s_tvalid & (sel == g);
      assign m_tdata[g*W +: W] = s_tdata;             // broadcast; only sel is valid
      assign m_tlast[g]        = s_tlast;
   end endgenerate

   always @(posedge clk) begin
      if (rst)
         sel <= {LOG2N{1'b0}};
      else if (s_tvalid & s_tready & s_tlast)         // frame done: advance
         sel <= (sel == LAST) ? {LOG2N{1'b0}} : sel + 1'b1;
   end

endmodule

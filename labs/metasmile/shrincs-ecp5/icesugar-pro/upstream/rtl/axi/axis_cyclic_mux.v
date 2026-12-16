// axis_cyclic_mux.v -- N streams collected into one, a frame at a time, in
// strict turn. Brought in as source from the Blitz card's project (its
// rtl/axis/, 2026-12-07). Project code here: changes are made in this copy (its reset is
// this design's: `rst`, high, taken on the clock).
//
// One pointer selects the input; the pointed input's frame goes through
// whole; the pointer moves on with the frame's last beat (TLAST). The mirror
// of axis_cyclic_demux: frames dealt by the demux are collected in the same
// order when every consumer answers each frame it was dealt with one frame.
//
// What it does when an input never produces: the whole merge stalls. A
// producer that owes a frame and does not give it is a broken invariant, and
// the design fails loudly rather than working around it.
//
// No valid depends on a ready: m_tvalid = s_tvalid[sel];
// s_tready[g] = (sel == g) & m_tready.
//
// It knows nothing of what it carries: W is the consumer's, and TLAST is the
// only framing knowledge.
//
// Flattened per-input buses: s_tvalid[N], s_tready[N], s_tdata[N*W],
// s_tlast[N].

module axis_cyclic_mux #(parameter W = 8, parameter N = 2) (
      input  wire           clk,
      input  wire           rst,
      input  wire [N-1:0]   s_tvalid,
      output wire [N-1:0]   s_tready,
      input  wire [N*W-1:0] s_tdata,
      input  wire [N-1:0]   s_tlast,
      output wire           m_tvalid,
      input  wire           m_tready,
      output wire [W-1:0]   m_tdata,
      output wire           m_tlast);

   localparam LOG2N = (N <= 1) ? 1 : $clog2(N);
   localparam [31:0] LAST32 = N - 1;
   localparam [LOG2N-1:0] LAST = LAST32[LOG2N-1:0];

   reg [LOG2N-1:0] sel;

   assign m_tvalid = s_tvalid[sel];
   assign m_tdata  = s_tdata[sel*W +: W];
   assign m_tlast  = s_tlast[sel];

   genvar g;
   generate for (g = 0; g < N; g = g + 1) begin: inp
      assign s_tready[g] = (sel == g) & m_tready;
   end endgenerate

   always @(posedge clk) begin
      if (rst)
         sel <= {LOG2N{1'b0}};
      else if (m_tvalid & m_tready & m_tlast)         // frame done: advance
         sel <= (sel == LAST) ? {LOG2N{1'b0}} : sel + 1'b1;
   end

endmodule

// axis_frame_mux.v -- N streams into one, a frame at a time, whichever has
// one to give. Brought in as source from the Blitz card's project (its
// rtl/axis/, 2026-12-07). Project code here: changes are made in this copy (its reset is
// this design's: `rst`, high, taken on the clock).
//
// The channel is granted to an input that has a frame, in a clock of its
// own, and held until that input's last beat (TLAST) has gone: the choice
// is made only between frames, beats of different frames never
// interleave, and an input that raises its valid in the middle of
// another's frame cannot take the channel. The pointer moves past the
// input served when its frame is done, so one busy input cannot starve
// the others (one frame per input per round).
//
// (Changed here: Blitz's takes the grant at the first beat, in the same
// clock, and then an input's ready depends on every other input's valid.
// With sources whose valid itself waits on something, that was the
// longest path in this design. The grant now costs a clock a frame, and
// ready depends on registers only.)
//
// Unlike axis_cyclic_mux this does not wait for an input that has nothing:
// it is for sources that speak when they have something to say, not for
// collecting what was dealt in turn.
//
// Flattened per-input buses: s_tvalid[N], s_tlast[N], s_tready[N], s_tdata[N*W].

module axis_frame_mux #(parameter W = 8, parameter N = 2) (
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
   reg [LOG2N-1:0] rr;
   reg             held;
   reg [LOG2N-1:0] grant;

   localparam [31:0] N32 = N;
   localparam [LOG2N:0] COUNT = N32[LOG2N:0];
   integer i;
   reg [LOG2N:0]   k;            // rotate scratch, one bit wider than an index
   reg [LOG2N-1:0] sel, idx;
   reg found;
   always @* begin
      sel = rr; found = 1'b0;
      for (i = 0; i < N; i = i + 1) begin
         k = {1'b0, rr} + i[LOG2N:0];
         if (k >= COUNT) k = k - COUNT;
         idx = k[LOG2N-1:0];
         if (!found && s_tvalid[idx]) begin sel = idx; found = 1'b1; end
      end
   end
   assign m_tvalid = held & s_tvalid[grant];
   assign m_tdata  = s_tdata[grant*W +: W];
   assign m_tlast  = s_tlast[grant];
   wire xfer = m_tvalid & m_tready;

   genvar g;
   generate for (g = 0; g < N; g = g + 1) begin: inp
      assign s_tready[g] = held & m_tready & (grant == g);
   end endgenerate

   always @(posedge clk) begin
      if (rst) begin
         rr <= 0; held <= 1'b0; grant <= 0;
      end else if (!held) begin
         if (found) begin
            held  <= 1'b1;
            grant <= sel;
         end
      end else if (xfer & m_tlast) begin
         held <= 1'b0;
         rr   <= (grant == LAST) ? {LOG2N{1'b0}} : grant + 1'b1;
      end
   end

endmodule

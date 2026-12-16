// axis_skid.v -- a register on a stream: valid and data are registered,
// and so is the ready going back, so that it can be put anywhere along a
// path that is too long for one clock, without changing what the stream
// means. Brought in as source from the Blitz card's project (its
// rtl/axis/, 2026-12-07). Project code here: changes are made in this copy
// (its reset is this design's: `rst`, high, taken on the clock).
//
// Full rate: a beat a clock when the far side keeps up. A second register
// takes the beat that is already on its way when the far side stops.

module axis_skid #(parameter W = 2) (
      input  wire         clk,
      input  wire         rst,

      input  wire         s_tvalid,
      output wire         s_tready,
      input  wire [W-1:0] s_tdata,

      output wire         m_tvalid,
      input  wire         m_tready,
      output wire [W-1:0] m_tdata);

   reg [W-1:0] dq, dskid;
   reg vq, vskid;

   assign s_tready = ~vskid & ~rst;
   assign m_tvalid = vq;
   assign m_tdata  = dq;

   always @(posedge clk) begin
      if (rst) begin
         vq <= 1'b0; vskid <= 1'b0;
      end else begin
         if (m_tready | ~vq) begin
            vq    <= vskid | (s_tvalid & s_tready);
            dq    <= vskid ? dskid : s_tdata;
            vskid <= 1'b0;
         end else if (s_tvalid & s_tready) begin
            vskid <= 1'b1;
            dskid <= s_tdata;
         end
      end
   end

endmodule

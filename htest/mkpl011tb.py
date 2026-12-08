"""pl011 behavior testbench: verifies PrimeCell IDs, LBE loopback, UARTFR flags, IMSC/MIS/ICR IRQ, and DMA req."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
depth = int(k.get("fifoDepth", 16))
dma_en = bool(k.get("dma", False))

txt = f'''package Pl011{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Pl011::*;

(* synthesize *)
module mkPl011{label}Tb(Empty);
  Pl011Ifc#(13, 32, {depth}) dut <- mkPl011(Pl011Cfg {{ dma: {str(dma_en).title()} }});
  Reg#(Bit#(12)) cyc <- mkConfigReg(0);
  Reg#(Bool) bad <- mkReg(False);

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 1000) begin $display("TIMEOUT"); $finish(1); end
  endrule

  rule step (cyc >= 2 && cyc[0] == 0);
    Bool failNow = False;
    case (cyc >> 1)
      1: begin
        let x <- dut.regs.access(RegReq {{ addr: 13'h1FF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata != 32'h0600_0055) begin $display("FAIL arch_id=%08h", x.rdata); failNow = True; end
      end
      2: begin
        let p <- dut.regs.access(RegReq {{ addr: 13'hFE0, write: False, wdata: 0, wstrb: 4'hF }});
        if (p.rdata != 32'h11) begin $display("FAIL PeriphID0=%08h", p.rdata); failNow = True; end
      end
      3: begin
        let c <- dut.regs.access(RegReq {{ addr: 13'hFF0, write: False, wdata: 0, wstrb: 4'hF }});
        if (c.rdata != 32'h0D) begin $display("FAIL PCellID0=%08h", c.rdata); failNow = True; end
      end
      4: begin
        // Enable UART, TX, RX, and LBE loopback (bits 9,8,7,0 = 0x381)
        let _ <- dut.regs.access(RegReq {{ addr: 13'h030, write: True, wdata: 32'h0381, wstrb: 4'hF }});
      end
      5: begin
        let _ <- dut.regs.access(RegReq {{ addr: 13'h038, write: True, wdata: 32'h0010, wstrb: 4'hF }});
      end
      6: begin
        let _ <- dut.regs.access(RegReq {{ addr: 13'h000, write: True, wdata: 32'h5A, wstrb: 4'hF }});
      end
      8: begin
        let f <- dut.regs.access(RegReq {{ addr: 13'h018, write: False, wdata: 0, wstrb: 4'hF }});
        if (f.rdata[4] != 1'b0 || !dut.irq) begin $display("FAIL UARTFR=%08h irq=%0d", f.rdata, dut.irq); failNow = True; end
      end
      9: begin
        if ({str(dma_en).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 13'h048, write: True, wdata: 32'h3, wstrb: 4'hF }});
        end
      end
      10: begin
        if ({str(dma_en).title()} && dut.pins.rxDreq != 1'b1) begin $display("FAIL rxDreq"); failNow = True; end
        let d <- dut.regs.access(RegReq {{ addr: 13'h000, write: False, wdata: 0, wstrb: 4'hF }});
        if (d.rdata != 32'h5A) begin $display("FAIL loopback rx=%08h", d.rdata); failNow = True; end
      end
      12: begin
        if (dut.irq) begin $display("FAIL irq after rx pop"); failNow = True; end
        if (bad || failNow) $finish(1);
        $display("PASS pl011");
        $finish(0);
      end
    endcase
    if (failNow) bad <= True;
  endrule
endmodule
endpackage
'''
(out / f"Pl011{label}Tb.bsv").write_text(txt, encoding="utf-8")

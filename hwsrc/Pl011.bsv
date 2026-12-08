package Pl011;

import Vector::*;
import ConfigReg::*;
import RegIf::*;
import Pl011Regs::*;

typedef struct {
  Bool dma;
} Pl011Cfg;

interface Pl011Pins;
  (* always_ready, result = "tx" *) method Bit#(1) tx;
  (* always_ready, always_enabled, prefix = "" *)
  method Action rx((* port = "rx" *) Bit#(1) v);
  (* always_ready, result = "dma_tx_req" *) method Bit#(1) txDreq;
  (* always_ready, result = "dma_rx_req" *) method Bit#(1) rxDreq;
endinterface

interface Pl011Ifc#(numeric type aw, numeric type dw, numeric type fifoDepth);
  interface RegIf#(aw, dw) regs;
  interface Pl011Pins pins;
  (* always_ready *) method Bool irq;
endinterface

typedef TLog#(fifoDepth) PtrW#(numeric type fifoDepth);
typedef TAdd#(TLog#(fifoDepth), 1) CntW#(numeric type fifoDepth);

module mkPl011#(Pl011Cfg cfg)(Pl011Ifc#(aw, dw, fifoDepth))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 13, aw),
              Add#(_w0, 3, dw), Add#(_w1, 4, dw), Add#(_w2, 6, dw),
              Add#(_w3, 8, dw), Add#(_w4, 11, dw), Add#(_w5, 16, dw), Add#(_w6, 32, dw));

  Pl011RegsIfc#(aw, dw) r <- mkPl011Regs(Pl011RegsCfg { dma: cfg.dma });

  Integer depth = valueOf(fifoDepth);

  Vector#(fifoDepth, Reg#(Bit#(8))) rxMem <- replicateM(mkConfigReg(0));
  Reg#(Bit#(PtrW#(fifoDepth))) rxHd <- mkConfigReg(0);
  Reg#(Bit#(PtrW#(fifoDepth))) rxTl <- mkConfigReg(0);
  Reg#(Bit#(CntW#(fifoDepth))) rxCnt <- mkConfigReg(0);

  Vector#(fifoDepth, Reg#(Bit#(8))) txMem <- replicateM(mkConfigReg(0));
  Reg#(Bit#(PtrW#(fifoDepth))) txHd <- mkConfigReg(0);
  Reg#(Bit#(PtrW#(fifoDepth))) txTl <- mkConfigReg(0);
  Reg#(Bit#(CntW#(fifoDepth))) txCnt <- mkConfigReg(0);

  Wire#(Bit#(1)) rxIn <- mkDWire(1);
  Reg#(Bit#(1))  rxPrev <- mkConfigReg(1);
  Reg#(Bit#(4))  rxSt   <- mkConfigReg(0);
  Reg#(Bit#(16)) rxDiv  <- mkConfigReg(0);
  Reg#(Bit#(8))  rxSh   <- mkConfigReg(0);

  Reg#(Bit#(4))  txSt   <- mkConfigReg(0);
  Reg#(Bit#(16)) txDiv  <- mkConfigReg(0);
  Reg#(Bit#(10)) txSh   <- mkConfigReg(10'h3FF);
  Reg#(Bit#(11)) risR   <- mkConfigReg(11'h020);

  Reg#(Bool)     popRxP[2]   <- mkCReg(2, False);
  Reg#(Bool)     pushTxP[2]  <- mkCReg(2, False);
  Reg#(Bit#(8))  pushValR[2] <- mkCReg(2, 0);

  Bit#(16) divLoad = (r.uartibrd == 0) ? 16'd1 : r.uartibrd;
  Bool uartEn = (r.uartcr[0] == 1'b1);
  Bool lbe    = (r.uartcr[7] == 1'b1);
  Bool txEn   = (r.uartcr[8] == 1'b1);
  Bool rxEn   = (r.uartcr[9] == 1'b1);

  Bool txEmpty = (txCnt == 0);
  Bool txFull  = (txCnt == fromInteger(depth));
  Bool rxEmpty = (rxCnt == 0);
  Bool rxFull  = (rxCnt == fromInteger(depth));
  Bit#(8) rxHeadVal = rxEmpty ? 8'h00 : rxMem[rxHd];

  Bit#(11) risLive = { risR[10:6], pack(txEmpty), pack(!rxEmpty), risR[3:0] };
  Bit#(11) misVal = risLive & r.uartimsc;
  Bit#(32) frVal = { 24'b0, pack(txEmpty), pack(rxFull), pack(txFull), pack(rxEmpty), pack(txSt != 0), 3'b0 };

  (* no_implicit_conditions, fire_when_enabled *)
  rule drive_regs;
    Bit#(16) fd16 = fromInteger(depth);
    Bit#(32) aux = zeroExtend(r.uartrsr) ^ zeroExtend(r.uartilpr) ^ zeroExtend(r.uartfbrd)
                 ^ zeroExtend(r.uartlcr_h) ^ zeroExtend(r.uartifls)
                 ^ zeroExtend(r.uartdr);
    r.arch_id_in(32'h0600_0055 | (aux & 0));
    r.cap_in({ 15'b0, pack(cfg.dma), fd16 });
    r.version_in(32'h0001_0000);
    r.uartfr_in(frVal);
    r.uartris_in({ 21'b0, risLive });
    r.uartmis_in({ 21'b0, misVal });
    r.pid0_in(32'h0000_0011);
    r.pid1_in(32'h0000_0010);
    r.pid2_in(32'h0000_0014);
    r.pid3_in(32'h0000_0000);
    r.cid0_in(32'h0000_000D);
    r.cid1_in(32'h0000_00F0);
    r.cid2_in(32'h0000_0005);
    r.cid3_in(32'h0000_00B1);
  endrule

  rule step_rx_tx;
    Bool doPushRx = False;
    Bit#(8) rxByte = 0;
    Bool swTx = pushTxP[0] && uartEn && txEn;
    Bit#(8) swTxD = pushValR[0];
    Bool popRx = popRxP[0];
    pushTxP[0] <= False;
    popRxP[0]  <= False;

    Bool txDeq = False;
    if (lbe && swTx && rxEn) begin
      doPushRx = True;
      rxByte   = swTxD;
    end else begin
      Bit#(PtrW#(fifoDepth)) nxTxTl = txTl;
      Bit#(CntW#(fifoDepth)) nxTxCnt = txCnt;
      if (swTx && !txFull) begin
        txMem[txTl] <= swTxD;
        nxTxTl  = txTl + 1;
        nxTxCnt = nxTxCnt + 1;
      end
      if (txSt == 0) begin
        if (uartEn && txEn && nxTxCnt != 0) begin
          txSh  <= { 1'b1, txMem[txHd], 1'b0 };
          txSt  <= 10;
          txDiv <= divLoad - 1;
          txHd  <= txHd + 1;
          txDeq = True;
        end
      end else begin
        if (txDiv == 0) begin
          txSh <= { 1'b1, txSh[9:1] };
          txSt <= txSt - 1;
          txDiv <= divLoad - 1;
        end else begin
          txDiv <= txDiv - 1;
        end
      end
      if (txDeq) nxTxCnt = nxTxCnt - 1;
      txTl  <= nxTxTl;
      txCnt <= nxTxCnt;
    end

    rxPrev <= rxIn;
    if (!lbe && uartEn && rxEn && !doPushRx) begin
      if (rxSt == 0) begin
        if (rxPrev == 1'b1 && rxIn == 1'b0) begin
          rxSt  <= 1;
          rxDiv <= divLoad >> 1;
        end
      end else begin
        if (rxDiv == 0) begin
          if (rxSt < 9) begin
            rxSh  <= { rxIn, rxSh[7:1] };
            rxSt  <= rxSt + 1;
            rxDiv <= divLoad - 1;
          end else begin
            doPushRx = True;
            rxByte   = rxSh;
            rxSt     <= 0;
          end
        end else begin
          rxDiv <= rxDiv - 1;
        end
      end
    end

    Bit#(PtrW#(fifoDepth)) nxHd = rxHd;
    Bit#(PtrW#(fifoDepth)) nxTl = rxTl;
    Bit#(CntW#(fifoDepth)) nxCnt = rxCnt;
    if (popRx && nxCnt != 0) begin
      nxHd  = rxHd + 1;
      nxCnt = nxCnt - 1;
    end
    if (doPushRx && nxCnt < fromInteger(depth)) begin
      rxMem[rxTl] <= rxByte;
      nxTl  = rxTl + 1;
      nxCnt = nxCnt + 1;
    end
    rxHd  <= nxHd;
    rxTl  <= nxTl;
    rxCnt <= nxCnt;
  endrule

  interface RegIf regs;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) req);
      Bit#(13) a = truncate(req.addr);
      if (a == 13'h000) begin
        if (!req.write) begin
          popRxP[1] <= True;
          return RegRsp { rdata: zeroExtend(rxHeadVal), err: False };
        end else begin
          pushTxP[1]  <= True;
          pushValR[1] <= truncate(req.wdata);
          if (lbe) begin
            return RegRsp { rdata: 0, err: False };
          end else begin
            let rsp <- r.regs.access(req);
            return rsp;
          end
        end
      end else begin
        if (req.write && a == 13'h044) risR <= risR & ~req.wdata[10:0];
        else if (req.write && a == 13'h004) risR <= risR & ~11'h780;
        let rsp <- r.regs.access(req);
        return rsp;
      end
    endmethod
  endinterface

  interface Pl011Pins pins;
    method Bit#(1) tx = lbe ? 1'b1 : txSh[0];
    method Action rx(Bit#(1) v); rxIn <= v; endmethod
    method Bit#(1) txDreq = (cfg.dma && r.uartdmacr[1] == 1'b1 && txEmpty) ? 1'b1 : 1'b0;
    method Bit#(1) rxDreq = (cfg.dma && r.uartdmacr[0] == 1'b1 && !rxEmpty) ? 1'b1 : 1'b0;
  endinterface

  method Bool irq = (misVal != 0);
endmodule

endpackage

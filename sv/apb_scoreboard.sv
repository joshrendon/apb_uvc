`ifndef APB_SCOREBOARD_SV
`define APB_SCOREBOARD_SV

//-----------------------------------------------------------------------------
// Title: apb_scoreboard
//
// Canonical scoreboard for the ARM APB UVC.
//
// Address-space classification:
//   1. Configuration/CSR register space   -> checked against UVM RAL mirror
//   2. Memory-mapped slave address space   -> checked against per-slave predictors
//   3. Unmapped address space             -> flagged as error
//
// Configuration register boundaries are derived dynamically from the
// register block's default_map so the scoreboard adapts automatically when
// the register map changes — no hardcoded addresses.
//
// Dependency: The environment must wire up a apb_reg_predictor to keep the
// RAL mirror in sync for write transactions. This scoreboard checks *reads*
// against the mirror; write correctness is verified implicitly because a
// subsequent read to the same address will fail if the predictor was wrong.
//-----------------------------------------------------------------------------

class apb_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(apb_scoreboard);

    //-------------------------------------------------------------------------
    // Ports
    //-------------------------------------------------------------------------
    uvm_analysis_imp #(apb_item, apb_scoreboard) ap_in;

    //-------------------------------------------------------------------------
    // Components
    //-------------------------------------------------------------------------
    apb_predictor predictors[];     // One per slave, models memory behaviour
    apb_config      cfg;            // Shared configuration (addr_map, storage)
    apb_reg_block   reg_block;      // UVM RAL register block for CSR space

    //-------------------------------------------------------------------------
    // UVM Macros
    //-------------------------------------------------------------------------
    function new(string name = "apb_scoreboard", uvm_component parent);
        super.new(name, parent);
    endfunction : new

    //-------------------------------------------------------------------------
    // Build phase
    //-------------------------------------------------------------------------
    function void build_phase(uvm_phase phase);
        super.build_phase(phase);

        ap_in = new("ap_in", this);

        // Retrieve the shared configuration object
        if (!uvm_config_db#(apb_config)::get(this, "", "cfg", cfg)) begin
            `uvm_fatal("NOCFG", "APB configuration object not found for scoreboard")
        end

        // Retrieve the register block (set by the env)
        if (!uvm_config_db#(apb_reg_block)::get(this, "", "reg_block", reg_block)) begin
            `uvm_fatal("NOREG", "APB register block not found for scoreboard")
        end

        // Create one memory predictor per slave
        predictors = new[cfg.slave_configs.size()];
        for (int i = 0; i < cfg.slave_configs.size(); i++) begin
            predictors[i] = apb_predictor::type_id::create(
                $sformatf("predictor[%0d]", i), this
            );
        end
    endfunction : build_phase

    //-------------------------------------------------------------------------
    // write — called every time the bus monitor emits a completed transaction
    //-------------------------------------------------------------------------
    virtual function void write(apb_item trans);
        int slave_idx;

        // -- Sanity: reject address 0 (likely a DUT / sequence bug) ----------
        if (trans.paddr == 32'h0) begin
            `uvm_error("APB_SCB_ZERO_ADDR",
                $sformatf("Access to address 0x0 detected (likely a DUT or sequence bug)\n%s",
                          trans.sprint()))
        end

        // =====================================================================
        // 1. Configuration Register Space — checked via UVM RAL
        //    ===================================================================
        //    CSR registers live at reg_block.default_map base address.
        //    Boundaries are derived dynamically from the register block so the
        //    scoreboard adapts when the RAL model changes.
        // =====================================================================
        if (is_csr_address(trans.paddr)) begin
            // Returns 1 if the transaction was handled as CSR; if 0, the
            // address fell inside the CSR range but didn't map to any register
            // (e.g. unsigned wraparound), so fall through to memory prediction.
            if (check_csr_access(trans))
                return;
        end

        // =====================================================================
        // 2. Memory-Mapped Space — checked via per-slave predictors
        // =====================================================================
        slave_idx = cfg.addr_map.decode(trans.paddr);

        if (slave_idx == -1) begin
            `uvm_error("APB_SCB_UNMAPPED",
                $sformatf("Access to unmapped address 0x%0h — not in any slave range\n%s",
                          trans.paddr, trans.sprint()))
            return;
        end

        if (slave_idx < 0 || slave_idx >= predictors.size()) begin
            `uvm_error("APB_SCB_BAD_SLAVE",
                $sformatf("addr_map.decode() returned slave_idx=%0d, but predictors.size()=%0d\n%s",
                          slave_idx, predictors.size(), trans.sprint()))
            return;
        end

        check_memory_access(trans, slave_idx);
    endfunction : write

    //-------------------------------------------------------------------------
    // Helpers
    //-------------------------------------------------------------------------

    // Returns 1 if paddr falls inside the CSR register block's address range.
    // Uses uvm_reg_addr_t (64-bit) for the comparison to avoid truncation
    // issues on tools where get_base_addr() / get_size() are wider than
    // apb_addr_t.
    virtual function bit is_csr_address(apb_addr_t paddr);
        uvm_reg_addr_t base;
        uvm_reg_addr_t size;
        uvm_reg_addr_t addr;

        if (reg_block == null || reg_block.default_map == null)
            return 0;

        base = reg_block.default_map.get_base_addr();
        size = reg_block.default_map.get_size();

        // Promote to full width before comparison
        addr = uvm_reg_addr_t'(paddr);
        is_csr_address = (addr >= base && addr < (base + size));
    endfunction : is_csr_address

    // Checks a transaction that targets the CSR register space.
    // Returns 1 if the transaction was handled as CSR, 0 if it should
    // fall through to memory prediction.
    virtual function bit check_csr_access(apb_item trans);
        uvm_reg_addr_t base;
        uvm_reg_addr_t size;
        uvm_reg_addr_t offset;
        uvm_reg    rg;

        `uvm_info("APB_SCB_RAL",
            $sformatf("CSR access detected — using RAL mirror: %s", trans.convert2string()), UVM_LOW)

        base   = reg_block.default_map.get_base_addr();
        size   = reg_block.default_map.get_size();
        offset = uvm_reg_addr_t'(trans.paddr) - base;

        `uvm_info("APB_SCB_RAL",
            $sformatf("CSR base: 0x%0h size: %0d offset: 0x%0h", base, size, offset), UVM_LOW)

        // Guard: offset must be within the map's span.
        // An out-of-range offset (e.g. from unsigned wraparound) returns 0
        // so the caller falls through to memory prediction.
        if (offset >= size) begin
            `uvm_info("APB_SCB_RAL",
                $sformatf("CSR range check: paddr=0x%0h, base=0x%0h, offset=0x%0h, size=0x%0h — ",
                          "offset out of range, treating as memory access",
                          trans.paddr, base, offset, size), UVM_MEDIUM)
            return 0;
        end

        rg = reg_block.default_map.get_reg_by_offset(trans.paddr);

        if (rg == null) begin
            `uvm_error("APB_SCB_CSR_NOREG",
                $sformatf("Address 0x%0h (offset 0x%0h from CSR base 0x%0h) does not map to any register",
                          trans.paddr, offset, base))
            return 1;
        end

        if (trans.pwrite == APB_WRITE) begin
            // Write: The apb_reg_predictor (connected in apb_env) updates the
            // RAL mirror asynchronously.  We don't double-check here — a
            // subsequent read to the same address validates correctness.
            `uvm_info("APB_SCB_RAL",
                $sformatf("CSR write to %s @ 0x%0h — RAL predictor handles mirror update",
                          rg.get_name(), trans.paddr), UVM_HIGH)
        end else begin
            // Read: Compare bus data against the RAL mirror
            check_csr_read(trans, rg);
        end
        return 1;
    endfunction : check_csr_access

    // Compares a CSR read transaction against the register model's mirror
    virtual function void check_csr_read(apb_item trans, uvm_reg rg);
        uvm_reg_data_t mirrored;

        mirrored = rg.get_mirrored_value();

        `uvm_info("APB_SCB_RAL",
            $sformatf("CSR read — %s: bus=0x%0h, mirror=0x%0h",
                      rg.get_name(), trans.pdata, mirrored),
            UVM_MEDIUM)

        if (mirrored != trans.pdata) begin
            `uvm_error("APB_SCB_REG_MISMATCH",
                $sformatf({"Register %s @ 0x%0h: bus read returned 0x%0h, ",
                          "but RAL mirror has 0x%0h (reset=0x%0h)"},
                          rg.get_name(), trans.paddr,
                          trans.pdata, mirrored, rg.get_reset()))
        end
    endfunction : check_csr_read

    // Checks a memory-mapped transaction against the per-slave predictor
    virtual function void check_memory_access(apb_item trans, int slave_idx);
        apb_item expected;

        `uvm_info("APB_SCB_MEM",
            $sformatf("Memory-mapped access — slave %0d: %s",
                      slave_idx, trans.convert2string()),
            UVM_MEDIUM)

        // The predictor models the slave's memory and returns the expected
        // item.  For writes it stores strobe-masked data; for reads it
        // returns the last written value.
        expected = predictors[slave_idx].predict(trans);

        `uvm_info("APB_SCB_MEM",
            $sformatf("Predictor result — expected=%s", expected.convert2string()),
            UVM_HIGH)

        if (!expected.do_compare(trans)) begin
            `uvm_error("APB_SCB_DATA_MISMATCH",
                $sformatf("Memory mismatch on slave %0d:\n  EXPECTED: %s\n  GOT:      %s",
                          slave_idx, expected.sprint(), trans.sprint()))
        end
    endfunction : check_memory_access

endclass : apb_scoreboard

`endif // APB_SCOREBOARD_SV

class apb_sequence extends uvm_sequence#(apb_item);
    `uvm_object_utils(apb_sequence)
    apb_item apb_seq_itm;
  
    function new(string name = "apb_sequence");
      super.new(name);
    endfunction : new

    task body;
      repeat(5)
        begin
	    apb_seq_itm = apb_item::type_id::create("apb_seq_itm");
        assert(apb_seq_itm.randomize());
	    start_item(apb_seq_itm);
	    finish_item(apb_seq_itm);
	   end 
    endtask : body

endclass : apb_sequence

class apb_slave_responder_seq extends uvm_sequence #(apb_item);
    `uvm_object_utils(apb_slave_responder_seq)
    `uvm_declare_p_sequencer(apb_slave_sequencer)

    apb_item req;

    function new(string name="apb_slave_responder_seq");
        super.new(name);
    endfunction

    task body();
        apb_item bus_req;
        apb_reg_block reg_block;
        uvm_reg_addr_t csr_base;
        uvm_reg_addr_t csr_size;
        int wait_cycles;

        // Fetch reg_block handle from config_db.
        // The env sets it with "*" scope during build_phase, so p_sequencer
        // (as a child of the env) can retrieve it.  If not available, fall
        // back to storage-only mode for backward compatibility.
        if ( p_sequencer.reg_block == null) begin
            `uvm_info("APB_SLV_RESP", "No reg_block found", UVM_LOW)
        end else begin
            csr_base = p_sequencer.reg_block.default_map.get_base_addr();
            csr_size = p_sequencer.reg_block.default_map.get_size();
            `uvm_info("APB_SLV_RESP", $sformatf("reg_block found — CSR base=0x%0h, size=0x%0h",
                      csr_base, csr_size), UVM_LOW)
        end
        `uvm_info("APB_SLV_RESP_SEQ", "Starting slave responder seq", UVM_LOW)

        forever begin
            uvm_reg rg;
            `uvm_info("HANG_DEBUG", "Looping...", UVM_NONE)
            p_sequencer.request_fifo.get(bus_req);
            $cast(req, bus_req.clone());
            `uvm_info("APB_SLV_RESP_SEQ", $sformatf("req:\n%s", req.sprint()), UVM_LOW)

            wait_cycles = $urandom_range(0, 3);
            req.wait_cycles = wait_cycles;

            start_item(req);

            if (req.pwrite == APB_READ) begin
                // Check if this address falls inside CSR register space
                if (p_sequencer.reg_block != null &&
                    req.paddr >= csr_base &&
                    req.paddr <  csr_base + csr_size) begin

                    `uvm_info("APB_SLV_RESP", $sformatf("reg_block != null, paddr: 0x%0h csr_base: 0x%0h", req.paddr, csr_base), UVM_LOW)
                    rg = p_sequencer.reg_block.default_map.get_reg_by_offset(req.paddr);
                    if (rg != null) begin
                        req.pdata = rg.get_mirrored_value();
                        `uvm_info("APB_SLV_RESP",
                            $sformatf("CSR READ: %s @ 0x%0h pdata: 0x%0h (mirror)",
                                      rg.get_name(), req.paddr, req.pdata), UVM_LOW)
                    end else begin
                        req.pdata = p_sequencer.s_cfg.storage.read(req.paddr);
                       `uvm_info("APB_SLV_RESP_SEQ", $sformatf("REG NULL READ REQ: Addr=0x%0h, Data=0x%0h", req.paddr, req.pdata), UVM_LOW)
                    end
                end else begin
                    req.pdata = p_sequencer.s_cfg.storage.read(req.paddr);
                    `uvm_info("APB_SLV_RESP_SEQ", $sformatf("MEM READ REQ: Addr=0x%0h, Data=0x%0h", req.paddr, req.pdata), UVM_LOW)
                end
            end

            finish_item(req);
        end
    endtask
endclass

class apb_interleaved_test_seq extends uvm_sequence#(apb_item);
    `uvm_object_utils(apb_interleaved_test_seq)

    // Define address ranges for your slaves (adjust to match your cfg)
    bit [31:0] s0_addr = 32'h4001_0000; 
    bit [31:0] s1_addr = 32'h4002_0000;

    function new(string name="apb_interleaved_test_seq");
        super.new(name);
    endfunction

    virtual task body();
        apb_item req;
        apb_item req2;
        
        `uvm_info(get_type_name(), "Starting Interleaved Write/Read Test", UVM_LOW)

        for(int i=1; i<5; i++) begin
            // 1. WRITE to Slave 0
            req = apb_item::type_id::create("req");
            assert(req.randomize() with { paddr == s0_addr + (i*4); psel == 2'b01; pwrite == 1'b1; });
            start_item(req);
            finish_item(req);

            // 2. READ from Slave 1 (Back-to-Back)
            req2 = apb_item::type_id::create("req2");
            assert(req2.randomize() with { paddr == s1_addr + (i*4); psel == 2'b10; pwrite == 1'b0; });
            start_item(req2);
            finish_item(req2);
        end
    endtask
endclass

class apb_interleaved_read_test_seq extends uvm_sequence#(apb_item);
    `uvm_object_utils(apb_interleaved_read_test_seq)

    // Define address ranges for your slaves (adjust to match your cfg)
    bit [31:0] s0_addr = 32'h4001_0000; 
    bit [31:0] s1_addr = 32'h4002_0000;

    function new(string name="apb_interleaved_read_test_seq");
        super.new(name);
    endfunction

    virtual task body();
        apb_item req;
        apb_item req2;
        
        `uvm_info(get_type_name(), "Starting Interleaved Read Test", UVM_LOW)

        for(int i=1; i<5; i++) begin
            // 1. WRITE to Slave 0
            req = apb_item::type_id::create("req");
            assert(req.randomize() with { paddr == s0_addr + (i*4); psel == 2'b01; pwrite == 1'b0; });
            start_item(req);
            finish_item(req);

            // 2. READ from Slave 1 (Back-to-Back)
            req2 = apb_item::type_id::create("req2");
            assert(req2.randomize() with { paddr == s1_addr + (i*4); psel == 2'b10; pwrite == 1'b0; });
            start_item(req2);
            finish_item(req2);
        end
    endtask
endclass

class apb_wr_test_seq extends uvm_sequence#(apb_item);
    `uvm_object_utils(apb_wr_test_seq)

    // Define address ranges for your slaves (adjust to match your cfg)
    bit [31:0] s0_addr = 32'h4001_0000; 
    bit [31:0] s1_addr = 32'h4002_0000;

    function new(string name="apb_wr_test_seq");
        super.new(name);
    endfunction

    virtual task body();
        apb_item req;
        apb_item req2;
        
        `uvm_info(get_type_name(), "Starting WR Test", UVM_LOW)

        for(int i=0; i<5; i++) begin
            // 1. WRITE to Slave 0
            req = apb_item::type_id::create("req");
            assert(req.randomize() with { paddr == s0_addr + (i*4); psel == 2'b01; pwrite == APB_WRITE;});
            start_item(req);
            finish_item(req);
        end

        for(int i=0; i<5; i++) begin
            // 1. WRITE to Slave 1
            req2 = apb_item::type_id::create("req2");
            assert(req2.randomize() with { paddr == s1_addr + (i*4); psel == 2'b10; pwrite == APB_WRITE;});
            start_item(req2);
            finish_item(req2);
        end

        // Read after writing
        for(int i=0; i<5; i++) begin
            req = apb_item::type_id::create("req");
            assert(req.randomize() with { paddr == s0_addr + (i*4); psel == 2'b01; pwrite == APB_READ;});
            start_item(req);
            finish_item(req);

            req2 = apb_item::type_id::create("req2");
            assert(req2.randomize() with { paddr == s1_addr + (i*4); psel == 2'b10; pwrite == APB_READ;});
            start_item(req2);
            finish_item(req2);
        end

    endtask
endclass


class apb_reg_test_seq extends uvm_sequence#(apb_item);
    `uvm_object_utils(apb_reg_test_seq)

    // Define address ranges for your slaves (adjust to match your cfg)
    bit [31:0] s0_addr = 32'h4000_1000; // to 32'h4000_FFFF 

    function new(string name="apb_reg_test_seq");
        super.new(name);
    endfunction

    virtual task body();
        apb_item req;
        apb_item req2;
        
        `uvm_info(get_type_name(), "Starting reg Test", UVM_LOW)

        // Write to Registers starting at REG_BASE_ADDR + (4*i) of slave_S0
        // 'h00 r_leds
        // 'h04 r_rgb
        // 'h08 switches, buttons
        // 'h0C ID
        // 'h10 Scratch
        for(int i=0; i<5; i++) begin
            req = apb_item::type_id::create("req");
            assert(req.randomize() with { paddr == s0_addr + (i*4); psel == 2'b01; pwrite == APB_WRITE;});
            start_item(req);
            finish_item(req);
        end

        // Then read all registers
        for(int i=0; i<5; i++) begin
            req = apb_item::type_id::create("req");
            assert(req.randomize() with { paddr == s0_addr + (i*4); psel == 2'b01; pwrite == APB_READ;});
            start_item(req);
            finish_item(req);
        end
    endtask
endclass

class apb_ral_test_seq extends uvm_sequence#(apb_item);
    `uvm_object_utils(apb_ral_test_seq)

    apb_reg_block reg_block;

    function new(string name="apb_ral_test_seq");
        super.new(name);
    endfunction

    virtual task body();
        uvm_status_e status;
        uvm_reg_data_t data;
        if (!uvm_config_db#(apb_reg_block)::get(null, get_full_name(), "reg_block", reg_block)) begin
            `uvm_fatal("RAL_GET_ERR", "Could not get reg_model from config_db")
        end

        if (reg_block == null) begin
            `uvm_fatal("RAL_NULL", "The reg_block is null")
        end

        // 1. Verify Reset Value of ID Register
        reg_block.BOARD_ID.read(status, data);
        if (data != 32'hA735_0001)
            `uvm_error("RAL", "ID mismatch!")

        // 2. Test RW on LEDs
        reg_block.GPIO_LEDS.write(status, 4'hF);
        // On FPGA, you'd see LEDs toggle here. In SIM, check waveform.
        
        // 3. Mirror Check (Predictor check)
        // This performs a read and compares it against the 'desired' value in RAL
        reg_block.GPIO_LEDS.mirror(status, UVM_CHECK);
    endtask
endclass

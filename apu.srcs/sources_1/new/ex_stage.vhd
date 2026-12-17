library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use work.pipeline_pkg.all;
use work.config_pkg.all;
use work.core_pkg.all;
-- Uncomment the following library declaration if using
-- arithmetic functions with Signed or Unsigned values
use IEEE.NUMERIC_STD.ALL;

entity ex_stage is 
    port(
        id_ex_reg : in id_ex_t;
    rs1_fwd : in unsigned(XLEN-1 downto 0);
    rs2_fwd : in unsigned(XLEN-1 downto 0);
    --forwarded values are just rs1 and rs2, but taken from other stages if available
    --so substitute to id_ex_reg.rs1 and rs2
    old_csr_fwd : in unsigned(XLEN-1 downto 0); -- current csr value, forwarded by csr_fw_unit
    -- interrupt request from trap_unit (masked/allowed there)
    irq_req   : in std_logic;
    irq_cause : in std_logic_vector(4 downto 0);
    csr_illegal : in std_logic;   -- csr_regfile: id_ex_reg.csr_addr is not an implemented csr
    mem_size    : in positive;    -- log2 of imem/dmem words, a constant from core's generic
     --
    ex_mem_next : out ex_mem_t;
    taken : out std_logic;
    target : out unsigned(XLEN-1 downto 0);
    trap_detect : out std_logic   -- high when a trap/mret carrier is in ex: must bubble the two younger instructions
    );
end entity;
architecture Behavioral of ex_stage is
    --alu needs input and output muxes
    signal op_a, op_b   : unsigned(XLEN-1 downto 0);
    signal alu_result   : unsigned(XLEN-1 downto 0);
     signal ex_result : unsigned(XLEN-1 downto 0);
    --branch unit
    signal link_s : unsigned(XLEN-1 downto 0);
    signal misaligned_s : std_logic;
    --csr unit
    signal new_csr_s : unsigned(XLEN-1 downto 0);  -- csr_unit: what the instruction asks for
    signal csr_wdata_s : unsigned(XLEN-1 downto 0); -- csr_mask: what the csr will really hold
    signal csr_we_s  : std_logic;
    signal taken_s   : std_logic;                    -- branch unit's own taken, before trap gating
    signal target_s  : unsigned(XLEN-1 downto 0);
    --traps
    signal illegal_s  : std_logic;
    signal exc_s      : std_logic; -- synch exception raised
    signal take_irq   : std_logic;-- asynch interrupt accepted on this (valid) instruction
    signal trap_en_s  : std_logic;
    signal mret_en_s  : std_logic;
    signal cause_s    : std_logic_vector(4 downto 0);
    signal tval_s     : unsigned(XLEN-1 downto 0);
    signal csr_illegal_s : std_logic; -- csr not implemented, or write to a read-only one
    signal data_misal_s  : std_logic; -- load/store address not aligned to its size
    signal ld_misal_s    : std_logic;
    signal st_misal_s    : std_logic;
    signal if_fault_s    : std_logic; -- pc outside imem
    signal data_fault_s  : std_logic; -- load/store address outside the address map
    signal ld_fault_s    : std_logic;
    signal st_fault_s    : std_logic;
begin
    --operand muxes: all alu_src_a_t and b cases
    op_a <= id_ex_reg.cur_pc when id_ex_reg.ex.alu_src_a=SRC_A_PC
            else
            (others => '0')  when id_ex_reg.ex.alu_src_a=SRC_A_ZERO
            else
            rs1_fwd;
            
    op_b <= id_ex_reg.imm when  id_ex_reg.ex.alu_src_b = SRC_B_IMM else
            rs2_fwd;
            
     -- a csr instruction sends the OLD csr value to rd; wb_sel stays WB_ALU so
     -- the WB stage and fw_unit treat it like any alu result
     ex_result  <= old_csr_fwd when id_ex_reg.csr_en = '1' else
                   link_s      when id_ex_reg.wb.wb_sel = WB_PC4 else
                   alu_result;

    instance_alu : entity work.alu
    port map(
        op => id_ex_reg.ex.aluop,
        R => op_a, 
        S => op_b,
        F => alu_result
    );
    
    instance_branch_unit : entity  work.branch_unit
    port map(
        pc => id_ex_reg.cur_pc,
        branch_type => id_ex_reg.ex.branch_type,
        rs1_val => rs1_fwd,
        rs2_val => rs2_fwd,
        imm => id_ex_reg.imm,
         --
        taken => taken_s,
        target => target_s,
        link => link_s,
        misaligned => misaligned_s
    );
    
    instance_csr_unit : entity work.csr_unit
    port map(
        csr_en  => id_ex_reg.csr_en,
        funct3  => id_ex_reg.csr_op,
        old_csr => old_csr_fwd,
        rs1_val => rs1_fwd,
        rs1_idx => id_ex_reg.rs1_addr,  -- register index, or uimm for the immediate forms
        --
        new_csr => new_csr_s,
        csr_we  => csr_we_s
    );

    csr_wdata_s <= csr_mask(id_ex_reg.csr_addr, new_csr_s, old_csr_fwd);

    ---  traps
    -- every flag is gated by id_ex_reg.valid 
    --illegal_s <= id_ex_reg.illegal;   -- or illegal csr access?
    -- addr(11:10) = "11" is read-only space; csr_we_s is already 0 for csrrs/csrrc with x0
    csr_illegal_s <= id_ex_reg.csr_en and (csr_illegal or
                     (csr_we_s and id_ex_reg.csr_addr(11) and id_ex_reg.csr_addr(10)));
    illegal_s <= id_ex_reg.illegal or csr_illegal_s;

    -- half needs bit 0 clear, word needs bits 1:0 clear (alu_result is the address)
    data_misal_s <= '1' when (id_ex_reg.mem.mem_size(1 downto 0) = "01" and alu_result(0) = '1') or
                             (id_ex_reg.mem.mem_size(1 downto 0) = "10" and alu_result(1 downto 0) /= "00")
                    else '0';
    ld_misal_s <= id_ex_reg.mem.memread  and data_misal_s;
    st_misal_s <= id_ex_reg.mem.memwrite and data_misal_s;

    -- imem aliases outside its range, so the word fetched there is not real code
    if_fault_s   <= '0' when in_mem(std_logic_vector(id_ex_reg.cur_pc), mem_size) else '1';
    data_fault_s <= '0' when is_mapped(std_logic_vector(alu_result), mem_size) else '1';
    ld_fault_s   <= id_ex_reg.mem.memread  and data_fault_s;
    st_fault_s   <= id_ex_reg.mem.memwrite and data_fault_s;

    --exc_s     <= illegal_s or id_ex_reg.ecall or id_ex_reg.ebreak or misaligned_s;
    exc_s     <= illegal_s or id_ex_reg.ecall or id_ex_reg.ebreak or misaligned_s or
                 ld_misal_s or st_misal_s or if_fault_s or ld_fault_s or st_fault_s;

    -- never accept an interrupt on an mret: the trap would overwrite mepc before mret
    -- used it. The interrupt just waits one instruction (irq_req is a level).
    take_irq  <= irq_req and id_ex_reg.valid and not id_ex_reg.instr_is_mret;
    trap_en_s <= take_irq or (exc_s and id_ex_reg.valid);
    mret_en_s <= id_ex_reg.instr_is_mret and id_ex_reg.valid;  -- interrupt-on-mret case ignored on purpose

    trap_detect <= trap_en_s or mret_en_s;

    -- an interrupt wins over the instruction's own exception; among exceptions: illegal,

    --cause_s <= irq_cause when take_irq = '1' else
    --           "00010"   when illegal_s = '1' else
    --           "00000"   when misaligned_s = '1' else
    --           "00011"   when id_ex_reg.ebreak = '1' else -- breakpoint for debugging
    --           "01011"; -- ecall from M-mode
    -- priority as in the spec: fetch fault, then the instruction's own, then data misaligned, then data fault
    cause_s <= irq_cause when take_irq = '1' else
               "00001"   when if_fault_s = '1' else
               "00010"   when illegal_s = '1' else
               "00000"   when misaligned_s = '1' else
               "00011"   when id_ex_reg.ebreak = '1' else
               "01011"   when id_ex_reg.ecall = '1' else
               "00100"   when ld_misal_s = '1' else
               "00110"   when st_misal_s = '1' else
               "00101"   when ld_fault_s = '1' else
               "00111";  -- store access fault

    --tval_s <= (others => '0')        when take_irq = '1' else
    --          unsigned(id_ex_reg.inst) when illegal_s = '1' else
    --          target_s               when misaligned_s = '1' else
    --          (others => '0');
    tval_s <= (others => '0')        when take_irq = '1' else
              id_ex_reg.cur_pc       when if_fault_s = '1' else
              unsigned(id_ex_reg.inst) when illegal_s = '1' else
              target_s               when misaligned_s = '1' else
              alu_result             when (ld_misal_s or st_misal_s or ld_fault_s or st_fault_s) = '1' else  -- the faulting address
              (others => '0');

    -- a trap carrier must not redirect the PC, like an ordinary taken branch would:
    -- the redirect comes from trap_taken at WB
    taken  <= taken_s and not trap_en_s;
    target <= target_s;

    -- the carrier loses all side effects, it is only a message travelling to WB
    ex_mem_next <= (
        valid => id_ex_reg.valid,
        cur_pc => id_ex_reg.cur_pc,
        inst => id_ex_reg.inst,
        rd => id_ex_reg.rd,
        ex_result => ex_result,
        store_data => rs2_fwd,
        mem        => (memread  => id_ex_reg.mem.memread  and not trap_en_s,
                       memwrite => id_ex_reg.mem.memwrite and not trap_en_s,
                       mem_size => id_ex_reg.mem.mem_size),
        wb         => (regwrite => id_ex_reg.wb.regwrite and not trap_en_s,
                       wb_sel   => id_ex_reg.wb.wb_sel),
        csr_we     => csr_we_s and id_ex_reg.valid and not trap_en_s,  -- never commit a write for a bubble or a trap
        csr_addr   => id_ex_reg.csr_addr,
        csr_wdata  => csr_wdata_s,
        trap_en    => trap_en_s,
        trap_irq   => take_irq,
        trap_cause => cause_s,
        trap_tval  => tval_s,
        mret_en    => mret_en_s
    );
        
end Behavioral;
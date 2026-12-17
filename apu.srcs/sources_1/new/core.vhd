----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 10/06/2026 08:51:30 AM
-- Design Name: 
-- Module Name: core - Behavioral
-- Project Name: 
-- Target Devices: 
-- Tool Versions: 
-- Description: 
-- 
-- Dependencies: 
-- 
-- Revision:
-- Revision 0.01 - File Created
-- Additional Comments:
-- 
----------------------------------------------------------------------------------


library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use work.pipeline_pkg.all;
use work.config_pkg.all;
use work.core_pkg.all;
-- Uncomment the following library declaration if using
-- arithmetic functions with Signed or Unsigned values
use IEEE.NUMERIC_STD.ALL;

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;
--use UNISIM.VComponents.all;

entity core is
    generic ( MEM_SIZE : positive := 14 );   -- log2 of imem/dmem words, for the access fault checks
    port(
    clk : in std_logic;
    rst: in std_logic; --active high
    imem_rdata : in std_logic_vector(31 downto 0);
    bus_rdata : in std_logic_vector(31 downto 0);
    clint_mtip : in std_logic := '0';   -- machine timer interrupt from the clint -> mip bit 7
    clint_msip : in std_logic := '0';   -- machine software interrupt from the clint -> mip bit 3
    --
    imem_addr : out unsigned(31 downto 0);
    bus_addr : out std_logic_vector(31 downto 0);
    bus_wdata : out std_logic_vector(31 downto 0);
    bus_we : out std_logic_vector(3 downto 0) ;
    bus_re : out std_logic
    
    );
end core;

architecture Behavioral of core is
--program counter
    signal pc_reg, pc_next : unsigned(XLEN-1 downto 0);  -- PC is its own register, in no record
-- forwarding
    signal rs1_fwd : unsigned(XLEN-1 downto 0);
    signal rs2_fwd : unsigned(XLEN-1 downto 0);
-- csr read (EX) and its forwarding
    signal csr_rdata   : unsigned(XLEN-1 downto 0);  -- csr_regfile read for id_ex_reg.csr_addr
    signal old_csr_fwd : unsigned(XLEN-1 downto 0);  -- csr_fw_unit -> ex_stage
    signal mip_s       : unsigned(XLEN-1 downto 0);  -- pending interrupts: bit 3 = msip, bit 7 = mtip; meip (11) not driven yet
--pipeline registers
    signal if_id_next : if_id_t; --next is what is computed by the stage
    signal if_id_reg : if_id_t; -- reg is what the pip register contains
    signal id_ex_next : id_ex_t;
    signal id_ex_reg : id_ex_t;
    signal ex_mem_next : ex_mem_t;  
    signal ex_mem_reg    : ex_mem_t;  
    signal mem_wb_next : mem_wb_t;
    signal mem_wb_reg : mem_wb_t;
-- for hazard unit, out of decoder 
    signal uses_rs1 : std_logic;
    signal uses_rs2 : std_logic;
--
    signal stall         : std_logic;  -- hazard unit: hold PC + if/id, bubble id/ex
    signal flush         : std_logic;                   -- EX taken -> bubble IF/ID + ID/EX
    signal branch_target : unsigned(XLEN-1 downto 0);  -- ex: pc_next when flush
    signal wb_data       : unsigned(XLEN-1 downto 0); -- WB mux -> regfile rd_data
-- traps
    signal trap_detect   : std_logic;   -- IN EX: carrier detected -> bubble the two younger instructions
    signal trap_taken    : std_logic;       -- trap_unit (WB): redirect PC, bubble the two younger again
    signal trap_target   : unsigned(XLEN-1 downto 0);  -- mtvec(+4*cause) or mepc
    signal mcause_val    : unsigned(XLEN-1 downto 0);  -- 32-bit mcause for the csr regfile
    signal irq_req       : std_logic;                  -- trap_unit -> EX: accept an interrupt on a valid instruction
    signal irq_cause     : std_logic_vector(4 downto 0);
    signal mtvec_s, mepc_s, mie_s : unsigned(XLEN-1 downto 0);  -- csr regfile -> trap_unit
    signal mstatus_mie_s : std_logic;
    signal csr_illegal_s : std_logic;   -- csr regfile -> ex: csr_addr in ex is not implemented
begin
    instance_if: entity work.if_stage
        port map (
        rst           => rst,
        pc            => pc_reg,
        stall         => stall,
        flush         => flush,
        branch_target => branch_target,
        trap_taken    => trap_taken,
        trap_target   => trap_target,
        imem_rdata    => imem_rdata,
        pc_next       => pc_next,
        if_id_next    => if_id_next
    );
    imem_addr <= pc_next; -- outside clocked process: combinatorial and immediate

    mip_s <= (3 => clint_msip, 7 => clint_mtip, others => '0');
    
    instance_id : entity work.id_stage
        port map(
        clk        => clk,
        if_id_reg  => if_id_reg,
        wb_we      => mem_wb_reg.wb.regwrite,
        wb_rd_addr => mem_wb_reg.rd,
        wb_rd_data => wb_data,
        id_ex_next => id_ex_next,
        -- added for haz from decoder
        uses_rs1 => uses_rs1,
        uses_rs2 => uses_rs2
        );
    instance_ex : entity work.ex_stage
        port map (
        rs1_fwd => rs1_fwd,
        rs2_fwd => rs2_fwd,
        old_csr_fwd => old_csr_fwd,
        id_ex_reg   => id_ex_reg,
        irq_req     => irq_req,
        irq_cause   => irq_cause,
        csr_illegal => csr_illegal_s,
        mem_size    => MEM_SIZE,
        ex_mem_next => ex_mem_next,
        taken       => flush,      --core's flush signal
        target      => branch_target,   -- goes to if_stage's PC mux
        trap_detect => trap_detect
    );
    instance_mem : entity work.mem_stage
    port map (
        ex_mem_reg => ex_mem_reg, 
        mem_wb_next => mem_wb_next,
        bus_addr => bus_addr, 
        bus_wdata => bus_wdata,
        bus_we => bus_we, 
        bus_re => bus_re
        );
    instance_wb : entity work.wb_stage
    port map (
        mem_wb_reg => mem_wb_reg,
        bus_rdata => bus_rdata,  
        wb_data    => wb_data
    );
    instance_fw : entity work.fw_unit
    port map (
        wb_data    => wb_data,
        id_ex_reg  => id_ex_reg,
        ex_mem_reg => ex_mem_reg,
        mem_wb_reg => mem_wb_reg,
        rs1_fwd    => rs1_fwd, 
        rs2_fwd    => rs2_fwd
    );
--csr read in EX, write at mem_wb register
 -- csr_fw_unit covers the producers in ex_mem and mem_wb (so no bypass in regfile itself
 -- to handle same cycle read and write)
    instance_csr_regfile : entity work.csr_regfile
    port map (
        clk     => clk,
        rst     => rst,
        raddr   => id_ex_reg.csr_addr,
        rdata   => csr_rdata,
        we      => mem_wb_reg.csr_we,
        waddr   => mem_wb_reg.csr_addr,
        wdata   => mem_wb_reg.csr_wdata,
        mip_in  => mip_s,     -- bit 3 = clint msip, bit 7 = clint mtip
        trap_we       => mem_wb_reg.trap_en,
        mret_we       => mem_wb_reg.mret_en,
        trap_pc       => mem_wb_reg.cur_pc,
        trap_mcause   => mcause_val,
        trap_mtval    => mem_wb_reg.trap_tval,
        mtvec_o       => mtvec_s,
        mepc_o        => mepc_s,
        mie_o         => mie_s,
        mstatus_mie_o => mstatus_mie_s,
        --illegal => open    -- until the csr illegal check is used in EX
        illegal => csr_illegal_s
    );
    
    instance_trap_unit : entity work.trap_unit
    port map (
        mem_wb_reg  => mem_wb_reg,
        ex_mem_reg  => ex_mem_reg,
        mtvec       => mtvec_s,
        mepc        => mepc_s,
        mie         => mie_s,
        mip         => mip_s,
        mstatus_mie => mstatus_mie_s,
        trap_taken  => trap_taken,
        trap_target => trap_target,
        mcause_val  => mcause_val,
        irq_req     => irq_req,
        irq_cause   => irq_cause
    );
    instance_csr_fw : entity work.csr_fw_unit
    port map (
        csr_rdata   => csr_rdata,
        id_ex_reg   => id_ex_reg,
        ex_mem_reg  => ex_mem_reg,
        mem_wb_reg  => mem_wb_reg,
        old_csr_fwd => old_csr_fwd
    );
    instance_hazard_unit : entity work.hazard_unit
    port map (
        uses_rs1     => uses_rs1,
        uses_rs2     => uses_rs2,
        id_ex_reg    => id_ex_reg,
        id_ex_next   => id_ex_next,  
        hazard_stall => stall
    );

    --//////////////////////////////
    --defaults and placeholders for what doesn't exist yet
    -- always assign bubbles and no stall or flus
        --wb_data <= mem_wb_reg.ex_result;
--///////////////////////////////////
-- every stage takes the outputs of the stage before it and makes outputs for the
-- stage after it. 
    process (clk) --reset is synchronous so not in sensitivity list
        begin 
        if rising_edge(clk) then --remember values are assigned at clock edge
            pc_reg <= pc_next;   -- reset/stall/redirect is already in pc next
            
            --one if per pipeline register for three possible cases: reset, flush, stall, normal
            
            --fetch decode does nothing if flush or reset
             if rst = '1' or flush = '1' or trap_detect = '1' or trap_taken = '1' then
                if_id_reg <= if_id_bubble;     -- for wrong instructions fetched at branch / younger than a trap
             elsif stall = '0' then
                if_id_reg <= if_id_next;  -- if stall =1 then do nothing
             end if;                            
             --decode execute 
             if rst = '1' or flush = '1' or stall = '1' or trap_detect = '1' or trap_taken = '1' then
                id_ex_reg <= id_ex_bubble;     -- flush: wrong branch; stall: load-then-use hazard bubble
            else
                id_ex_reg <= id_ex_next;
            end if; 
            -- memory write back and ex mem
            if rst = '1' then
            -- ex_mem only bubbled on rst because bubbling on stall or flush would delete the instruction in ex
                ex_mem_reg <= ex_mem_bubble;
                mem_wb_reg <= mem_wb_bubble;
            else
                ex_mem_reg <= ex_mem_next;
                mem_wb_reg <= mem_wb_next;
            end if;
       end if;
    end process;
end Behavioral;


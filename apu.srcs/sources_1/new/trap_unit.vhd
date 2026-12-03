----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 11/30/2026 09:01:28 PM
-- Design Name: 
-- Module Name: trap_unit - Behavioral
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

--it would be a very cool name, if only I liked trap music (I don't).
entity trap_unit is
    port (
        mem_wb_reg : in mem_wb_t;    -- trap_en, is_mret, trap_irq, trap_cause, csr_we
        ex_mem_reg : in ex_mem_t;    -- csr_we only
        mtvec : in unsigned(XLEN-1 downto 0);
        mepc : in unsigned(XLEN-1 downto 0);
        mie : in unsigned(XLEN-1 downto 0);
         mip : in unsigned(XLEN-1 downto 0);
        mstatus_mie : in  std_logic;
        --
        trap_taken : out std_logic;
        trap_target : out unsigned(XLEN-1 downto 0);
        mcause_val : out unsigned(XLEN-1 downto 0);
        irq_req : out std_logic;
        irq_cause : out std_logic_vector(4 downto 0)
    );
end trap_unit;

architecture Behavioral of trap_unit is
    signal base : unsigned(XLEN-1 downto 0); --mtvec without mode bits
    signal offset  : unsigned(XLEN-1 downto 0); --for vectored mode: 4 * cause
    signal pending : unsigned(XLEN-1 downto 0); --=when interrupts are both raised and enabled
    signal any_pending : std_logic;             -- some interrupt is pending and enabled
    signal csr_busy    : std_logic;             -- a csr write has not reached the regfile yet
begin
    trap_taken <= mem_wb_reg.trap_en or mem_wb_reg.mret_en;

    -- for pc_next, which may take trap_target among the other options
    base   <= mtvec(XLEN-1 downto 2) & "00";
    offset <= resize(unsigned(mem_wb_reg.trap_cause) & "00", XLEN);

    trap_target <=  mepc when mem_wb_reg.mret_en = '1' 
                   else
                    base + offset when mem_wb_reg.trap_irq = '1' and mtvec(0) = '1' 
                   else
                    base;  -- exceptions, and interrupts in direct mode

    -- mcause bit 31 = interrupt flag,  bits 4to0 = cause 
    mcause_val <= mem_wb_reg.trap_irq & to_unsigned(0, XLEN-6)
                  & unsigned(mem_wb_reg.trap_cause);

    -- interrupt side: goes to the EX stage
    pending <= mip and mie;

    -- priority order external (11), then software (3), then timer (7)
    irq_cause <= "01011" when pending(11) = '1' else
                 "00011" when pending(3)  = '1' else
                 "00111";  --only  meaningful while irq_req = 1

    
    -- csr write still in flight: mstatus / mie in the regfile may be stale, so do not decide yet.
    -- (stale in the conservative direction only: waiting costs a few cycles, never a wrong trap)
    csr_busy <= ex_mem_reg.csr_we or mem_wb_reg.csr_we;

    any_pending <= '1' when pending /= 0 else '0';

    -- an interrupt is requested when globally enabled (MIE), at least one source is both
    -- pending and individually enabled (mip and mie), and no csr write is in flight.
    -- EX still has to see a valid instruction before it accepts (take_irq).
    irq_req <= mstatus_mie and any_pending and not csr_busy;
end Behavioral;

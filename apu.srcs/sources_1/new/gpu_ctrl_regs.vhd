----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/26/2026 08:20:08 AM
-- Design Name: 
-- Module Name: gpu_ctrl_regs - Behavioral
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
use IEEE.NUMERIC_STD.ALL;
use work.config_pkg.all;   -- XLEN

--at GPU_REGS_BASE (0x0300_0000)
-- the cpu programs a launch with sw and reads the result with lw instrs
-- NOT the thread registers: those are gpu_regfile!!
--
--   offset  name       access  bits
--   0x00    CTRL       R/W     0 START (pulse, reads 0)  1 SOFT_RESET (pulse, reads 0)  2 IRQ_EN (kept)
--   0x04    STATUS     R/W1C   0 BUSY (read only)  1 DONE  2 ERROR      (write 1 to clear DONE / ERROR)
--   0x08    KERNEL_PC  R/W     byte offset of the first instruction in gpu imem, 0x000 to 0xFFC
--   0x0C    BLOCK_DIM  R/W     threads per block, 1 to 16
--   0x10    GRID_DIM   R/W     number of blocks, >= 1
--   0x14    ARG_PTR    R/W     address of the argument table
--   0x18    CYCLES     R       cycles of the last launch
--   0x1C    INSTRS     R       warp instructions issued in the last launch
--   0x20    ERROR_PC   R       pc of the instruction that faulted
--   other              R       reads 0
--
-- byte enables are matter only on the parameter registers, CTRL and STATUS use only byte 0
-- the parameters ignore writes while the gpu runs, so the sm sees them constant.
entity gpu_ctrl_regs is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        -- from mmio
        addr        : in  std_logic_vector(GPU_REGS_BITS-1 downto 0);  -- offset inside the region
        we          : in  std_logic_vector(3 downto 0);                -- byte enables, gated by mmio
        wdata       : in  std_logic_vector(31 downto 0);
       
        --from block scheduler
        busy        : in  std_logic;
        grid_done   : in  std_logic;   -- 1 cycle pulse, the last block has finished
        -- from the sm
        sm_error    : in  std_logic;   -- 1 cycle pulse: a lane faulted (bad address, illegal, divergent branch)
        sm_error_pc : in  unsigned(XLEN-1 downto 0);
        instr_issued: in  std_logic;    -- 1 cycle pulse per warp instruction issued
        --
        --to mmio
        rdata       : out std_logic_vector(31 downto 0);
        irq         : out std_logic;  -- -> core ext_irq (mip bit 11)
        -- to block scheduler
        start       : out std_logic;   -- 1 cycle pulse, only for a valid launch
        abort       : out std_logic;   -- 1 cycle pulse: soft reset or kernel error, warps -> IDLE
        -- launch parameters, constant while busy
        kernel_pc   : out unsigned(XLEN-1 downto 0);
        block_dim   : out unsigned(4 downto 0);
        grid_dim    : out unsigned(XLEN-1 downto 0);
        arg_ptr     : out unsigned(XLEN-1 downto 0)
    );
end gpu_ctrl_regs;

architecture Behavioral of gpu_ctrl_regs is
    -- word offsets are the bits 7:2 of the byte offset
    constant OFF_CTRL: natural := 16#00# / 4;
    constant OFF_STATUS : natural := 16#04# / 4;
    constant OFF_KERNEL_PC : natural := 16#08# / 4;
    constant OFF_BLOCK_DIM : natural := 16#0C# / 4;
    constant OFF_GRID_DIM : natural := 16#10# / 4;
    constant OFF_ARG_PTR : natural := 16#14# / 4;
    constant OFF_CYCLES : natural := 16#18# / 4;
    constant OFF_INSTRS : natural := 16#1C# / 4;
    constant OFF_ERROR_PC : natural := 16#20# / 4;

    signal kernel_pc_r, block_dim_r, grid_dim_r, arg_ptr_r : unsigned(XLEN-1 downto 0) := (others => '0');
    signal cycles_r, instrs_r, error_pc_r : unsigned(XLEN-1 downto 0) := (others => '0');
    signal irq_en_r, done_r, error_r : std_logic := '0';
    signal start_r, abort_r : std_logic := '0';

    signal word     : natural range 0 to 2**(GPU_REGS_BITS-2)-1;
    signal locked   : std_logic; -- locks params and start signal if something is running
    signal bad_args : std_logic;   -- params do not describe a valid launch

    -- old value with the bytes selected by be replaced by those of wd (sb / sh / sw)
    function merge(old : unsigned; wd : std_logic_vector(31 downto 0); 
            be : std_logic_vector(3 downto 0))
        return unsigned is
        variable r : unsigned(31 downto 0) := old;
    begin
        for b in 0 to 3 loop
            if be(b) = '1' then
                r(8*b+7 downto 8*b) := unsigned(wd(8*b+7 downto 8*b));
            end if;
        end loop;
        return r;
    end function;
    
begin
    word <= to_integer(unsigned(addr(GPU_REGS_BITS-1 downto 2)));

    -- start_r is high the cycle before the block scheduler raises busy: cover that cycle too
    locked  <= busy or start_r;

    bad_args <= '1' when block_dim_r = 0 or block_dim_r > 16 or grid_dim_r = 0
                      or kernel_pc_r(XLEN-1 downto 12) /= 0 or kernel_pc_r(1 downto 0) /= "00"
                else '0';

    process(clk)
    begin
        if rising_edge(clk) then
            start_r <= '0';   -- pulses
            abort_r <= '0';
            if rst = '1' then
                kernel_pc_r <= (others => '0');
                block_dim_r <= (others => '0');
                grid_dim_r  <= (others => '0');
                arg_ptr_r   <= (others => '0');
                cycles_r    <= (others => '0');
                instrs_r    <= (others => '0');
                error_pc_r  <= (others => '0');
                irq_en_r    <= '0';
                done_r      <= '0';
                error_r     <= '0';
                rdata       <= (others => '0');
            else
                -- counters of the running launch
                if busy = '1' then
                    cycles_r <= cycles_r + 1;
                end if;
                if instr_issued = '1' then
                    instrs_r <= instrs_r + 1;
                end if;

                -- the grid finished
                if grid_done = '1' then
                    done_r <= '1';
                end if;

                -- a kernel fault stops the launch: the scheduler and the sm go back to idle
                if sm_error = '1' and busy = '1' then
                    error_r    <= '1';
                    done_r     <= '1';
                    error_pc_r <= sm_error_pc;
                    abort_r    <= '1';
                end if;

                -- cpu writes
                if we /= "0000" then
                    case word is
                        when OFF_CTRL =>
                            if we(0) = '1' then
                                irq_en_r <= wdata(2);
                                if wdata(1) = '1' then
                                    -- soft reset wins over START in the same write
                                    abort_r <= '1';
                                    done_r  <= '0';
                                    error_r <= '0';
                                elsif wdata(0) = '1' and locked = '0' then
                                    cycles_r <= (others => '0');
                                    instrs_r <= (others => '0');
                                    if bad_args = '1' then
                                        -- nothing runs: finish at once with ERROR
                                        error_r    <= '1';
                                        done_r     <= '1';
                                        error_pc_r <= (others => '0');
                                    else
                                        error_r <= '0';
                                        done_r  <= '0';
                                        start_r <= '1';
                                    end if;
                                end if;
                            end if;

                        when OFF_STATUS =>
                            -- write 1 to clear; BUSY is read only
                            if we(0) = '1' then
                                if wdata(1) = '1' then done_r  <= '0'; end if;
                                if wdata(2) = '1' then error_r <= '0'; end if;
                            end if;

                        when OFF_KERNEL_PC =>
                            if locked = '0' then kernel_pc_r <= merge(kernel_pc_r, wdata, we); end if;
                        when OFF_BLOCK_DIM =>
                            if locked = '0' then block_dim_r <= merge(block_dim_r, wdata, we); end if;
                        when OFF_GRID_DIM =>
                            if locked = '0' then grid_dim_r  <= merge(grid_dim_r,  wdata, we); end if;
                        when OFF_ARG_PTR =>
                            if locked = '0' then arg_ptr_r   <= merge(arg_ptr_r,   wdata, we); end if;

                        when others =>
                            null;   -- counters and ERROR_PC are read only
                    end case;
                end if;

                -- cpu reads: the whole word, wb_stage picks the byte or half
                case word is
                    when OFF_CTRL      => rdata <= (2 => irq_en_r, others => '0');
                    when OFF_STATUS    => rdata <= (0 => locked, 1 => done_r, 2 => error_r, others => '0');
                    when OFF_KERNEL_PC => rdata <= std_logic_vector(kernel_pc_r);
                    when OFF_BLOCK_DIM => rdata <= std_logic_vector(block_dim_r);
                    when OFF_GRID_DIM  => rdata <= std_logic_vector(grid_dim_r);
                    when OFF_ARG_PTR   => rdata <= std_logic_vector(arg_ptr_r);
                    when OFF_CYCLES    => rdata <= std_logic_vector(cycles_r);
                    when OFF_INSTRS    => rdata <= std_logic_vector(instrs_r);
                    when OFF_ERROR_PC  => rdata <= std_logic_vector(error_pc_r);
                    when others        => rdata <= (others => '0');
                end case;
            end if;
        end if;
    end process;

    kernel_pc <= kernel_pc_r;
    block_dim <= block_dim_r(4 downto 0);-- 1 to 16 fits in 5 bits once bad_args has passed
    grid_dim  <= grid_dim_r;
    arg_ptr   <= arg_ptr_r;
    start     <= start_r;
    abort     <= abort_r;
    -- level: stays high until the cpu clears DONE (or turns IRQ_EN off)
    irq       <= done_r and irq_en_r;
end Behavioral;

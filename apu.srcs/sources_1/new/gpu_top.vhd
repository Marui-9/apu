----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/27/2026 08:17:40 AM
-- Design Name: 
-- Module Name: gpu_top - Behavioral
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
use work.config_pkg.all;   -- GPU_REGS_BITS, GPU_IMEM_BITS
use work.gpu_pkg.all;      -- win_row_arr, bank_we_arr, bank_word_arr

-- contains:  gpu_ctrl_regs, gpu_imem, gpu_block_scheduler and gpu_sm_top, wired together (no logic of its own except busy)
-- shared window is not inside gpu, it is inside soc_top at the same level as cpu and gpu to have framebuffer access it more easily later
-- cpu side: three bus regions (regs, imem, and the window outside) addr and wdata straight from the bus, byte enables are gated by mmio

entity gpu_top is
    generic (
        IMEM_INIT_FILE : string := "gpu_empty.mem"   -- a kernel can be preloaded into gpu imem for simulation
    );
    port (
        clk        : in  std_logic;
        rst        : in  std_logic;
        -- gpu regs region (0x0300_0000), to gpu_ctrl_regs
        regs_addr  : in  std_logic_vector(GPU_REGS_BITS-1 downto 0);  -- offset in the region
        regs_we    : in  std_logic_vector(3 downto 0);                -- gpu_regs_we from mmio
        regs_wdata : in  std_logic_vector(31 downto 0);
        regs_rdata : out std_logic_vector(31 downto 0);               -- to mmio, 1 cycle after addr
        -- gpu imem region (0x0301_0000), write only from the cpu, to gpu_imem
        imem_addr  : in  std_logic_vector(GPU_IMEM_BITS-1 downto 0);
        imem_we    : in  std_logic_vector(3 downto 0);                -- gpu_imem_we from mmio
        imem_wdata : in  std_logic_vector(31 downto 0);
        -- to the core
        irq        : out std_logic;                                   -- ext_irq, mip bit 11 (MEIP)
        -- to / from window_mem in soc_top
        busy       : out std_logic;                                   -- 1: the gpu owns the window banks
        win_row    : out win_row_arr;                                 -- one row per bank
        win_we     : out bank_we_arr;                                 -- byte enables per bank, 0 = read
        win_wdata  : out bank_word_arr;                               -- store word per bank
        win_rdata  : in  bank_word_arr                                -- every bank's word, 1 cycle after win_row
    );
end gpu_top;

architecture Behavioral of gpu_top is
    -- ctrl_regs -> block scheduler / sm
    signal start       : std_logic;
    signal abort       : std_logic;
    signal kernel_pc   : unsigned(XLEN-1 downto 0);
    signal block_dim   : unsigned(4 downto 0);
    signal grid_dim    : unsigned(XLEN-1 downto 0);
    signal arg_ptr     : unsigned(XLEN-1 downto 0);
    -- block scheduler -> ctrl_regs
    signal sched_busy  : std_logic;
    signal grid_done   : std_logic;
    -- block scheduler <-> sm
    signal block_valid : std_logic;
    signal block_id    : unsigned(XLEN-1 downto 0);
    signal gid_base    : unsigned(XLEN-1 downto 0);
    signal block_ready : std_logic;
    signal block_done  : std_logic;
    -- sm -> ctrl_regs
    signal instr_issued : std_logic;
    signal sm_error     : std_logic;
    signal sm_error_pc  : unsigned(XLEN-1 downto 0);
    -- sm <-> gpu_imem
    signal fetch_pc    : unsigned(XLEN-1 downto 0);
    signal fetch_instr : std_logic_vector(31 downto 0);
    -- who owns gpu imem and the window
    signal gpu_busy    : std_logic;
begin
    -- the scheduler goes busy 1 cycle after the start pulse: "or start" covers that cycle,
    -- so imem and the window switch to the gpu together with STATUS.BUSY
    gpu_busy <= sched_busy or start;
    busy     <= gpu_busy;

    ctrl_regs : entity work.gpu_ctrl_regs
        port map (
            clk          => clk,
            rst          => rst,
            addr         => regs_addr,
            we           => regs_we,
            wdata        => regs_wdata,
            busy         => sched_busy,
            grid_done    => grid_done,
            sm_error     => sm_error,
            sm_error_pc  => sm_error_pc,
            instr_issued => instr_issued,
            rdata        => regs_rdata,
            irq          => irq,
            start        => start,
            abort        => abort,
            kernel_pc    => kernel_pc,
            block_dim    => block_dim,
            grid_dim     => grid_dim,
            arg_ptr      => arg_ptr
        );

    imem : entity work.gpu_imem
        generic map ( INIT_FILE => IMEM_INIT_FILE )
        port map (
            clk       => clk,
            busy      => gpu_busy,
            cpu_addr  => imem_addr,
            cpu_we    => imem_we,
            cpu_wdata => imem_wdata,
            fetch_pc  => fetch_pc,
            instr     => fetch_instr
        );

    block_sched : entity work.gpu_block_scheduler
        port map (
            clk         => clk,
            rst         => rst,
            start       => start,
            abort       => abort,
            grid_dim    => grid_dim,
            block_dim   => block_dim,
            block_ready => block_ready,
            block_done  => block_done,
            busy        => sched_busy,
            grid_done   => grid_done,
            block_valid => block_valid,
            block_id    => block_id,
            gid_base    => gid_base
        );

    sm : entity work.gpu_sm_top
        port map (
            clk          => clk,
            rst          => rst,
            abort        => abort,
            kernel_pc    => kernel_pc,
            block_dim    => block_dim,
            grid_dim     => grid_dim,
            arg_ptr      => arg_ptr,
            block_valid  => block_valid,
            block_id     => block_id,
            gid_base     => gid_base,
            block_ready  => block_ready,
            block_done   => block_done,
            instr_issued => instr_issued,
            sm_error     => sm_error,
            sm_error_pc  => sm_error_pc,
            fetch_pc     => fetch_pc,
            fetch_instr  => fetch_instr,
            -- the window is in soc_top: these go straight through
            win_row      => win_row,
            win_we       => win_we,
            win_wdata    => win_wdata,
            win_rdata    => win_rdata
        );
end Behavioral;

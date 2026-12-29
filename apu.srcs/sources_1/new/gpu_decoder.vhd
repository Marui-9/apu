----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/28/2026 04:26:02 PM
-- Design Name: 
-- Module Name: gpu_decoder - Behavioral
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
use work.config_pkg.all;   
use work.core_pkg.all;     
use work.gpu_pkg.all;      -- gpu opcodes

-- decodes one warp instruction. the control signals are the same for all 4 lanes.
-- combinational like the cpu decoder, and built the same way (default is a nop that does nothing)
-- what it does not have, compared to the cpu decoder:
--   uses_rs1 / uses_rs2: one instruction in flight per warp, so no hazards and no forwarding
--   csr, fence, ecall, ebreak, mret: the gpu has none of them, they are illegal
-- std_logic_vector'( ) around every "&": gpu_pkg also has arrays of std_logic_vector, so the type would be ambiguous (as in gpu_regfile)
-- supported (anything else sets illegal):
--   OP      add sub slt or and mul       
--   OP_IMM  addi andi slli srai      
--   LUI
--   LOAD    lw lbu                        
--   STORE   sb sw
--   BRANCH  beq bne                       
--   JAL jal / JALR jalr
--   GPU     mulq sreg pred rstm barrier exit                               
--   BANY bany

entity gpu_decoder is
    port (
        inst        : in  std_logic_vector(31 downto 0);
        -- for gpu_regfile (the same registers in every lane)
        rs1         : out reg_addr;
        rs2         : out reg_addr;
        rd          : out reg_addr;
        -- for the lanes
        imm         : out unsigned(XLEN-1 downto 0);
        alu_src_a   : out ALU_SRC_A_T; -- rs1 / pc / 0
        alu_src_b   : out ALU_SRC_B_T; -- rs2 / imm
        aluop       : out ALU_OP;
        ex_sel      : out GPU_EX_T; -- alu, mul (bits 31:0), mulq (bits 47:16), sreg
        sreg_sel    : out sreg_t; -- which special value for sreg
        -- for the lsu
        memread     : out std_logic;
        memwrite    : out std_logic;
        mem_size    : out funct3_t; -- load word or byte unsigned, store byte or word
        -- for wb
        regwrite    : out std_logic;
        wb_sel      : out WB_SEL_T; -- between lane result (WB_ALU) / loaded word (WB_MEM) / pc+4 (WB_PC4)
        -- for the branch unit and the warp scheduler
        branch_type : out BRANCH_T; -- BR_NONE, BR_EQ, BR_NE, BR_JAL, BR_JALR
        bany        : out std_logic; -- taken if the mask is not 0000
        pred        : out std_logic;  -- mask <= mask and (rs1 /= 0)
        rstm        : out std_logic;  -- mask <= launch mask
        barrier     : out std_logic;
        is_exit     : out std_logic;        -- cannot use plain 'exit', lovely vhdl
        -- to the sm: becomes sm_error, so ctrl_regs sets ERROR and latches the pc
        illegal     : out std_logic
    );
end gpu_decoder;

architecture Behavioral of gpu_decoder is
    alias opcode : opcode_t is inst(6 downto 0);
    alias funct3 : funct3_t is inst(14 downto 12);
    alias funct7 : funct7_t is inst(31 downto 25);
    -- fields that the custom instructions require to be 0
    alias f_rd   : reg_addr is inst(11 downto 7);
    alias f_rs1  : reg_addr is inst(19 downto 15);
    alias f_rs2  : reg_addr is inst(24 downto 20);
    alias f_imm  : std_logic_vector(11 downto 0) is inst(31 downto 20);
begin
    rs1      <= inst(19 downto 15);
    rs2      <= inst(24 downto 20);
    rd       <= inst(11 downto 7);
    mem_size <= funct3;
    sreg_sel <= inst(22 downto 20);   -- low 3 bits of the i-type immediate

    process(inst)
    begin
        -- defaults: an instruction that does nothing
        imm         <= (others => '0');
        alu_src_a   <= SRC_A_RS1;
        alu_src_b   <= SRC_B_RS2;
        aluop       <= ALU_ADD;
        ex_sel      <= EX_ALU;
        memread     <= '0';
        memwrite    <= '0';
        regwrite    <= '0';
        wb_sel      <= WB_ALU;
        branch_type <= BR_NONE;
        bany        <= '0';
        pred        <= '0';
        rstm        <= '0';
        barrier     <= '0';
        is_exit     <= '0';
        illegal     <= '0';

        case opcode is
            when OPCODE_OP =>
                -- R-type: rd = rs1 op rs2
                regwrite <= '1';
                if funct7 = "0000000" then
                    case funct3 is
                        when FUNCT3_OP_ADD_SUB => aluop <= ALU_ADD;
                        when FUNCT3_OP_SLT     => aluop <= ALU_SLT;
                        when FUNCT3_OP_OR      => aluop <= ALU_OR;
                        when FUNCT3_OP_AND     => aluop <= ALU_AND;
                        when others            => illegal <= '1';
                    end case;
                elsif funct7 = FUNCT7_OP_SUB and funct3 = FUNCT3_OP_ADD_SUB then
                    aluop <= ALU_SUB;
                elsif funct7 = FUNCT7_OP_MUL and funct3 = FUNCT3_OP_ADD_SUB then
                    ex_sel <= EX_MUL;          -- low 32 bits of rs1 * rs2
                else
                    illegal <= '1';
                end if;

            when OPCODE_OP_IMM =>
                -- rd = rs1 op imm
                imm       <= unsigned(resize(signed(inst(31 downto 20)), XLEN));
                alu_src_b <= SRC_B_IMM;
                regwrite  <= '1';
                case funct3 is
                    when FUNCT3_IMM_ADDI => aluop <= ALU_ADD;
                    when FUNCT3_IMM_ANDI => aluop <= ALU_AND;
                    when FUNCT3_IMM_SLLI =>
                        aluop <= ALU_SLL;
                        if funct7 /= "0000000" then illegal <= '1'; end if;
                    when FUNCT3_IMM_SRLI_SRAI =>
                        aluop <= ALU_SRA;
                        if funct7 /= FUNCT7_IMM_SRAI then illegal <= '1'; end if;   -- srli is not supported
                    when others => illegal <= '1';
                end case;

            when OPCODE_LUI =>
                -- rd = imm << 12, as 0 + imm
                imm       <= unsigned(std_logic_vector'(inst(31 downto 12) & x"000"));
                alu_src_a <= SRC_A_ZERO;
                alu_src_b <= SRC_B_IMM;
                regwrite  <= '1';

            when OPCODE_LOAD =>
                -- the lane computes the address rs1 + imm, the lsu reads the window / block memory
                imm       <= unsigned(resize(signed(inst(31 downto 20)), XLEN));
                alu_src_b <= SRC_B_IMM;
                memread   <= '1';
                regwrite  <= '1';
                wb_sel    <= WB_MEM;
                if funct3 /= FUNCT3_LOAD_LW and funct3 /= FUNCT3_LOAD_LBU then illegal <= '1'; end if;

            when OPCODE_STORE =>
                -- address rs1 + imm, data rs2
                imm       <= unsigned(resize(signed(std_logic_vector'(inst(31 downto 25) & inst(11 downto 7))), XLEN));
                alu_src_b <= SRC_B_IMM;
                memwrite  <= '1';
                if funct3 /= FUNCT3_STORE_SB and funct3 /= FUNCT3_STORE_SW then illegal <= '1'; end if;

            when OPCODE_BRANCH =>
                -- the lanes compare rs1 and rs2 (the alu default rs1 + rs2 is not used),
                -- the branch unit computes the target pc + imm once for the warp
                imm <= unsigned(resize(signed(std_logic_vector'(inst(31) & inst(7) & inst(30 downto 25) & inst(11 downto 8) & '0')), XLEN));
                case funct3 is
                    when FUNCT3_BRANCH_BEQ => branch_type <= BR_EQ;
                    when FUNCT3_BRANCH_BNE => branch_type <= BR_NE;
                    when others            => illegal <= '1';   -- blt bge bltu bgeu not supported
                end case;

            when OPCODE_JAL =>
                -- target pc + imm (branch unit), rd = pc + 4
                imm         <= unsigned(resize(signed(std_logic_vector'(inst(31) & inst(19 downto 12) & inst(20) & inst(30 downto 21) & '0')), XLEN));
                branch_type <= BR_JAL;
                regwrite    <= '1';
                wb_sel      <= WB_PC4;

            when OPCODE_JALR =>
                -- target rs1 + imm, computed by every lane: the active lanes must agree
                imm         <= unsigned(resize(signed(inst(31 downto 20)), XLEN));
                alu_src_b   <= SRC_B_IMM;
                branch_type <= BR_JALR;
                regwrite    <= '1';
                wb_sel      <= WB_PC4;
                if funct3 /= "000" then illegal <= '1'; end if;

            when OPCODE_GPU =>
                case funct3 is
                    when FUNCT3_GPU_MULQ =>
                        -- q16.16 multiply: bits 47:16 of the signed product
                        ex_sel   <= EX_MULQ;
                        regwrite <= '1';
                        if funct7 /= FUNCT7_GPU_MULQ then illegal <= '1'; end if;
                    when FUNCT3_GPU_SREG =>
                        -- rd = special value; imm(11:3) and rs1 must be 0, values 6 and 7 do not exist
                        ex_sel   <= EX_SREG;
                        regwrite <= '1';
                        if f_imm(11 downto 3) /= "000000000" or f_rs1 /= "00000"
                           or f_imm(2 downto 1) = "11" then
                            illegal <= '1';
                        end if;
                    when FUNCT3_GPU_PRED =>
                        -- every lane gives rs1 /= 0, the warp scheduler gets the new mask
                        pred <= '1';
                        if f_rd /= "00000" or f_imm /= x"000" then illegal <= '1'; end if;
                    when FUNCT3_GPU_RSTM | FUNCT3_GPU_BARRIER | FUNCT3_GPU_EXIT =>
                        -- no operands at all
                        if f_rd /= "00000" or f_rs1 /= "00000" or f_imm /= x"000" then illegal <= '1'; end if;
                        case funct3 is
                            when FUNCT3_GPU_RSTM    => rstm    <= '1';
                            when FUNCT3_GPU_BARRIER => barrier <= '1';
                            when others             => is_exit <= '1';
                        end case;
                    when others => illegal <= '1';   -- 110, 111
                end case;

            when OPCODE_BANY =>
                -- B-type with rs1 = rs2 = 0: taken if any lane is active, target pc + imm
                imm  <= unsigned(resize(signed(std_logic_vector'(inst(31) & inst(7) & inst(30 downto 25) & inst(11 downto 8) & '0')), XLEN));
                bany <= '1';
                if funct3 /= FUNCT3_BANY or f_rs1 /= "00000" or f_rs2 /= "00000" then illegal <= '1'; end if;

            when others => illegal <= '1';   -- auipc, fence, system (csr, ecall, ...)
        end case;
    end process;
end Behavioral;

/*
 * Host unit & integration test suite for src/fel/onn/dyn_resolve.h.
 * Compiled with -std=gnu11 -fsanitize=address,undefined -Wall -Wextra -Werror -Wconversion -Wshadow.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../src/fel/onn/dyn_resolve.h"

static int g_pass = 0;
static int g_fail = 0;

#define OK(msg) do { g_pass++; printf("[PASS] %s\n", (msg)); } while (0)
#define FAIL(msg) do { g_fail++; printf("[FAIL] %s\n", (msg)); } while (0)
#define CHECK(cond, msg) do { if (cond) OK(msg); else FAIL(msg); } while (0)

static uint32_t rd32_le(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint16_t rd16_le(const uint8_t *p)
{
	return (uint16_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8));
}

static uint64_t rd64_le(const uint8_t *p)
{
	return (uint64_t)rd32_le(p) | ((uint64_t)rd32_le(p + 4) << 32);
}

/* Encode ARM64 ADRP Xd, <target_page> from pc (must be page-aligned target). */
static uint32_t enc_adrp(uint8_t rd, uint64_t pc, uint64_t target_page)
{
	int64_t diff_pages = ((int64_t)(target_page & ~0xFFFULL) - (int64_t)(pc & ~0xFFFULL)) >> 12;
	uint32_t u = (uint32_t)diff_pages & 0x1FFFFFU;
	uint32_t immlo = u & 0x3U;
	uint32_t immhi = (u >> 2) & 0x7FFFFU;
	return 0x90000000U | (immlo << 29) | (immhi << 5) | (rd & 0x1FU);
}

static uint32_t enc_add_imm(uint8_t rd, uint8_t rn, uint32_t imm12)
{
	return 0x91000000U | ((imm12 & 0xFFFU) << 10) | ((uint32_t)(rn & 31U) << 5) | (rd & 31U);
}

static uint32_t enc_ldrb_imm(uint8_t rt, uint8_t rn, uint32_t imm12)
{
	return 0x39400000U | ((imm12 & 0xFFFU) << 10) | ((uint32_t)(rn & 31U) << 5) | (rt & 31U);
}

static uint32_t enc_ldr32_imm(uint8_t rt, uint8_t rn, uint32_t byte_off)
{
	return 0xB9400000U | (((byte_off >> 2) & 0xFFFU) << 10) | ((uint32_t)(rn & 31U) << 5) | (rt & 31U);
}

static uint32_t enc_str64_imm(uint8_t rt, uint8_t rn, uint32_t byte_off)
{
	return 0xF9000000U | (((byte_off >> 3) & 0xFFFU) << 10) | ((uint32_t)(rn & 31U) << 5) | (rt & 31U);
}

static uint32_t enc_b_bl(int is_bl, uint64_t pc, uint64_t target)
{
	int64_t delta = ((int64_t)target - (int64_t)pc) >> 2;
	return (is_bl ? 0x94000000U : 0x14000000U) | ((uint32_t)delta & 0x03FFFFFFU);
}

static uint32_t enc_cbz_cbnz(int is_64, int is_nz, uint8_t rt, uint64_t pc, uint64_t target)
{
	int64_t delta = ((int64_t)target - (int64_t)pc) >> 2;
	return (is_64 ? 0x80000000U : 0U) | 0x34000000U |
	       (is_nz ? 0x01000000U : 0U) |
	       (((uint32_t)delta & 0x7FFFFU) << 5) | (rt & 31U);
}

static void test_decoders(void)
{
	uint64_t pc = 0xffffffc001836140ULL;
	uint64_t tgt_pos = 0xffffffc0019b8345ULL;
	uint64_t tgt_neg = 0xffffffc001712abcULL;
	uint64_t addr = 0;
	uint8_t rd = 0;
	unsigned int kind = 0;

	/* ADRP + ADD (positive page delta) */
	uint32_t hi = enc_adrp(8, pc, tgt_pos & ~0xFFFULL);
	uint32_t lo = enc_add_imm(8, 8, (uint32_t)(tgt_pos & 0xFFFULL));
	CHECK(dyn_decode_adrp_pair(hi, lo, pc, &addr, &rd, &kind) == 0 &&
	      addr == tgt_pos && rd == 8 && kind == DYN_LO_ADD,
	      "decode ADRP+ADD positive page delta");

	/* ADRP + LDRB (DYN_LO_LDRB) */
	hi = enc_adrp(11, pc, tgt_pos & ~0xFFFULL);
	lo = enc_ldrb_imm(12, 11, (uint32_t)(tgt_pos & 0xFFFULL));
	CHECK(dyn_decode_adrp_pair(hi, lo, pc, &addr, &rd, &kind) == 0 &&
	      addr == tgt_pos && rd == 12 && kind == DYN_LO_LDRB,
	      "decode ADRP+LDRB");

	/* ADRP + LDR32 (negative page delta) */
	hi = enc_adrp(9, pc, tgt_neg & ~0xFFFULL);
	lo = enc_ldr32_imm(10, 9, (uint32_t)(tgt_neg & 0xFFFULL));
	CHECK(dyn_decode_adrp_pair(hi, lo, pc, &addr, &rd, &kind) == 0 &&
	      addr == tgt_neg && rd == 10 && kind == DYN_LO_LDR32,
	      "decode ADRP+LDR32 negative page delta");

	/* ADRP + STR64 x0 */
	hi = enc_adrp(8, pc, 0xffffffc001a00000ULL);
	lo = enc_str64_imm(0, 8, 0x108U);
	CHECK(dyn_decode_adrp_pair(hi, lo, pc, &addr, &rd, &kind) == 0 &&
	      addr == 0xffffffc001a00108ULL && rd == 0 && kind == DYN_LO_STR64,
	      "decode ADRP+STR64 x0");

	/* Register mismatch rejected */
	lo = enc_add_imm(8, 7, 0x10);
	CHECK(dyn_decode_adrp_pair(hi, lo, pc, &addr, &rd, &kind) != 0,
	      "ADRP+ADD rejects mismatched base register");

	/* B & BL forward and backward */
	uint64_t b_tgt = 0;
	int is_bl = 0;
	uint32_t bl = enc_b_bl(1, pc, pc + 0x12340ULL);
	CHECK(dyn_decode_b_bl(bl, pc, &b_tgt, &is_bl) == 0 &&
	      is_bl == 1 && b_tgt == pc + 0x12340ULL,
	      "decode BL forward");
	uint32_t b_back = enc_b_bl(0, pc, pc - 0x4000ULL);
	CHECK(dyn_decode_b_bl(b_back, pc, &b_tgt, &is_bl) == 0 &&
	      is_bl == 0 && b_tgt == pc - 0x4000ULL,
	      "decode B backward");

	/* CBZ / CBNZ 32 & 64 */
	uint64_t cb_tgt = 0;
	int is_nz = 0, is_64 = 0;
	uint32_t cbnz = enc_cbz_cbnz(0, 1, 8, pc, pc + 0x80ULL);
	CHECK(dyn_decode_cbz_cbnz(cbnz, pc, &cb_tgt, &rd, &is_nz, &is_64) == 0 &&
	      is_nz == 1 && is_64 == 0 && rd == 8 && cb_tgt == pc + 0x80ULL,
	      "decode CBNZ w8 forward");
	uint32_t cbz64 = enc_cbz_cbnz(1, 0, 12, pc, pc - 0x100ULL);
	CHECK(dyn_decode_cbz_cbnz(cbz64, pc, &cb_tgt, &rd, &is_nz, &is_64) == 0 &&
	      is_nz == 0 && is_64 == 1 && rd == 12 && cb_tgt == pc - 0x100ULL,
	      "decode CBZ x12 backward");
}

static void test_residual_and_aml_resolvers(void)
{
	uint32_t insns[256];
	uint64_t fn_va = 0xffffffc001800000ULL;

	/* 1. Residual finder on shifted synthetic commit_reg using w9 instead of w8 */
	for (size_t i = 0; i < 256; i++) insns[i] = 0xD503201FU; /* NOP */
	insns[20] = 0xF9402693U; /* ldr x19, [x20, #0x48] */
	insns[21] = 0x39527669U; /* ldrb w9, [x19, #0x49d] */
	insns[22] = enc_cbz_cbnz(0, 0, 9, fn_va + 22U * 4U, fn_va + 80U * 4U);
	insns[80] = 0x12800020U; /* mov w0, #-2 */
	insns[81] = enc_b_bl(0, fn_va + 81U * 4U, fn_va + 120U * 4U);

	struct dyn_residual_site rsite;
	CHECK(dyn_find_dovi_residual(insns, 256, fn_va, &rsite) == 0 &&
	      rsite.cbz_off == 22U * 4U && rsite.err_off == 80U * 4U && rsite.reg == 9,
	      "dyn_find_dovi_residual resolves shifted commit_reg using w9");

	/* Ambiguous duplicate site -> fail closed */
	insns[30] = insns[20];
	insns[31] = insns[21];
	insns[32] = enc_cbz_cbnz(0, 0, 9, fn_va + 32U * 4U, fn_va + 80U * 4U);
	CHECK(dyn_find_dovi_residual(insns, 256, fn_va, &rsite) != 0,
	      "dyn_find_dovi_residual fails closed on ambiguous second match");

	/* Wrong target instruction (not mov w0, #-2) -> fail closed */
	insns[30] = 0xD503201FU; insns[31] = 0xD503201FU; insns[32] = 0xD503201FU;
	insns[80] = 0x52800000U; /* mov w0, #0 */
	CHECK(dyn_find_dovi_residual(insns, 256, fn_va, &rsite) != 0,
	      "dyn_find_dovi_residual rejects wrong error-block opcode");

	/* 2. dyn_find_bl_return */
	for (size_t i = 0; i < 64; i++) insns[i] = 0xD503201FU;
	uint64_t callee = fn_va - 0x20000ULL;
	uint32_t lr_off = 0;
	insns[12] = enc_b_bl(1, fn_va + 12U * 4U, callee);
	CHECK(dyn_find_bl_return(insns, 64, fn_va, callee, &lr_off) == 0 && lr_off == 13U * 4U,
	      "dyn_find_bl_return resolves unique bl return offset");
	insns[24] = enc_b_bl(1, fn_va + 24U * 4U, callee);
	CHECK(dyn_find_bl_return(insns, 64, fn_va, callee, &lr_off) != 0,
	      "dyn_find_bl_return rejects duplicate call sites");

	/* 3. dyn_find_unique_adrp_data + clobber barrier */
	for (size_t i = 0; i < 64; i++) insns[i] = 0xD503201FU;
	uint64_t gaddr = fn_va + 0x45120ULL;
	insns[5] = enc_adrp(8, fn_va + 5U * 4U, gaddr & ~0xFFFULL);
	insns[7] = enc_add_imm(8, 8, (uint32_t)(gaddr & 0xFFFULL)); /* gap=2 with NOP at [6] */
	uint64_t got = 0;
	CHECK(dyn_find_unique_adrp_data(insns, 64, fn_va, DYN_LO_ADD, &got) == 0 && got == gaddr,
	      "dyn_find_unique_adrp_data resolves adrp+add across safe NOP gap");
	/* Clobber x8 at [6] -> must reject */
	insns[6] = enc_add_imm(8, 1, 0x10);
	CHECK(dyn_find_unique_adrp_data(insns, 64, fn_va, DYN_LO_ADD, &got) != 0,
	      "dyn_find_unique_adrp_data rejects clobbered intermediate register");
	/* Post-indexed writeback STR W1, [X8], #4 at [6] modifies X8 -> must reject */
	insns[6] = 0xB8004501U; /* str w1, [x8], #4 (pre/post-index writeback on x8) */
	CHECK(dyn_find_unique_adrp_data(insns, 64, fn_va, DYN_LO_ADD, &got) != 0,
	      "dyn_find_unique_adrp_data rejects post-index writeback on base register");
	/* Unsigned immediate store STR W1, [X9] at [6] does NOT clobber X8 -> passes */
	insns[6] = 0xB9000121U; /* str w1, [x9] */
	CHECK(dyn_find_unique_adrp_data(insns, 64, fn_va, DYN_LO_ADD, &got) == 0 && got == gaddr,
	      "dyn_find_unique_adrp_data allows non-writeback str across adrp window");
	/* Safe gap restore + second distinct global -> fail closed */
	insns[6] = 0xD503201FU;
	uint64_t gaddr2 = fn_va + 0x56340ULL;
	insns[20] = enc_adrp(9, fn_va + 20U * 4U, gaddr2 & ~0xFFFULL);
	insns[21] = enc_add_imm(9, 9, (uint32_t)(gaddr2 & 0xFFFULL));
	CHECK(dyn_find_unique_adrp_data(insns, 64, fn_va, DYN_LO_ADD, &got) != 0,
	      "dyn_find_unique_adrp_data fails closed on two distinct globals");

	/* 4. dyn_find_cur_dispbuf2 */
	for (size_t i = 0; i < 64; i++) insns[i] = 0xD503201FU;
	uint64_t disp2 = fn_va + 0x70218ULL;
	insns[10] = enc_adrp(8, fn_va + 10U * 4U, disp2 & ~0xFFFULL);
	insns[11] = enc_str64_imm(0, 8, (uint32_t)(disp2 & 0xFFFULL));
	CHECK(dyn_find_cur_dispbuf2(insns, 64, fn_va, &got) == 0 && got == disp2,
	      "dyn_find_cur_dispbuf2 resolves cur_dispbuf2 address");

	/* 5. dyn_find_cbnz_w8_sites */
	for (size_t i = 0; i < 64; i++) insns[i] = 0xD503201FU;
	insns[4] = enc_cbz_cbnz(0, 1, 8, fn_va + 4U * 4U, fn_va + 30U * 4U);
	insns[9] = enc_cbz_cbnz(0, 1, 8, fn_va + 9U * 4U, fn_va + 40U * 4U);
	uint32_t offs[2] = {0, 0};
	CHECK(dyn_find_cbnz_w8_sites(insns, 64, fn_va, 2, offs) == 0 &&
	      offs[0] == 4U * 4U && offs[1] == 9U * 4U,
	      "dyn_find_cbnz_w8_sites resolves exact 2 cbnz w8 sites");
	CHECK(dyn_find_cbnz_w8_sites(insns, 64, fn_va, 1, offs) != 0,
	      "dyn_find_cbnz_w8_sites rejects wrong count");

	/* 6. dyn_find_meta_v2_sites */
	for (size_t i = 0; i < 128; i++) insns[i] = 0xD503201FU;
	insns[10] = 0x12001F48U; /* and w8, w26, #0xff -> meta_off = 7*4 */
	insns[49] = 0x39400108U; /* ldrb w8, [x8, #0] */
	insns[50] = 0x7100011FU; /* cmp w8, #0 */
	insns[51] = 0x54000040U; /* b.eq ... */
	uint32_t el_en = 0, meta_o = 0;
	CHECK(dyn_find_meta_v2_sites(insns, 128, fn_va, &el_en, &meta_o) == 0 &&
	      meta_o == 7U * 4U && el_en == 50U * 4U,
	      "dyn_find_meta_v2_sites resolves el_enable and meta offsets");
}

static void test_real_dovi_ko(void)
{
	const char *path = getenv("REAL_DOVI_KO");
	if (!path || path[0] == '\0')
		return;

	FILE *f = fopen(path, "rb");
	CHECK(f != NULL, "open real dovi.ko");
	if (!f) return;
	fseek(f, 0, SEEK_END);
	long sz_l = ftell(f);
	fseek(f, 0, SEEK_SET);
	CHECK(sz_l > 64 && sz_l < 16 * 1024 * 1024, "real dovi.ko size plausible");
	size_t sz = (size_t)sz_l;
	uint8_t *buf = malloc(sz);
	CHECK(buf != NULL && fread(buf, 1, sz, f) == sz, "read real dovi.ko");
	fclose(f);
	if (!buf) return;

	/* Parse ELF64 ET_REL to find commit_reg in .symtab/.strtab */
	CHECK(buf[0] == 0x7f && buf[1] == 'E' && buf[2] == 'L' && buf[3] == 'F' && buf[4] == 2,
	      "real dovi.ko is ELF64");
	uint64_t e_shoff = rd64_le(buf + 40);
	uint16_t e_shentsize = rd16_le(buf + 58);
	uint16_t e_shnum = rd16_le(buf + 60);
	CHECK(e_shentsize == 64 && e_shoff + (uint64_t)e_shnum * 64ULL <= sz,
	      "real dovi.ko valid ELF64 section headers");

	uint64_t commit_off = 0, commit_size = 0;
	int found_commit = 0;
	for (uint16_t i = 0; i < e_shnum; i++) {
		const uint8_t *sh = buf + e_shoff + (size_t)i * 64U;
		uint32_t sh_type = rd32_le(sh + 4);
		if (sh_type != 2 /* SHT_SYMTAB */) continue;
		uint64_t sym_off = rd64_le(sh + 24);
		uint64_t sym_sz = rd64_le(sh + 32);
		uint32_t str_idx = rd32_le(sh + 40);
		if (str_idx >= e_shnum) continue;
		const uint8_t *str_sh = buf + e_shoff + (size_t)str_idx * 64U;
		uint64_t str_off = rd64_le(str_sh + 24);
		uint64_t str_sz = rd64_le(str_sh + 32);
		for (uint64_t o = 0; o + 24U <= sym_sz; o += 24U) {
			const uint8_t *sym = buf + sym_off + o;
			uint32_t st_name = rd32_le(sym + 0);
			uint16_t st_shndx = rd16_le(sym + 6);
			uint64_t st_value = rd64_le(sym + 8);
			uint64_t st_size = rd64_le(sym + 16);
			if (st_name < str_sz && st_shndx < e_shnum &&
			    strcmp((const char *)(buf + str_off + st_name), "commit_reg") == 0) {
				const uint8_t *txt = buf + e_shoff + (size_t)st_shndx * 64U;
				commit_off = rd64_le(txt + 24) + st_value;
				commit_size = st_size;
				found_commit = 1;
				break;
			}
		}
	}
	CHECK(found_commit && commit_size >= 0x2000U && commit_off + commit_size <= sz,
	      "real dovi.ko commit_reg symbol extracted cleanly");

	if (found_commit) {
		size_t n_insns = (size_t)(commit_size / 4ULL);
		uint32_t *insns = malloc(n_insns * sizeof(uint32_t));
		for (size_t i = 0; i < n_insns; i++)
			insns[i] = rd32_le(buf + commit_off + i * 4U);
		struct dyn_residual_site rsite = {0};
		int rc = dyn_find_dovi_residual(insns, n_insns, 0xffffffc001000000ULL, &rsite);
		CHECK(rc == 0 && rsite.cbz_off == 0x0a6cU &&
		      rsite.err_off == 0x14f0U && rsite.reg == 8,
		      "dyn_find_dovi_residual matches real jarvis2 dovi.ko (cbz=0xa6c err=0x14f0 w8)");
		free(insns);
	}
	free(buf);
}

int main(void)
{
	test_decoders();
	test_residual_and_aml_resolvers();
	test_real_dovi_ko();
	printf("TOTAL PASS=%d FAIL=%d\n", g_pass, g_fail);
	return g_fail == 0 ? 0 : 1;
}

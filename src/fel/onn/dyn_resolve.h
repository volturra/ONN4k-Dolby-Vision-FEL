/* SPDX-License-Identifier: GPL-2.0-or-later */
/*
 * Dynamic ARM64 instruction-pattern resolver for ONN 4K Pro v2 (S7D / 5.15).
 * Dual-mode: compiles both in kernel space (#ifdef __KERNEL__) and in
 * standalone host C tests (ASan+UBSan against real dovi.ko / synthetic streams).
 *
 * Every resolver fails closed (returns -1) when 0 or ambiguous (>1) matches
 * are found. No hardcoded per-build byte offsets or LTO hashes.
 */
#ifndef _ONN_DVFEL_DYN_RESOLVE_H
#define _ONN_DVFEL_DYN_RESOLVE_H

#ifdef __KERNEL__
#include <linux/types.h>
#include <linux/string.h>
#else
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#endif

#define DYN_LO_ADD    (1U << 0)
#define DYN_LO_LDRB   (1U << 1)
#define DYN_LO_LDR32  (1U << 2)
#define DYN_LO_LDR64  (1U << 3)
#define DYN_LO_STR64  (1U << 4)
#define DYN_LO_ANY_DATA (DYN_LO_ADD | DYN_LO_LDRB | DYN_LO_LDR32 | DYN_LO_LDR64)

struct dyn_residual_site {
	uint32_t cbz_off;
	uint32_t err_off;
	uint8_t  reg;
};

static inline int64_t dyn_sign_extend64(uint64_t val, unsigned int bits)
{
	uint64_t mask, v;
	if (bits == 0U || bits >= 64U)
		return (int64_t)val;
	mask = (1ULL << bits) - 1ULL;
	v = val & mask;
	if ((v & (1ULL << (bits - 1U))) != 0ULL)
		v |= ~mask;
	return (int64_t)v;
}

static inline int dyn_decode_adrp(uint32_t insn, uint64_t pc,
                                  uint64_t *out_page, uint8_t *out_rd)
{
	uint32_t rd;
	uint64_t imm21, off;
	if ((insn & 0x9F000000U) != 0x90000000U)
		return -1;
	rd = insn & 0x1FU;
	if (rd == 31U)
		return -1;
	imm21 = (((uint64_t)(insn >> 5) & 0x7FFFFULL) << 2) |
	        ((uint64_t)(insn >> 29) & 0x3ULL);
	off = (uint64_t)dyn_sign_extend64(imm21, 21U) << 12;
	*out_page = (pc & ~0xFFFULL) + off;
	*out_rd = (uint8_t)rd;
	return 0;
}

static inline int dyn_decode_adrp_pair(uint32_t hi, uint32_t lo, uint64_t hi_pc,
                                       uint64_t *out_addr, uint8_t *out_rd,
                                       unsigned int *out_kind)
{
	uint64_t page = 0, scale = 0;
	uint8_t base_rd = 0;
	unsigned int kind = 0;
	uint32_t rn = (lo >> 5) & 0x1FU;

	if (dyn_decode_adrp(hi, hi_pc, &page, &base_rd) != 0)
		return -1;
	if (rn != base_rd)
		return -1;

	switch (lo & 0xFFC00000U) {
	case 0x91000000U: /* ADD Xd, Xn, #imm12 (sh=0) */
		kind = DYN_LO_ADD;
		scale = 1ULL;
		break;
	case 0x39400000U: /* LDRB Wt, [Xn, #imm12] */
		kind = DYN_LO_LDRB;
		scale = 1ULL;
		break;
	case 0xB9400000U: /* LDR Wt, [Xn, #imm12*4] */
		kind = DYN_LO_LDR32;
		scale = 4ULL;
		break;
	case 0xF9400000U: /* LDR Xt, [Xn, #imm12*8] */
		kind = DYN_LO_LDR64;
		scale = 8ULL;
		break;
	case 0xF9000000U: /* STR Xt, [Xn, #imm12*8] */
		kind = DYN_LO_STR64;
		scale = 8ULL;
		break;
	default:
		return -1;
	}

	*out_addr = page + ((uint64_t)((lo >> 10) & 0xFFFU) * scale);
	*out_rd = (uint8_t)(lo & 0x1FU);
	if (out_kind)
		*out_kind = kind;
	return 0;
}

static inline int dyn_decode_b_bl(uint32_t insn, uint64_t pc,
                                  uint64_t *out_target, int *out_is_bl)
{
	uint64_t off;
	if ((insn & 0x7C000000U) != 0x14000000U)
		return -1;
	off = (uint64_t)dyn_sign_extend64(insn & 0x03FFFFFFU, 26U) << 2;
	*out_target = pc + off;
	if (out_is_bl)
		*out_is_bl = ((insn & 0x80000000U) != 0U) ? 1 : 0;
	return 0;
}

static inline int dyn_decode_cbz_cbnz(uint32_t insn, uint64_t pc,
                                      uint64_t *out_target, uint8_t *out_rt,
                                      int *out_is_nz, int *out_is_64)
{
	uint64_t off;
	if ((insn & 0x7E000000U) != 0x34000000U)
		return -1;
	off = (uint64_t)dyn_sign_extend64((insn >> 5) & 0x7FFFFU, 19U) << 2;
	*out_target = pc + off;
	*out_rt = (uint8_t)(insn & 0x1FU);
	if (out_is_nz)
		*out_is_nz = ((insn & 0x01000000U) != 0U) ? 1 : 0;
	if (out_is_64)
		*out_is_64 = ((insn & 0x80000000U) != 0U) ? 1 : 0;
	return 0;
}

/* Conservative barrier check between adrp and its consuming lo instruction. */
static inline int dyn_breaks_adrp_window(uint32_t insn, uint8_t reg)
{
	uint32_t rd = insn & 0x1FU;
	/* Branches & calls break control flow inside the window. */
	if ((insn & 0x7C000000U) == 0x14000000U || /* B / BL */
	    (insn & 0xFE000000U) == 0xD6000000U || /* BR / BLR / RET */
	    (insn & 0xFF000000U) == 0x54000000U || /* B.cond */
	    (insn & 0x7E000000U) == 0x34000000U || /* CBZ / CBNZ */
	    (insn & 0x7E000000U) == 0x36000000U)   /* TBZ / TBNZ */
		return 1;
	/* Pure HINT/NOP does not modify GPRs. */
	if ((insn & 0xFFFFF01FU) == 0xD503201FU)
		return 0;
	/* Unsigned immediate stores (STR/STRB/STRH 32/64) do not write Rt or Rn. */
	if ((insn & 0x3FC00000U) == 0x39000000U)
		return 0;
	/* Pre/post-indexed single-register load/store modifies base register Rn (and Rt if load). */
	if ((insn & 0x3B200400U) == 0x38000400U) {
		uint32_t rn = (insn >> 5) & 0x1FU;
		if (rn == reg)
			return 1;
		if ((insn & 0x00400000U) != 0U && rd == reg)
			return 1;
		return 0;
	}
	/* Signed/offset STP (without writeback, bits 25:23 == 010) does not write Rt/Rt2/Rn. */
	if ((insn & 0x3BC00000U) == 0x29000000U)
		return 0;
	/* Writeback STP/LDP modifies base register Rn (bits 9:5). */
	if ((insn & 0x3A000000U) == 0x28000000U) {
		uint32_t rn = (insn >> 5) & 0x1FU;
		uint32_t rt2 = (insn >> 10) & 0x1FU;
		if (rn == reg)
			return 1;
		if ((insn & 0x00400000U) != 0U && (rd == reg || rt2 == reg))
			return 1;
		return 0;
	}
	/* Conservative fallback: if rd matches tracked reg, assume overwritten. */
	return (rd == reg) ? 1 : 0;
}

/*
 * Locate the FEL residual rejection check in dovi_s7d_5_15_stb26:commit_reg:
 *   ldr  x<rn>, [x<base>, #0x48]     (0xF9402400 | base<<5 | rn)
 *   ldrb w<rt>, [x<rn>, #0x49d]      (0x39527400 | rn<<5   | rt)
 *   cbz  w<rt>, <err_va>
 * where <err_va> lies inside commit_reg and holds:
 *   mov  w0, #-2                     (0x12800020)
 *   b    <ret_va>
 */
static inline int dyn_find_dovi_residual(const uint32_t *insns, size_t n_insns,
                                         uint64_t fn_va,
                                         struct dyn_residual_site *out)
{
	size_t i, matches = 0U;
	uint64_t fn_end;
	if (!insns || !out || n_insns < 5U || n_insns > 0x10000000U)
		return -1;
	fn_end = fn_va + (uint64_t)n_insns * 4ULL;

	for (i = 0U; i + 2U < n_insns; i++) {
		uint32_t i_ldr = insns[i];
		uint32_t i_ldrb = insns[i + 1U];
		uint32_t i_cbz = insns[i + 2U];
		uint32_t rn, rt;
		uint64_t cbz_pc, err_va = 0, b_tgt = 0;
		uint8_t cbz_rt = 0;
		int is_nz = 0, is_64 = 0, is_bl = 0;
		size_t err_idx;

		if ((i_ldr & 0xFFFFFC00U) != 0xF9402400U)
			continue;
		rn = i_ldr & 0x1FU;
		if (rn == 31U)
			continue;
		if ((i_ldrb & 0xFFFFFC00U) != 0x39527400U ||
		    ((i_ldrb >> 5) & 0x1FU) != rn)
			continue;
		rt = i_ldrb & 0x1FU;
		if (rt == 31U)
			continue;

		cbz_pc = fn_va + (uint64_t)(i + 2U) * 4ULL;
		if (dyn_decode_cbz_cbnz(i_cbz, cbz_pc, &err_va, &cbz_rt,
		                        &is_nz, &is_64) != 0)
			continue;
		if (is_nz != 0 || is_64 != 0 || (uint32_t)cbz_rt != rt)
			continue;
		if (err_va <= cbz_pc || (err_va + 8ULL) > fn_end ||
		    (err_va & 3ULL) != 0ULL)
			continue;

		err_idx = (size_t)((err_va - fn_va) / 4ULL);
		if (insns[err_idx] != 0x12800020U)
			continue;
		if (dyn_decode_b_bl(insns[err_idx + 1U], err_va + 4ULL,
		                    &b_tgt, &is_bl) != 0 || is_bl != 0)
			continue;

		out->cbz_off = (uint32_t)((i + 2U) * 4U);
		out->err_off = (uint32_t)(err_idx * 4U);
		out->reg = (uint8_t)rt;
		matches++;
	}

	return (matches == 1U) ? 0 : -1;
}

static inline int dyn_find_bl_return(const uint32_t *insns, size_t n_insns,
                                     uint64_t fn_va, uint64_t target_va,
                                     uint32_t *out_lr_off)
{
	size_t i, matches = 0U;
	if (!insns || !out_lr_off || n_insns == 0U || target_va == 0ULL)
		return -1;

	for (i = 0U; i < n_insns; i++) {
		uint64_t pc = fn_va + (uint64_t)i * 4ULL;
		uint64_t tgt = 0ULL;
		int is_bl = 0;
		if (dyn_decode_b_bl(insns[i], pc, &tgt, &is_bl) == 0 &&
		    is_bl == 1 && tgt == target_va) {
			*out_lr_off = (uint32_t)((i + 1U) * 4U);
			matches++;
		}
	}
	return (matches == 1U) ? 0 : -1;
}

static inline int dyn_find_unique_adrp_data(const uint32_t *insns, size_t n_insns,
                                            uint64_t fn_va, unsigned int kind_mask,
                                            uint64_t *out_addr)
{
	size_t i, gap;
	uint64_t found_addr = 0ULL;
	int have = 0;
	if (!insns || !out_addr || n_insns < 2U)
		return -1;

	for (i = 0U; i + 1U < n_insns; i++) {
		uint64_t hi_pc = fn_va + (uint64_t)i * 4ULL;
		uint64_t page = 0ULL;
		uint8_t base_rd = 0U;
		if (dyn_decode_adrp(insns[i], hi_pc, &page, &base_rd) != 0)
			continue;
		for (gap = 1U; gap <= 3U && (i + gap) < n_insns; gap++) {
			uint64_t addr = 0ULL;
			uint8_t lo_rd = 0U;
			unsigned int kind = 0U;
			if (dyn_decode_adrp_pair(insns[i], insns[i + gap], hi_pc,
			                         &addr, &lo_rd, &kind) == 0 &&
			    (kind & kind_mask) != 0U) {
				if (addr == 0ULL)
					return -1;
				if (!have) {
					found_addr = addr;
					have = 1;
				} else if (found_addr != addr) {
					return -1;
				}
				break;
			}
			if (dyn_breaks_adrp_window(insns[i + gap], base_rd))
				break;
		}
	}
	if (!have)
		return -1;
	*out_addr = found_addr;
	return 0;
}

static inline int dyn_find_cur_dispbuf2(const uint32_t *insns, size_t n_insns,
                                        uint64_t fn_va, uint64_t *out_addr)
{
	size_t i, gap;
	uint64_t found_addr = 0ULL;
	int have = 0;
	if (!insns || !out_addr || n_insns < 2U)
		return -1;

	for (i = 0U; i + 1U < n_insns; i++) {
		uint64_t hi_pc = fn_va + (uint64_t)i * 4ULL;
		uint64_t page = 0ULL;
		uint8_t base_rd = 0U;
		if (dyn_decode_adrp(insns[i], hi_pc, &page, &base_rd) != 0)
			continue;
		for (gap = 1U; gap <= 3U && (i + gap) < n_insns; gap++) {
			uint64_t addr = 0ULL;
			uint8_t lo_rd = 0U;
			unsigned int kind = 0U;
			if (dyn_decode_adrp_pair(insns[i], insns[i + gap], hi_pc,
			                         &addr, &lo_rd, &kind) == 0 &&
			    kind == DYN_LO_STR64 && lo_rd == 0U) {
				if (addr == 0ULL)
					return -1;
				if (!have) {
					found_addr = addr;
					have = 1;
				} else if (found_addr != addr) {
					return -1;
				}
				break;
			}
			if (dyn_breaks_adrp_window(insns[i + gap], base_rd))
				break;
		}
	}
	if (!have)
		return -1;
	*out_addr = found_addr;
	return 0;
}

static inline int dyn_find_cbnz_w8_sites(const uint32_t *insns, size_t n_insns,
                                         uint64_t fn_va, size_t want_count,
                                         uint32_t *out_offs)
{
	size_t i, count = 0U;
	uint64_t fn_end;
	if (!insns || !out_offs || want_count == 0U || n_insns == 0U || n_insns > 0x10000000U)
		return -1;
	fn_end = fn_va + (uint64_t)n_insns * 4ULL;

	for (i = 0U; i < n_insns; i++) {
		uint64_t pc = fn_va + (uint64_t)i * 4ULL;
		uint64_t tgt = 0ULL;
		uint8_t rt = 0U;
		int is_nz = 0, is_64 = 0;
		if (dyn_decode_cbz_cbnz(insns[i], pc, &tgt, &rt, &is_nz, &is_64) != 0)
			continue;
		if (is_nz == 1 && is_64 == 0 && rt == 8U &&
		    tgt > pc && tgt < fn_end) {
			if (count < want_count)
				out_offs[count] = (uint32_t)(i * 4U);
			count++;
		}
	}
	return (count == want_count) ? 0 : -1;
}

static inline int dyn_find_meta_v2_sites(const uint32_t *insns, size_t n_insns,
                                         uint64_t fn_va,
                                         uint32_t *out_el_enable_off,
                                         uint32_t *out_meta_off)
{
	size_t i, meta_matches = 0U, enable_matches = 0U;
	(void)fn_va;
	if (!insns || !out_el_enable_off || !out_meta_off || n_insns < 5U)
		return -1;

	for (i = 0U; i < n_insns; i++) {
		if (insns[i] == 0x12001F48U) { /* and w8, w26, #0xff */
			if (i < 3U)
				return -1;
			*out_meta_off = (uint32_t)((i - 3U) * 4U);
			meta_matches++;
		}
		/* cmp w8, #0 preceded within 1..2 insns by ldrb w8, [x*, #*] and followed by b.eq */
		if (i >= 1U && i + 1U < n_insns &&
		    insns[i] == 0x7100011FU &&
		    (insns[i + 1U] & 0xFF00001FU) == 0x54000000U) {
			int has_ldrb = ((insns[i - 1U] & 0xFFC0001FU) == 0x39400008U);
			if (!has_ldrb && i >= 2U)
				has_ldrb = ((insns[i - 2U] & 0xFFC0001FU) == 0x39400008U);
			if (has_ldrb) {
				*out_el_enable_off = (uint32_t)(i * 4U);
				enable_matches++;
			}
		}
	}
	return (meta_matches == 1U && enable_matches == 1U) ? 0 : -1;
}

#endif /* _ONN_DVFEL_DYN_RESOLVE_H */

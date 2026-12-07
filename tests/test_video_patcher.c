/*
 * Host unit & adversarial test suite for src/patcher/video_patcher.c.
 *
 * Tests synthetic ELF32 ARM shared libraries (stock/patched transitions, T3 BEQ.W
 * encoding across varying backward distances, malformed ELF rejection, missing or
 * ambiguous symbol/pattern rejection, symlink/O_EXCL/I/O safety, CLI errors) plus
 * optional integration verification against real pulled device binaries.
 */

#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static int g_pass = 0;
static int g_fail = 0;
static const char *g_patcher = NULL;
static char g_tmpdir[256];

#define OK(msg) do { g_pass++; printf("[PASS] %s\n", (msg)); } while (0)
#define FAIL(msg) do { g_fail++; printf("[FAIL] %s\n", (msg)); } while (0)
#define CHECK(cond, msg) do { if (cond) OK(msg); else FAIL(msg); } while (0)

static void wr16(uint8_t *p, uint16_t v) {
	p[0] = (uint8_t)(v & 0xFFU);
	p[1] = (uint8_t)((v >> 8) & 0xFFU);
}

static void wr32(uint8_t *p, uint32_t v) {
	p[0] = (uint8_t)(v & 0xFFU);
	p[1] = (uint8_t)((v >> 8) & 0xFFU);
	p[2] = (uint8_t)((v >> 16) & 0xFFU);
	p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static uint16_t rd16(const uint8_t *p) {
	return (uint16_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8));
}

struct run_res {
	int  rc;
	char out[512];
};

static struct run_res run_vp(const char *arg1, const char *arg2, const char *arg3) {
	struct run_res res;
	memset(&res, 0, sizeof(res));
	int pipefd[2];
	if (pipe(pipefd) != 0) {
		res.rc = -1;
		return res;
	}
	pid_t pid = fork();
	if (pid == 0) {
		dup2(pipefd[1], STDOUT_FILENO);
		int devnull = open("/dev/null", O_WRONLY);
		if (devnull >= 0) {
			dup2(devnull, STDERR_FILENO);
			close(devnull);
		}
		close(pipefd[0]);
		close(pipefd[1]);
		if (arg3 != NULL) {
			execl(g_patcher, g_patcher, arg1, arg2, arg3, (char *)NULL);
		} else if (arg2 != NULL) {
			execl(g_patcher, g_patcher, arg1, arg2, (char *)NULL);
		} else if (arg1 != NULL) {
			execl(g_patcher, g_patcher, arg1, (char *)NULL);
		} else {
			execl(g_patcher, g_patcher, (char *)NULL);
		}
		_exit(127);
	}
	close(pipefd[1]);
	size_t off = 0;
	while (off + 1 < sizeof(res.out)) {
		ssize_t n = read(pipefd[0], res.out + off, sizeof(res.out) - 1 - off);
		if (n <= 0) break;
		off += (size_t)n;
	}
	res.out[off] = '\0';
	while (off > 0 && (res.out[off - 1] == '\n' || res.out[off - 1] == '\r')) {
		res.out[--off] = '\0';
	}
	close(pipefd[0]);
	int st = 0;
	waitpid(pid, &st, 0);
	res.rc = WIFEXITED(st) ? WEXITSTATUS(st) : -1;
	return res;
}

static int write_file(const char *path, const uint8_t *buf, size_t len) {
	unlink(path);
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (fd < 0) return -1;
	size_t off = 0;
	while (off < len) {
		ssize_t n = write(fd, buf + off, len - off);
		if (n <= 0) {
			close(fd);
			return -1;
		}
		off += (size_t)n;
	}
	close(fd);
	return 0;
}

static uint8_t *read_file_all(const char *path, size_t *out_len) {
	int fd = open(path, O_RDONLY);
	if (fd < 0) return NULL;
	struct stat st;
	if (fstat(fd, &st) != 0 || st.st_size <= 0) {
		close(fd);
		return NULL;
	}
	uint8_t *buf = malloc((size_t)st.st_size);
	if (!buf) {
		close(fd);
		return NULL;
	}
	size_t off = 0;
	while (off < (size_t)st.st_size) {
		ssize_t n = read(fd, buf + off, (size_t)st.st_size - off);
		if (n <= 0) {
			free(buf);
			close(fd);
			return NULL;
		}
		off += (size_t)n;
	}
	close(fd);
	*out_len = (size_t)st.st_size;
	return buf;
}

static int count_diff_bytes(const char *p1, const char *p2) {
	size_t l1 = 0, l2 = 0;
	uint8_t *b1 = read_file_all(p1, &l1);
	uint8_t *b2 = read_file_all(p2, &l2);
	int diffs = -1;
	if (b1 && b2 && l1 == l2) {
		diffs = 0;
		for (size_t i = 0; i < l1; i++) {
			if (b1[i] != b2[i]) diffs++;
		}
	}
	free(b1);
	free(b2);
	return diffs;
}

/*
 * Build a minimal valid ELF32 ARM ET_DYN shared library in `buf` (size 0x4000):
 * - 1 PT_LOAD RX covering [0x0000 .. 0x3000)
 * - Code at 0x1000..0x2000 (vaddr == offset == 0x1000)
 * - .dynsym at 0x2000 (2 entries: STN_UNDEF + target func)
 * - .dynstr at 0x2200
 * - 4 section headers at 0x3000 ([0] NULL, [1] .dynsym, [2] .dynstr, [3] .text)
 */
#define SYNTH_SIZE       0x4000U
#define SYNTH_CODE_OFF   0x1000U
#define SYNTH_DYNSYM_OFF 0x2000U
#define SYNTH_DYNSTR_OFF 0x2200U
#define SYNTH_SHOFF      0x3000U

static void build_synth_so(uint8_t *buf, const char *sym_name,
                           uint32_t func_off, uint32_t func_size,
                           int thumb_bit, int add_dup_sym) {
	memset(buf, 0, SYNTH_SIZE);
	/* ELF32 header */
	buf[0] = 0x7f; buf[1] = 'E'; buf[2] = 'L'; buf[3] = 'F';
	buf[4] = 1; /* ELFCLASS32 */
	buf[5] = 1; /* ELFDATA2LSB */
	buf[6] = 1; /* EV_CURRENT */
	wr16(buf + 16, 3);  /* ET_DYN */
	wr16(buf + 18, 40); /* EM_ARM */
	wr32(buf + 20, 1);  /* EV_CURRENT */
	wr32(buf + 28, 52); /* e_phoff */
	wr32(buf + 32, SYNTH_SHOFF); /* e_shoff */
	wr16(buf + 40, 52); /* e_ehsize */
	wr16(buf + 42, 32); /* e_phentsize */
	wr16(buf + 44, 1);  /* e_phnum */
	wr16(buf + 46, 40); /* e_shentsize */
	wr16(buf + 48, 4);  /* e_shnum */

	/* PT_LOAD RX covering [0..0x3000) */
	uint8_t *ph = buf + 52;
	wr32(ph + 0, 1);      /* PT_LOAD */
	wr32(ph + 4, 0);      /* p_offset */
	wr32(ph + 8, 0);      /* p_vaddr */
	wr32(ph + 12, 0);     /* p_paddr */
	wr32(ph + 16, 0x3000);/* p_filesz */
	wr32(ph + 20, 0x3000);/* p_memsz */
	wr32(ph + 24, 5);     /* PF_R | PF_X */
	wr32(ph + 28, 0x1000);

	/* .dynstr: \0 + sym_name + \0 */
	size_t slen = strlen(sym_name);
	memcpy(buf + SYNTH_DYNSTR_OFF + 1U, sym_name, slen + 1U);

	/* .dynsym */
	uint32_t st_val = func_off | (thumb_bit ? 1U : 0U);
	uint8_t *sym1 = buf + SYNTH_DYNSYM_OFF + 16U;
	wr32(sym1 + 0, 1);         /* st_name */
	wr32(sym1 + 4, st_val);    /* st_value */
	wr32(sym1 + 8, func_size); /* st_size */
	sym1[12] = 0x12;           /* STB_GLOBAL | STT_FUNC */
	wr16(sym1 + 14, 3);        /* .text */
	uint32_t dynsym_cnt = 2U;
	if (add_dup_sym) {
		uint8_t *sym2 = buf + SYNTH_DYNSYM_OFF + 32U;
		memcpy(sym2, sym1, 16U);
		dynsym_cnt = 3U;
	}

	/* Section headers */
	uint8_t *sh1 = buf + SYNTH_SHOFF + 1U * 40U; /* .dynsym */
	wr32(sh1 + 4, 11);               /* SHT_DYNSYM */
	wr32(sh1 + 16, SYNTH_DYNSYM_OFF);
	wr32(sh1 + 20, dynsym_cnt * 16U);
	wr32(sh1 + 24, 2);               /* sh_link = .dynstr */
	wr32(sh1 + 36, 16);              /* sh_entsize */

	uint8_t *sh2 = buf + SYNTH_SHOFF + 2U * 40U; /* .dynstr */
	wr32(sh2 + 4, 3);                /* SHT_STRTAB */
	wr32(sh2 + 16, SYNTH_DYNSTR_OFF);
	wr32(sh2 + 20, (uint32_t)(slen + 2U));

	uint8_t *sh3 = buf + SYNTH_SHOFF + 3U * 40U; /* .text */
	wr32(sh3 + 4, 1);                /* SHT_PROGBITS */
	wr32(sh3 + 8, 6);                /* SHF_ALLOC | SHF_EXECINSTR */
	wr32(sh3 + 12, SYNTH_CODE_OFF);
	wr32(sh3 + 16, SYNTH_CODE_OFF);
	wr32(sh3 + 20, 0x1000U);
}

static void populate_dvp7_func(uint8_t *code, uint16_t imm_low_hw2, uint16_t add_hw2,
                               int include_8005, int include_8008) {
	/* Fill with Thumb NOPs (0xBF00) across the full 0x200 function body */
	for (uint32_t i = 0; i < 0x200U; i += 2U) wr16(code + i, 0xBF00U);
	/* movw r10, #0x8004/7 at +0x10 */
	wr16(code + 0x10, 0xF248U);
	wr16(code + 0x12, imm_low_hw2);
	/* mov r4, r0 (2B) at +0x14 */
	wr16(code + 0x14, 0x4604U);
	/* add.w r0, r10, #imm8 at +0x16 */
	wr16(code + 0x16, 0xF10AU);
	wr16(code + 0x18, add_hw2);
	if (include_8005) {
		/* movw r0, #0x8005 at +0x20 */
		wr16(code + 0x20, 0xF248U);
		wr16(code + 0x22, 0x0005U);
	}
	if (include_8008) {
		/* movw r1, #0x8008 at +0x160 (>256B, <512B like real binary!) */
		wr16(code + 0x160, 0xF248U);
		wr16(code + 0x162, 0x0108U);
	}
}

/* Write stock VC-1 JsonValueToCodecsMap pattern at `code + off_cont`. */
static void populate_vc1_func(uint8_t *code, uint32_t off_cont, uint32_t br_gap,
                              uint32_t fwd_delta, int include_add, int include_t1_beq) {
	for (uint32_t i = 0; i < 0x400U; i += 2U) wr16(code + i, 0xBF00U);
	/* cont anchor: CMP.W r10, #0xf */
	wr16(code + off_cont + 0x00U, 0xF1BAU);
	wr16(code + off_cont + 0x02U, 0x0F0FU);
	if (include_add) {
		wr16(code + off_cont + 0x08U, 0xF10AU);
		wr16(code + off_cont + 0x0AU, 0x0A01U);
	}
	/* CMP.W r10, #0x11 */
	wr16(code + off_cont + 0x10U, 0xF1BAU);
	wr16(code + off_cont + 0x12U, 0x0F11U);

	uint32_t b_off = off_cont + br_gap;
	wr16(code + b_off, 0x2900U); /* CMP r1, #0 */
	/* Stock forward BEQ.W +fwd_delta (assume < 2048 so s=0, j1=0, j2=0, imm6=0) */
	uint16_t imm11 = (uint16_t)(fwd_delta >> 1);
	wr16(code + b_off + 2U, 0xF000U);
	wr16(code + b_off + 4U, (uint16_t)(0x8000U | (imm11 & 0x7FFU)));

	if (include_t1_beq) {
		uint32_t cmp0_off = b_off + 12U;
		wr16(code + cmp0_off, 0x2800U); /* CMP r0, #0 */
		int32_t t1_delta = (int32_t)off_cont - (int32_t)(cmp0_off + 2U + 4U);
		int8_t imm8 = (int8_t)(t1_delta / 2);
		wr16(code + cmp0_off + 2U, (uint16_t)(0xD000U | ((uint8_t)imm8)));
	}
}

static const char *SYM_DVP7 =
    "_ZN7android15C2VdecComponent8IntfImpl18onDvheDeclareParamEv";
static const char *SYM_VC1 =
    "_ZN7android17C2VdecCodecConfig20JsonValueToCodecsMapERN4Json5ValueE";

static void test_dvp7_synthetic(void) {
	uint8_t buf[SYNTH_SIZE];
	char in_p[300], out_p[300];
	snprintf(in_p, sizeof(in_p), "%s/dvp7_stock.so", g_tmpdir);
	snprintf(out_p, sizeof(out_p), "%s/dvp7_patched.so", g_tmpdir);

	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 1, 0);
	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 1, 1);
	write_file(in_p, buf, SYNTH_SIZE);

	struct run_res r = run_vp("check-dvp7", in_p, NULL);
	CHECK(r.rc == 0 && strcmp(r.out, "stock") == 0, "dvp7 synthetic stock check returns stock");

	unlink(out_p);
	r = run_vp("patch-dvp7", in_p, out_p);
	CHECK(r.rc == 0, "dvp7 synthetic patch succeeds");
	CHECK(count_diff_bytes(in_p, out_p) == 2, "dvp7 synthetic patch alters exactly 2 bytes");

	r = run_vp("check-dvp7", out_p, NULL);
	CHECK(r.rc == 0 && strcmp(r.out, "patched") == 0, "dvp7 synthetic post-patch check returns patched");

	char out2_p[300];
	snprintf(out2_p, sizeof(out2_p), "%s/dvp7_repatch.so", g_tmpdir);
	unlink(out2_p);
	r = run_vp("patch-dvp7", out_p, out2_p);
	CHECK(r.rc == 3 && access(out2_p, F_OK) != 0, "dvp7 repatch returns exit 3 and writes no output");

	/* Half-patched / missing corroboration negative cases */
	char bad_p[300];
	snprintf(bad_p, sizeof(bad_p), "%s/dvp7_bad.so", g_tmpdir);
	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A07U, 0x0004U, 1, 1);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", bad_p, NULL).rc == 1, "dvp7 rejects half-patched (0x8007 + add #4)");

	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 1, 0);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", bad_p, NULL).rc == 1, "dvp7 rejects missing 0x8008 corroboration");

	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 0, 1);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", bad_p, NULL).rc == 1, "dvp7 rejects missing 0x8005 corroboration");

	/* Ambiguous 2 matches inside larger function */
	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x500U, 1, 0);
	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 1, 1);
	populate_dvp7_func(buf + SYNTH_CODE_OFF + 0x200U, 0x0A04U, 0x0004U, 1, 1);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", bad_p, NULL).rc == 1, "dvp7 rejects ambiguous multiple sites");
}

static void test_vc1_synthetic(void) {
	uint8_t buf[SYNTH_SIZE];
	char in_p[300], out_p[300], bad_p[300];
	snprintf(in_p, sizeof(in_p), "%s/vc1_stock.so", g_tmpdir);
	snprintf(out_p, sizeof(out_p), "%s/vc1_patched.so", g_tmpdir);
	snprintf(bad_p, sizeof(bad_p), "%s/vc1_bad.so", g_tmpdir);

	/* Standard offset match (gap=0x34 like real binary) */
	build_synth_so(buf, SYM_VC1, SYNTH_CODE_OFF, 0x500U, 1, 0);
	populate_vc1_func(buf + SYNTH_CODE_OFF, 0x20U, 0x34U, 0x100U, 1, 1);
	write_file(in_p, buf, SYNTH_SIZE);

	struct run_res r = run_vp("check-vc1", in_p, NULL);
	CHECK(r.rc == 0 && strcmp(r.out, "stock") == 0, "vc1 synthetic stock check returns stock");

	unlink(out_p);
	r = run_vp("patch-vc1", in_p, out_p);
	CHECK(r.rc == 0 && count_diff_bytes(in_p, out_p) == 4, "vc1 synthetic patch changes 4 bytes");
	r = run_vp("check-vc1", out_p, NULL);
	CHECK(r.rc == 0 && strcmp(r.out, "patched") == 0, "vc1 synthetic post-patch check returns patched");

	/* Larger backward displacement (gap=0x70) */
	snprintf(in_p, sizeof(in_p), "%s/vc1_gap70.so", g_tmpdir);
	snprintf(out_p, sizeof(out_p), "%s/vc1_gap70_p.so", g_tmpdir);
	populate_vc1_func(buf + SYNTH_CODE_OFF, 0x40U, 0x70U, 0x180U, 1, 1);
	write_file(in_p, buf, SYNTH_SIZE);
	unlink(out_p);
	r = run_vp("patch-vc1", in_p, out_p);
	CHECK(r.rc == 0 && strcmp(run_vp("check-vc1", out_p, NULL).out, "patched") == 0,
	      "vc1 encodes and round-trip verifies larger backward displacement");

	/* Already patched -> rc=3 */
	snprintf(bad_p, sizeof(bad_p), "%s/vc1_repatch.so", g_tmpdir);
	unlink(bad_p);
	r = run_vp("patch-vc1", out_p, bad_p);
	CHECK(r.rc == 3 && access(bad_p, F_OK) != 0, "vc1 repatch returns exit 3 and writes no output");

	/* Missing ADD.W r10, #1 */
	build_synth_so(buf, SYM_VC1, SYNTH_CODE_OFF, 0x500U, 1, 0);
	populate_vc1_func(buf + SYNTH_CODE_OFF, 0x20U, 0x34U, 0x100U, 0, 1);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-vc1", bad_p, NULL).rc == 1, "vc1 rejects missing ADD.W r10,#1");

	/* Missing Thumb-1 BEQ continue corroboration */
	populate_vc1_func(buf + SYNTH_CODE_OFF, 0x20U, 0x34U, 0x100U, 1, 0);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-vc1", bad_p, NULL).rc == 1, "vc1 rejects missing Thumb-1 BEQ continue");

	/* Branch target outside function bounds */
	populate_vc1_func(buf + SYNTH_CODE_OFF, 0x20U, 0x34U, 0x600U, 1, 1);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-vc1", bad_p, NULL).rc == 1, "vc1 rejects out-of-function branch target");

	/* Trivial short forward branch (<= br_va + 16) rejected as stock */
	populate_vc1_func(buf + SYNTH_CODE_OFF, 0x20U, 0x34U, 4U, 1, 1);
	write_file(bad_p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-vc1", bad_p, NULL).rc == 1, "vc1 rejects trivial short forward branch");
}

static void test_elf_and_io_adversarial(void) {
	uint8_t buf[SYNTH_SIZE];
	char p[300], out_p[300];
	snprintf(p, sizeof(p), "%s/adv.so", g_tmpdir);
	snprintf(out_p, sizeof(out_p), "%s/adv_out.so", g_tmpdir);

	/* Truncated files */
	write_file(p, (const uint8_t *)"", 0);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects 0-byte file");
	write_file(p, (const uint8_t *)"\x7f" "ELF123", 7);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects truncated 7-byte file");

	/* Bad ELF fields */
	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 1, 0);
	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 1, 1);
	buf[0] = 'X';
	write_file(p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects bad ELF magic");

	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 1, 0);
	buf[4] = 2; /* ELF64 */
	write_file(p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects ELF64");

	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 1, 0);
	wr16(buf + 18, 3); /* EM_386 */
	write_file(p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects EM_386");

	/* Corrupt sh_link / duplicate sym / non-Thumb sym / zero st_size */
	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 0, 0); /* thumb_bit=0 */
	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 1, 1);
	write_file(p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects non-Thumb symbol (st_value even)");

	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 1, 1); /* duplicate sym */
	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 1, 1);
	write_file(p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects duplicate .dynsym entry");

	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 1, 0);
	wr32(buf + SYNTH_SHOFF + 40U + 24U, 99U); /* bad sh_link */
	write_file(p, buf, SYNTH_SIZE);
	CHECK(run_vp("check-dvp7", p, NULL).rc == 1, "rejects out-of-range sh_link");

	/* Valid input for I/O checks */
	build_synth_so(buf, SYM_DVP7, SYNTH_CODE_OFF, 0x200U, 1, 0);
	populate_dvp7_func(buf + SYNTH_CODE_OFF, 0x0A04U, 0x0004U, 1, 1);
	write_file(p, buf, SYNTH_SIZE);

	CHECK(run_vp("patch-dvp7", p, p).rc == 1, "rejects identical input and output path");

	/* Existing output refused (O_EXCL) */
	write_file(out_p, (const uint8_t *)"KEEP", 4);
	CHECK(run_vp("patch-dvp7", p, out_p).rc == 5, "refuses overwriting existing output (O_EXCL)");
	size_t kl = 0;
	uint8_t *kb = read_file_all(out_p, &kl);
	CHECK(kb && kl == 4 && memcmp(kb, "KEEP", 4) == 0, "existing output contents preserved");
	free(kb);

	/* Symlink output refused (O_NOFOLLOW/O_EXCL) */
	char link_p[300], secret_p[300];
	snprintf(secret_p, sizeof(secret_p), "%s/secret", g_tmpdir);
	snprintf(link_p, sizeof(link_p), "%s/link.so", g_tmpdir);
	write_file(secret_p, (const uint8_t *)"SECRET", 6);
	unlink(link_p);
	if (symlink(secret_p, link_p) == 0) {
		CHECK(run_vp("patch-dvp7", p, link_p).rc == 5, "refuses symlink output path");
		kb = read_file_all(secret_p, &kl);
		CHECK(kb && kl == 6 && memcmp(kb, "SECRET", 6) == 0, "symlink target untouched");
		free(kb);
	}

	/* CLI usage errors */
	CHECK(run_vp(NULL, NULL, NULL).rc == 2, "usage: no args -> exit 2");
	CHECK(run_vp("bad-cmd", p, NULL).rc == 2, "usage: unknown subcommand -> exit 2");
	CHECK(run_vp("check-dvp7", NULL, NULL).rc == 2, "usage: missing arg -> exit 2");
}

static void test_real_device_libs(void) {
	const char *real_vdec  = getenv("REAL_VDEC_SO");
	const char *real_store = getenv("REAL_STORE_SO");
	if (real_vdec && real_vdec[0] != '\0') {
		char out_p[300], out2_p[300];
		snprintf(out_p, sizeof(out_p), "%s/real_vdec_patched.so", g_tmpdir);
		snprintf(out2_p, sizeof(out2_p), "%s/real_vdec_repatch.so", g_tmpdir);
		unlink(out_p);
		unlink(out2_p);
		struct run_res r = run_vp("check-dvp7", real_vdec, NULL);
		CHECK(r.rc == 0 && strcmp(r.out, "stock") == 0, "real vdec .so checks as stock");
		r = run_vp("patch-dvp7", real_vdec, out_p);
		CHECK(r.rc == 0 && count_diff_bytes(real_vdec, out_p) == 2, "real vdec .so patches with exact 2-byte diff");
		r = run_vp("check-dvp7", out_p, NULL);
		CHECK(r.rc == 0 && strcmp(r.out, "patched") == 0, "real vdec patched .so checks as patched");
		r = run_vp("patch-dvp7", out_p, out2_p);
		CHECK(r.rc == 3 && access(out2_p, F_OK) != 0, "real vdec patched .so repatch returns 3");
		(void)rd16;
	}
	if (real_store && real_store[0] != '\0') {
		char out_p[300], out2_p[300];
		snprintf(out_p, sizeof(out_p), "%s/real_store_patched.so", g_tmpdir);
		snprintf(out2_p, sizeof(out2_p), "%s/real_store_repatch.so", g_tmpdir);
		unlink(out_p);
		unlink(out2_p);
		struct run_res r = run_vp("check-vc1", real_store, NULL);
		CHECK(r.rc == 0 && strcmp(r.out, "stock") == 0, "real store .so checks as stock");
		r = run_vp("patch-vc1", real_store, out_p);
		CHECK(r.rc == 0 && count_diff_bytes(real_store, out_p) == 4, "real store .so patches with exact 4-byte diff");
		r = run_vp("check-vc1", out_p, NULL);
		CHECK(r.rc == 0 && strcmp(r.out, "patched") == 0, "real store patched .so checks as patched");
		r = run_vp("patch-vc1", out_p, out2_p);
		CHECK(r.rc == 3 && access(out2_p, F_OK) != 0, "real store patched .so repatch returns 3");
	}
}

int main(int argc, char **argv) {
	if (argc != 3) {
		fprintf(stderr, "usage: %s <video_patcher_host> <tmpdir>\n", argv[0]);
		return 2;
	}
	g_patcher = argv[1];
	snprintf(g_tmpdir, sizeof(g_tmpdir), "%s", argv[2]);

	test_dvp7_synthetic();
	test_vc1_synthetic();
	test_elf_and_io_adversarial();
	test_real_device_libs();

	printf("TOTAL PASS=%d FAIL=%d\n", g_pass, g_fail);
	return g_fail == 0 ? 0 : 1;
}

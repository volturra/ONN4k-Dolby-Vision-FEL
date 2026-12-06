/*
 * On-device ELF binary patcher & validator for onn 4K Pro Dolby Vision FEL
 * gated video features (opt-in DV Profile 7 & HW 1080p60 VC-1).
 *
 * Subcommands:
 *   check-dvp7 <libcodec2_aml_video_decoder.so>   Validate ("stock" or "patched")
 *   patch-dvp7 <in.so> <out.so>                   Patch to advertise DV Profile 7 (0x8007)
 *   check-vc1  <libvendor_c2componentstore.so>    Validate ("stock" or "patched")
 *   patch-vc1  <in.so> <out.so>                   Patch JsonValueToCodecsMap early-return for VC-1
 *
 * Exit codes:
 *   0  success
 *   1  validation / input read / incompatibility error
 *   2  CLI usage error
 *   3  input binary is already patched (patch-* creates no output)
 *   5  output file write error
 *
 * Dual build:
 *   - Android ARMv7 static binary: compile with -DPATCHER_NOSTDLIB -nostdlib -static
 *   - Host test/ASan/UBSan binary: compile normally against host libc
 */

#include <stddef.h>
#include <stdint.h>

#define MAX_FILE_SIZE        (32U * 1024U * 1024U)
#define MAX_PT_LOAD          32U
#define MAX_PHNUM            256U
#define MAX_SHNUM            4096U

#define FILE_MODE_CREATE     0600U
#define FILE_MODE_FINAL      0644U

#define EXIT_OK              0
#define EXIT_ERR             1
#define EXIT_USAGE           2
#define EXIT_ALREADY_PATCHED 3
#define EXIT_WRITE_ERR       5

/* ELF32 constants */
#define ELF_CLASS_32         1U
#define ELF_DATA_LSB         1U
#define ELF_VER_CURRENT      1U
#define ELF_ET_DYN           3U
#define ELF_EM_ARM           40U
#define ELF_PT_LOAD          1U
#define ELF_PF_X             1U
#define ELF_PF_R             4U
#define ELF_SHT_STRTAB       3U
#define ELF_SHT_DYNSYM       11U
#define ELF_SHN_UNDEF        0U
#define ELF_SHN_LORESERVE    0xFF00U
#define ELF_STT_MASK         0x0FU
#define ELF_STT_FUNC         2U

#define ELF32_EHDR_SIZE      52U
#define ELF32_PHDR_SIZE      32U
#define ELF32_SHDR_SIZE      40U
#define ELF32_SYM_SIZE       16U

/* Patch state classification */
#define STATE_NONE           0
#define STATE_STOCK          1
#define STATE_PATCHED        2

/* Target C++ symbol names (.dynsym) */
static const char SYM_DVHE_DECLARE[] =
    "_ZN7android15C2VdecComponent8IntfImpl18onDvheDeclareParamEv";
static const char SYM_JSON_TO_MAP[] =
    "_ZN7android17C2VdecCodecConfig20JsonValueToCodecsMapERN4Json5ValueE";

/* =========================================================================
 * Platform / Syscall Abstraction
 * ========================================================================= */

#if defined(PATCHER_NOSTDLIB)

#if !defined(__arm__)
#error "PATCHER_NOSTDLIB only supports ARMv7 Linux EABI"
#endif

#define SYS_read        3
#define SYS_write       4
#define SYS_close       6
#define SYS_munmap      91
#define SYS_fchmod      94
#define SYS_mmap2       192
#define SYS_fstat64     197
#define SYS_exit_group  248
#define SYS_openat      322
#define SYS_unlinkat    328

#define AT_FDCWD        (-100)
#define O_RDONLY        00000000
#define O_WRONLY        00000001
#define O_CREAT         00000100
#define O_EXCL          00000200
#define O_NOCTTY        00000400
#define O_NONBLOCK      00004000
#define O_NOFOLLOW      00100000 /* ARM32 Linux O_NOFOLLOW */
#define O_CLOEXEC       02000000

#define PROT_READ       1
#define PROT_WRITE      2
#define MAP_PRIVATE     0x02
#define MAP_ANONYMOUS   0x20

#define S_IFMT          0170000U
#define S_IFREG         0100000U

#define EINTR           4
#define MMAP_ERR_MIN    0xFFFFF001U

/* Linux ARM32 EABI struct stat64 */
struct arm_stat64 {
	uint64_t st_dev;
	uint8_t  __pad0[4];
	uint32_t __st_ino;
	uint32_t st_mode;
	uint32_t st_nlink;
	uint32_t st_uid;
	uint32_t st_gid;
	uint64_t st_rdev;
	uint8_t  __pad3[4];
	uint32_t __pad_align;
	int64_t  st_size;
	uint32_t st_blksize;
	uint32_t __pad_blocks;
	uint64_t st_blocks;
	uint32_t st_atime_sec;
	uint32_t st_atime_nsec;
	uint32_t st_mtime_sec;
	uint32_t st_mtime_nsec;
	uint32_t st_ctime_sec;
	uint32_t st_ctime_nsec;
	uint64_t st_ino;
};

_Static_assert(sizeof(struct arm_stat64) == 104U, "arm_stat64 size mismatch");
_Static_assert(offsetof(struct arm_stat64, st_mode) == 16U, "arm_stat64 st_mode offset");
_Static_assert(offsetof(struct arm_stat64, st_size) == 48U, "arm_stat64 st_size offset");

static inline int32_t arm_syscall1(int32_t nr, int32_t a0) {
	register int32_t r7 __asm__("r7") = nr;
	register int32_t r0 __asm__("r0") = a0;
	__asm__ volatile("svc #0" : "+r"(r0) : "r"(r7) : "memory");
	return r0;
}

static inline int32_t arm_syscall2(int32_t nr, int32_t a0, int32_t a1) {
	register int32_t r7 __asm__("r7") = nr;
	register int32_t r0 __asm__("r0") = a0;
	register int32_t r1 __asm__("r1") = a1;
	__asm__ volatile("svc #0" : "+r"(r0) : "r"(r7), "r"(r1) : "memory");
	return r0;
}

static inline int32_t arm_syscall3(int32_t nr, int32_t a0, int32_t a1, int32_t a2) {
	register int32_t r7 __asm__("r7") = nr;
	register int32_t r0 __asm__("r0") = a0;
	register int32_t r1 __asm__("r1") = a1;
	register int32_t r2 __asm__("r2") = a2;
	__asm__ volatile("svc #0" : "+r"(r0) : "r"(r7), "r"(r1), "r"(r2) : "memory");
	return r0;
}

static inline int32_t arm_syscall4(int32_t nr, int32_t a0, int32_t a1, int32_t a2, int32_t a3) {
	register int32_t r7 __asm__("r7") = nr;
	register int32_t r0 __asm__("r0") = a0;
	register int32_t r1 __asm__("r1") = a1;
	register int32_t r2 __asm__("r2") = a2;
	register int32_t r3 __asm__("r3") = a3;
	__asm__ volatile("svc #0" : "+r"(r0) : "r"(r7), "r"(r1), "r"(r2), "r"(r3) : "memory");
	return r0;
}

static inline int32_t arm_syscall6(int32_t nr, int32_t a0, int32_t a1, int32_t a2,
                                   int32_t a3, int32_t a4, int32_t a5) {
	register int32_t r7 __asm__("r7") = nr;
	register int32_t r0 __asm__("r0") = a0;
	register int32_t r1 __asm__("r1") = a1;
	register int32_t r2 __asm__("r2") = a2;
	register int32_t r3 __asm__("r3") = a3;
	register int32_t r4 __asm__("r4") = a4;
	register int32_t r5 __asm__("r5") = a5;
	__asm__ volatile("svc #0"
	                 : "+r"(r0)
	                 : "r"(r7), "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5)
	                 : "memory");
	return r0;
}

#define RETRY_EINTR(expr) ({ int32_t _r; do { _r = (expr); } while (_r == -EINTR); _r; })

static int32_t sys_open_ro(const char *path) {
	return RETRY_EINTR(arm_syscall4(SYS_openat, AT_FDCWD, (int32_t)(uintptr_t)path,
	                                O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC, 0));
}

static int32_t sys_open_wo_excl(const char *path, uint32_t mode) {
	return RETRY_EINTR(arm_syscall4(SYS_openat, AT_FDCWD, (int32_t)(uintptr_t)path,
	                                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
	                                (int32_t)mode));
}

static int32_t sys_read(int32_t fd, void *buf, size_t len) {
	return RETRY_EINTR(arm_syscall3(SYS_read, fd, (int32_t)(uintptr_t)buf, (int32_t)len));
}

static int32_t sys_write(int32_t fd, const void *buf, size_t len) {
	return RETRY_EINTR(arm_syscall3(SYS_write, fd, (int32_t)(uintptr_t)buf, (int32_t)len));
}

static int32_t sys_close(int32_t fd) {
	return arm_syscall1(SYS_close, fd);
}

static int32_t sys_fchmod(int32_t fd, uint32_t mode) {
	return RETRY_EINTR(arm_syscall2(SYS_fchmod, fd, (int32_t)mode));
}

static void sys_unlink(const char *path) {
	(void)arm_syscall3(SYS_unlinkat, AT_FDCWD, (int32_t)(uintptr_t)path, 0);
}

static int sys_fstat_reg_size(int32_t fd, uint64_t *size) {
	struct arm_stat64 st;
	if (arm_syscall2(SYS_fstat64, fd, (int32_t)(uintptr_t)&st) < 0) {
		return -1;
	}
	if ((st.st_mode & S_IFMT) != S_IFREG || st.st_size < 0) {
		return -1;
	}
	*size = (uint64_t)st.st_size;
	return 0;
}

static uint8_t *sys_alloc_buf(size_t size) {
	int32_t r = arm_syscall6(SYS_mmap2, 0, (int32_t)size,
	                         PROT_READ | PROT_WRITE,
	                         MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if ((uint32_t)r >= MMAP_ERR_MIN) {
		return NULL;
	}
	return (uint8_t *)(uintptr_t)(uint32_t)r;
}

static void sys_free_buf(uint8_t *buf, size_t size) {
	if (buf != NULL && size > 0) {
		(void)arm_syscall2(SYS_munmap, (int32_t)(uintptr_t)buf, (int32_t)size);
	}
}

__attribute__((noreturn))
static void sys_exit(int code) {
	(void)arm_syscall1(SYS_exit_group, code);
	for (;;) {
	}
}

__attribute__((noinline))
void *memcpy(void *dst, const void *src, size_t n) {
	uint8_t *d = (uint8_t *)dst;
	const uint8_t *s = (const uint8_t *)src;
	for (size_t i = 0; i < n; i++) {
		d[i] = s[i];
		__asm__ volatile("" ::: "memory");
	}
	return dst;
}

__attribute__((noinline))
void *memset(void *dst, int c, size_t n) {
	uint8_t *d = (uint8_t *)dst;
	uint8_t v = (uint8_t)c;
	for (size_t i = 0; i < n; i++) {
		d[i] = v;
		__asm__ volatile("" ::: "memory");
	}
	return dst;
}

void __aeabi_memclr(void *dst, size_t n)  { (void)memset(dst, 0, n); }
void __aeabi_memclr4(void *dst, size_t n) { (void)memset(dst, 0, n); }
void __aeabi_memclr8(void *dst, size_t n) { (void)memset(dst, 0, n); }
void __aeabi_memcpy(void *dst, const void *src, size_t n)  { (void)memcpy(dst, src, n); }
void __aeabi_memcpy4(void *dst, const void *src, size_t n) { (void)memcpy(dst, src, n); }
void __aeabi_memcpy8(void *dst, const void *src, size_t n) { (void)memcpy(dst, src, n); }

int memcmp(const void *a, const void *b, size_t n) {
	const uint8_t *pa = (const uint8_t *)a;
	const uint8_t *pb = (const uint8_t *)b;
	for (size_t i = 0; i < n; i++) {
		if (pa[i] != pb[i]) {
			return (int)pa[i] - (int)pb[i];
		}
	}
	return 0;
}

#else /* Host libc build (ASan / UBSan testing) */

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define RETRY_LIBC(expr) ({ ssize_t _r; do { _r = (expr); } while (_r < 0 && errno == EINTR); (_r < 0) ? -errno : (int32_t)_r; })

static int32_t sys_open_ro(const char *path) {
	return RETRY_LIBC(open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC));
}

static int32_t sys_open_wo_excl(const char *path, uint32_t mode) {
	return RETRY_LIBC(open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
	                       (mode_t)mode));
}

static int32_t sys_read(int32_t fd, void *buf, size_t len) {
	return RETRY_LIBC(read(fd, buf, len));
}

static int32_t sys_write(int32_t fd, const void *buf, size_t len) {
	return RETRY_LIBC(write(fd, buf, len));
}

static int32_t sys_close(int32_t fd) {
	return (close(fd) < 0) ? -errno : 0;
}

static int32_t sys_fchmod(int32_t fd, uint32_t mode) {
	return RETRY_LIBC(fchmod(fd, (mode_t)mode));
}

static void sys_unlink(const char *path) {
	(void)unlink(path);
}

static int sys_fstat_reg_size(int32_t fd, uint64_t *size) {
	struct stat st;
	if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0) {
		return -1;
	}
	*size = (uint64_t)st.st_size;
	return 0;
}

static uint8_t *sys_alloc_buf(size_t size) {
	void *p = mmap(NULL, size, PROT_READ | PROT_WRITE,
	               MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	return (p == MAP_FAILED) ? NULL : (uint8_t *)p;
}

static void sys_free_buf(uint8_t *buf, size_t size) {
	if (buf != NULL && size > 0) {
		(void)munmap(buf, size);
	}
}

#endif /* PATCHER_NOSTDLIB */

/* =========================================================================
 * Basic Helpers & Safe Unaligned Little-Endian Accessors
 * ========================================================================= */

static size_t cstr_len(const char *s) {
	size_t n = 0;
	while (s[n] != '\0') {
		n++;
	}
	return n;
}

static int cstr_eq(const char *a, const char *b) {
	size_t i = 0;
	while (a[i] != '\0' && b[i] != '\0') {
		if (a[i] != b[i]) {
			return 0;
		}
		i++;
	}
	return a[i] == b[i];
}

static int write_all(int32_t fd, const void *buf, size_t len) {
	const uint8_t *p = (const uint8_t *)buf;
	size_t off = 0;
	while (off < len) {
		int32_t n = sys_write(fd, p + off, len - off);
		if (n <= 0) {
			return -1;
		}
		off += (size_t)n;
	}
	return 0;
}

static void write_str_fd(int32_t fd, const char *s) {
	(void)write_all(fd, s, cstr_len(s));
}

static void out_msg(const char *s) {
	write_str_fd(1, s);
	write_str_fd(1, "\n");
}

static void err_msg(const char *s) {
	write_str_fd(2, "ERROR: ");
	write_str_fd(2, s);
	write_str_fd(2, "\n");
}

static uint16_t rd_u16(const uint8_t *p) {
	return (uint16_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8));
}

static uint32_t rd_u32(const uint8_t *p) {
	return (uint32_t)p[0] |
	       ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) |
	       ((uint32_t)p[3] << 24);
}

static void wr_u16(uint8_t *p, uint16_t v) {
	p[0] = (uint8_t)(v & 0xFFU);
	p[1] = (uint8_t)((v >> 8) & 0xFFU);
}

static int ranges_overlap_u64(uint64_t a0, uint64_t a1, uint64_t b0, uint64_t b1) {
	return (a0 < b1 && b0 < a1) ? 1 : 0;
}

/* =========================================================================
 * File Buffer I/O
 * ========================================================================= */

struct file_buf {
	uint8_t *data;
	size_t   size;
};

static int read_entire_file(const char *path, struct file_buf *fb) {
	int32_t fd = -1;
	uint64_t fsize = 0;
	uint8_t *buf = NULL;
	size_t off = 0;
	uint8_t extra = 0;
	int rc = -1;

	fb->data = NULL;
	fb->size = 0;

	fd = sys_open_ro(path);
	if (fd < 0) {
		err_msg("failed to open input file");
		goto cleanup;
	}
	if (sys_fstat_reg_size(fd, &fsize) != 0) {
		err_msg("input is not a regular file");
		goto cleanup;
	}
	if (fsize == 0 || fsize > MAX_FILE_SIZE) {
		err_msg("input file size out of bounds");
		goto cleanup;
	}

	buf = sys_alloc_buf((size_t)fsize);
	if (buf == NULL) {
		err_msg("out of memory");
		goto cleanup;
	}

	while (off < (size_t)fsize) {
		int32_t n = sys_read(fd, buf + off, (size_t)fsize - off);
		if (n <= 0) {
			err_msg("short read on input file");
			goto cleanup;
		}
		off += (size_t)n;
	}

	if (sys_read(fd, &extra, 1) != 0) {
		err_msg("input file changed while reading");
		goto cleanup;
	}

	fb->data = buf;
	fb->size = (size_t)fsize;
	buf = NULL;
	rc = 0;

cleanup:
	if (buf != NULL) {
		sys_free_buf(buf, (size_t)fsize);
	}
	if (fd >= 0) {
		(void)sys_close(fd);
	}
	return rc;
}

static void free_file_buf(struct file_buf *fb) {
	sys_free_buf(fb->data, fb->size);
	fb->data = NULL;
	fb->size = 0;
}

static int write_entire_file(const char *path, const uint8_t *data, size_t size) {
	int32_t fd = sys_open_wo_excl(path, FILE_MODE_CREATE);
	if (fd < 0) {
		err_msg("failed to create output file");
		return -1;
	}

	if (write_all(fd, data, size) != 0 || sys_fchmod(fd, FILE_MODE_FINAL) != 0) {
		(void)sys_close(fd);
		sys_unlink(path);
		err_msg("failed to write output file");
		return -1;
	}

	if (sys_close(fd) != 0) {
		sys_unlink(path);
		err_msg("failed to close output file");
		return -1;
	}
	return 0;
}

/* =========================================================================
 * ELF32 ARM Shared Object & Dynamic Symbol Parser
 * ========================================================================= */

struct elf32_seg {
	uint32_t off;
	uint32_t vaddr;
	uint32_t filesz;
	uint32_t flags;
};

struct elf32_img {
	const uint8_t   *buf;
	size_t           size;
	uint32_t         phoff;
	uint32_t         ph_end;
	uint32_t         shoff;
	uint32_t         sh_end;
	uint16_t         shnum;
	struct elf32_seg segs[MAX_PT_LOAD];
	uint32_t         nsegs;
};

static int parse_elf32_arm_so(const uint8_t *buf, size_t size, struct elf32_img *img) {
	static const uint8_t magic[4] = { 0x7f, 'E', 'L', 'F' };
	uint16_t e_phentsize, e_phnum, e_shentsize, e_shnum;
	uint32_t e_phoff, e_shoff;
	uint64_t ph_end, sh_end;

	(void)memset(img, 0, sizeof(*img));
	img->buf = buf;
	img->size = size;

	if (size < ELF32_EHDR_SIZE || memcmp(buf, magic, 4) != 0) {
		err_msg("not an ELF file");
		return -1;
	}
	if (buf[4] != ELF_CLASS_32 || buf[5] != ELF_DATA_LSB || buf[6] != ELF_VER_CURRENT) {
		err_msg("not a little-endian ELF32 file");
		return -1;
	}
	if (rd_u16(buf + 16) != ELF_ET_DYN ||
	    rd_u16(buf + 18) != ELF_EM_ARM ||
	    rd_u32(buf + 20) != ELF_VER_CURRENT) {
		err_msg("not an ARM ELF32 shared object");
		return -1;
	}

	e_phoff     = rd_u32(buf + 28);
	e_shoff     = rd_u32(buf + 32);
	e_phentsize = rd_u16(buf + 42);
	e_phnum     = rd_u16(buf + 44);
	e_shentsize = rd_u16(buf + 46);
	e_shnum     = rd_u16(buf + 48);

	if (e_phentsize != ELF32_PHDR_SIZE || e_phnum == 0U || e_phnum > MAX_PHNUM) {
		err_msg("invalid ELF32 program header table");
		return -1;
	}
	ph_end = (uint64_t)e_phoff + (uint64_t)e_phnum * (uint64_t)e_phentsize;
	if (ph_end > (uint64_t)size) {
		err_msg("ELF32 program headers exceed file size");
		return -1;
	}
	img->phoff = e_phoff;
	img->ph_end = (uint32_t)ph_end;

	if (e_shoff == 0U || e_shentsize != ELF32_SHDR_SIZE || e_shnum == 0U || e_shnum > MAX_SHNUM) {
		err_msg("invalid or stripped ELF32 section headers");
		return -1;
	}
	sh_end = (uint64_t)e_shoff + (uint64_t)e_shnum * (uint64_t)e_shentsize;
	if (sh_end > (uint64_t)size) {
		err_msg("ELF32 section headers exceed file size");
		return -1;
	}
	img->shoff = e_shoff;
	img->sh_end = (uint32_t)sh_end;
	img->shnum = e_shnum;

	for (uint32_t i = 0; i < e_phnum; i++) {
		const uint8_t *ph = buf + e_phoff + i * ELF32_PHDR_SIZE;
		uint32_t p_type   = rd_u32(ph + 0);
		uint32_t p_offset = rd_u32(ph + 4);
		uint32_t p_vaddr  = rd_u32(ph + 8);
		uint32_t p_filesz = rd_u32(ph + 16);
		uint32_t p_memsz  = rd_u32(ph + 20);
		uint32_t p_flags  = rd_u32(ph + 24);

		if (p_type != ELF_PT_LOAD || p_filesz == 0U) {
			continue;
		}
		if (p_filesz > p_memsz ||
		    (uint64_t)p_offset + (uint64_t)p_filesz > (uint64_t)size ||
		    (uint64_t)p_vaddr + (uint64_t)p_memsz > 0x100000000ULL) {
			err_msg("ELF32 PT_LOAD out of bounds");
			return -1;
		}
		if ((p_flags & ELF_PF_X) != 0U && (p_vaddr & 1U) != 0U) {
			err_msg("unaligned executable PT_LOAD vaddr");
			return -1;
		}
		for (uint32_t j = 0; j < img->nsegs; j++) {
			if (ranges_overlap_u64(p_vaddr, (uint64_t)p_vaddr + p_filesz,
			                       img->segs[j].vaddr,
			                       (uint64_t)img->segs[j].vaddr + img->segs[j].filesz) ||
			    ranges_overlap_u64(p_offset, (uint64_t)p_offset + p_filesz,
			                       img->segs[j].off,
			                       (uint64_t)img->segs[j].off + img->segs[j].filesz)) {
				err_msg("overlapping ELF32 PT_LOAD segments");
				return -1;
			}
		}
		if (img->nsegs >= MAX_PT_LOAD) {
			err_msg("too many ELF32 PT_LOAD segments");
			return -1;
		}
		img->segs[img->nsegs].off    = p_offset;
		img->segs[img->nsegs].vaddr  = p_vaddr;
		img->segs[img->nsegs].filesz = p_filesz;
		img->segs[img->nsegs].flags  = p_flags;
		img->nsegs++;
	}

	if (img->nsegs == 0U) {
		err_msg("ELF32 has no PT_LOAD segments");
		return -1;
	}
	return 0;
}

static int elf32_range_hits_metadata(const struct elf32_img *img, uint32_t off, uint32_t len) {
	uint64_t r0 = off;
	uint64_t r1 = (uint64_t)off + len;
	return ranges_overlap_u64(r0, r1, 0ULL, ELF32_EHDR_SIZE) ||
	       ranges_overlap_u64(r0, r1, img->phoff, img->ph_end) ||
	       ranges_overlap_u64(r0, r1, img->shoff, img->sh_end);
}

static int elf32_va_to_file(const struct elf32_img *img, uint32_t va,
                            uint32_t len, uint32_t req_flags, uint32_t *out_off) {
	for (uint32_t i = 0; i < img->nsegs; i++) {
		const struct elf32_seg *s = &img->segs[i];
		if ((s->flags & req_flags) != req_flags) {
			continue;
		}
		if (va >= s->vaddr && len <= s->filesz && (va - s->vaddr) <= (s->filesz - len)) {
			*out_off = s->off + (va - s->vaddr);
			return 0;
		}
	}
	return -1;
}

static int elf32_find_dynsym_thumb_func(const struct elf32_img *img, const char *sym_name,
                                        uint32_t *out_off, uint32_t *out_vaddr,
                                        uint32_t *out_size) {
	uint32_t found = 0U;

	for (uint32_t si = 0; si < img->shnum; si++) {
		const uint8_t *sh = img->buf + img->shoff + si * ELF32_SHDR_SIZE;
		uint32_t sh_type    = rd_u32(sh + 4);
		uint32_t sh_offset  = rd_u32(sh + 16);
		uint32_t sh_size    = rd_u32(sh + 20);
		uint32_t sh_link    = rd_u32(sh + 24);
		uint32_t sh_entsize = rd_u32(sh + 36);
		const uint8_t *str_sh;
		uint32_t str_type, str_off, str_size;
		uint32_t nsyms;

		if (sh_type != ELF_SHT_DYNSYM) {
			continue;
		}
		if (sh_entsize != ELF32_SYM_SIZE || sh_size < ELF32_SYM_SIZE ||
		    (sh_size % ELF32_SYM_SIZE) != 0U ||
		    (uint64_t)sh_offset + (uint64_t)sh_size > (uint64_t)img->size) {
			err_msg("invalid SHT_DYNSYM section");
			return -1;
		}
		if (sh_link >= img->shnum) {
			err_msg("SHT_DYNSYM sh_link out of range");
			return -1;
		}
		str_sh   = img->buf + img->shoff + sh_link * ELF32_SHDR_SIZE;
		str_type = rd_u32(str_sh + 4);
		str_off  = rd_u32(str_sh + 16);
		str_size = rd_u32(str_sh + 20);
		if (str_type != ELF_SHT_STRTAB || str_size == 0U ||
		    (uint64_t)str_off + (uint64_t)str_size > (uint64_t)img->size) {
			err_msg("invalid linked .dynstr section");
			return -1;
		}

		nsyms = sh_size / ELF32_SYM_SIZE;
		for (uint32_t i = 0; i < nsyms; i++) {
			const uint8_t *sym = img->buf + sh_offset + i * ELF32_SYM_SIZE;
			uint32_t st_name  = rd_u32(sym + 0);
			uint32_t st_value = rd_u32(sym + 4);
			uint32_t st_size  = rd_u32(sym + 8);
			uint8_t  st_info  = sym[12];
			uint16_t st_shndx = rd_u16(sym + 14);
			const char *name;
			uint32_t max_len, len, va, foff;

			if (st_name >= str_size) {
				continue;
			}
			max_len = str_size - st_name;
			name = (const char *)(img->buf + str_off + st_name);
			len = 0U;
			while (len < max_len && name[len] != '\0') {
				len++;
			}
			if (len == max_len || !cstr_eq(name, sym_name)) {
				continue;
			}
			if ((st_info & ELF_STT_MASK) != ELF_STT_FUNC ||
			    st_shndx == ELF_SHN_UNDEF || st_shndx >= ELF_SHN_LORESERVE ||
			    (st_value & 1U) == 0U || st_size < 16U) {
				err_msg("symbol is not a valid defined Thumb function");
				return -1;
			}
			va = st_value & ~1U;
			if (elf32_va_to_file(img, va, st_size, ELF_PF_X | ELF_PF_R, &foff) != 0 ||
			    elf32_range_hits_metadata(img, foff, st_size)) {
				err_msg("symbol body outside executable PT_LOAD");
				return -1;
			}
			*out_off = foff;
			*out_vaddr = va;
			*out_size = st_size;
			found++;
		}
	}

	if (found == 0U) {
		err_msg("required dynamic symbol not found");
		return -1;
	}
	if (found > 1U) {
		err_msg("ambiguous multiple matching dynamic symbols");
		return -1;
	}
	return 0;
}

/* =========================================================================
 * Thumb-2 Decoding & Encoding Helpers
 * ========================================================================= */

/* Decode Thumb-2 MOVW rD, #imm16 (Encoding T3: 1111 0 i 10 0100 imm4 | 0 imm3 Rd imm8) */
static int decode_thumb2_movw(uint16_t hw1, uint16_t hw2, uint32_t *out_rd, uint32_t *out_imm16) {
	if ((hw1 & 0xFBF0U) != 0xF240U || (hw2 & 0x8000U) != 0U) {
		return -1;
	}
	uint32_t i    = ((uint32_t)hw1 >> 10) & 0x1U;
	uint32_t imm4 = (uint32_t)hw1 & 0xFU;
	uint32_t imm3 = ((uint32_t)hw2 >> 12) & 0x7U;
	uint32_t rd   = ((uint32_t)hw2 >> 8) & 0xFU;
	uint32_t imm8 = (uint32_t)hw2 & 0xFFU;
	*out_rd = rd;
	*out_imm16 = (imm4 << 12) | (i << 11) | (imm3 << 8) | imm8;
	return 0;
}

/* Decode Thumb-2 ADD.W rD, r10, #imm8 (S=0, unrotated i=0, imm3=0) */
static int decode_thumb2_add_r10_imm8(uint16_t hw1, uint16_t hw2, uint32_t *out_rd, uint32_t *out_imm8) {
	if (hw1 != 0xF10AU || (hw2 & 0xF000U) != 0x0000U) {
		return -1;
	}
	*out_rd = ((uint32_t)hw2 >> 8) & 0xFU;
	*out_imm8 = (uint32_t)hw2 & 0xFFU;
	return 0;
}

/*
 * Decode Thumb-2 T3 conditional BEQ.W <label>:
 *   hw1: 1111 0 S cond(0000) imm6
 *   hw2: 10 J1 0 J2 imm11
 *   offset = SignExtend(S : J2 : J1 : imm6 : imm11 : '0', 32)
 */
static int decode_thumb2_beq_w(uint16_t hw1, uint16_t hw2, int32_t *out_delta) {
	if ((hw1 & 0xFBC0U) != 0xF000U || (hw2 & 0xD000U) != 0x8000U) {
		return -1;
	}
	uint32_t s     = ((uint32_t)hw1 >> 10) & 0x1U;
	uint32_t imm6  = (uint32_t)hw1 & 0x3FU;
	uint32_t j1    = ((uint32_t)hw2 >> 13) & 0x1U;
	uint32_t j2    = ((uint32_t)hw2 >> 11) & 0x1U;
	uint32_t imm11 = (uint32_t)hw2 & 0x7FFU;
	uint32_t raw   = (s << 20) | (j2 << 19) | (j1 << 18) | (imm6 << 12) | (imm11 << 1);
	if (s != 0U) {
		raw |= 0xFFE00000U;
	}
	*out_delta = (int32_t)raw;
	return 0;
}

static int encode_thumb2_beq_w(int32_t delta, uint16_t *out_hw1, uint16_t *out_hw2) {
	int32_t dec = 0;
	if ((delta & 1) != 0 || delta < -1048576 || delta > 1048574) {
		return -1;
	}
	uint32_t u     = (uint32_t)delta;
	uint32_t s     = (u >> 20) & 0x1U;
	uint32_t j2    = (u >> 19) & 0x1U;
	uint32_t j1    = (u >> 18) & 0x1U;
	uint32_t imm6  = (u >> 12) & 0x3FU;
	uint32_t imm11 = (u >> 1) & 0x7FFU;
	uint16_t hw1   = (uint16_t)(0xF000U | (s << 10) | imm6);
	uint16_t hw2   = (uint16_t)(0x8000U | (j1 << 13) | (j2 << 11) | imm11);
	if (decode_thumb2_beq_w(hw1, hw2, &dec) != 0 || dec != delta) {
		return -1;
	}
	*out_hw1 = hw1;
	*out_hw2 = hw2;
	return 0;
}

/* Decode Thumb-1 T1 BEQ <label>: 1101 0000 imm8 */
static int decode_thumb1_beq(uint16_t hw, int32_t *out_delta) {
	if ((hw & 0xFF00U) != 0xD000U) {
		return -1;
	}
	int8_t s = (int8_t)(hw & 0xFFU);
	*out_delta = (int32_t)s * 2;
	return 0;
}

/* =========================================================================
 * Feature 1: DV Profile 7 (0x8007) in libcodec2_aml_video_decoder.so
 * ========================================================================= */

struct dvp7_site {
	uint32_t movw_off;
	uint32_t add_off;
	int      state;
};

static int find_dvp7_site(const struct elf32_img *img, struct dvp7_site *out) {
	uint32_t func_off = 0, func_va = 0, func_size = 0;
	uint32_t matches = 0U;

	if (elf32_find_dynsym_thumb_func(img, SYM_DVHE_DECLARE,
	                                 &func_off, &func_va, &func_size) != 0) {
		return -1;
	}
	(void)func_va;

	uint32_t end_off = func_off + func_size;
	for (uint32_t off = func_off; off + 4U <= end_off; off += 2U) {
		uint32_t rd = 0U, imm16 = 0U;
		if (decode_thumb2_movw(rd_u16(img->buf + off), rd_u16(img->buf + off + 2U),
		                       &rd, &imm16) != 0) {
			continue;
		}
		if (rd != 10U || (imm16 != 0x8004U && imm16 != 0x8007U)) {
			continue;
		}

		/* Require ADD.W r0, r10, #imm8 within 0..8 bytes after MOVW. */
		uint32_t add_limit = off + 12U;
		if (add_limit + 4U > end_off) {
			add_limit = (end_off >= 4U) ? (end_off - 4U) : 0U;
		}
		for (uint32_t off2 = off + 4U; off2 <= add_limit; off2 += 2U) {
			uint32_t add_rd = 0U, add_imm = 0U;
			if (decode_thumb2_add_r10_imm8(rd_u16(img->buf + off2),
			                               rd_u16(img->buf + off2 + 2U),
			                               &add_rd, &add_imm) != 0 ||
			    add_rd != 0U) {
				continue;
			}

			int site_state = STATE_NONE;
			if (imm16 == 0x8004U && add_imm == 4U) {
				site_state = STATE_STOCK;
			} else if (imm16 == 0x8007U && add_imm == 1U) {
				site_state = STATE_PATCHED;
			} else {
				continue;
			}

			/* Corroborate within next 512 bytes: both 0x8005 and 0x8008 exist. */
			uint32_t corr_end = off + 4U + 512U;
			if (corr_end > end_off) {
				corr_end = end_off;
			}
			int seen_8005 = 0, seen_8008 = 0;
			for (uint32_t c = off + 4U; c + 4U <= corr_end; c += 2U) {
				uint32_t crd = 0U, cimm = 0U;
				if (decode_thumb2_movw(rd_u16(img->buf + c), rd_u16(img->buf + c + 2U),
				                       &crd, &cimm) == 0) {
					if (cimm == 0x8005U) seen_8005 = 1;
					if (cimm == 0x8008U) seen_8008 = 1;
				}
			}
			if (!seen_8005 || !seen_8008) {
				continue;
			}

			out->movw_off = off;
			out->add_off  = off2;
			out->state    = site_state;
			matches++;
			break;
		}
	}

	if (matches != 1U) {
		err_msg(matches == 0U ? "DV Profile 7 patch site not found"
		                      : "ambiguous multiple DV Profile 7 patch sites");
		return -1;
	}
	return 0;
}

static int run_check_dvp7(const char *path) {
	struct file_buf fb;
	struct elf32_img img;
	struct dvp7_site site;

	if (read_entire_file(path, &fb) != 0) {
		return EXIT_ERR;
	}
	if (parse_elf32_arm_so(fb.data, fb.size, &img) != 0 ||
	    find_dvp7_site(&img, &site) != 0) {
		free_file_buf(&fb);
		return EXIT_ERR;
	}
	free_file_buf(&fb);
	out_msg(site.state == STATE_PATCHED ? "patched" : "stock");
	return EXIT_OK;
}

static int run_patch_dvp7(const char *in_path, const char *out_path) {
	struct file_buf fb;
	struct elf32_img img;
	struct dvp7_site site;

	if (cstr_eq(in_path, out_path)) {
		err_msg("input and output paths must differ");
		return EXIT_ERR;
	}
	if (read_entire_file(in_path, &fb) != 0) {
		return EXIT_ERR;
	}
	if (parse_elf32_arm_so(fb.data, fb.size, &img) != 0 ||
	    find_dvp7_site(&img, &site) != 0) {
		free_file_buf(&fb);
		return EXIT_ERR;
	}
	if (site.state == STATE_PATCHED) {
		free_file_buf(&fb);
		return EXIT_ALREADY_PATCHED;
	}

	/* Patch MOVW r10, #0x8004 -> #0x8007 and ADD.W r0, r10, #4 -> #1. */
	wr_u16(fb.data + site.movw_off + 2U, 0x0A07U);
	wr_u16(fb.data + site.add_off + 2U, 0x0001U);

	/* Self-verify mutated buffer before touching disk. */
	if (parse_elf32_arm_so(fb.data, fb.size, &img) != 0 ||
	    find_dvp7_site(&img, &site) != 0 ||
	    site.state != STATE_PATCHED) {
		free_file_buf(&fb);
		err_msg("internal error: post-patch DV P7 self-verification failed");
		return EXIT_ERR;
	}

	if (write_entire_file(out_path, fb.data, fb.size) != 0) {
		free_file_buf(&fb);
		return EXIT_WRITE_ERR;
	}
	free_file_buf(&fb);
	return EXIT_OK;
}

/* =========================================================================
 * Feature 2: HW 1080p60 VC-1 in libvendor_c2componentstore.so
 * ========================================================================= */

struct vc1_site {
	uint32_t branch_off;
	uint32_t branch_va;
	uint32_t continue_va;
	int      state;
};

static int find_vc1_site(const struct elf32_img *img, struct vc1_site *out) {
	uint32_t func_off = 0, func_va = 0, func_size = 0;
	uint32_t matches = 0U;

	if (elf32_find_dynsym_thumb_func(img, SYM_JSON_TO_MAP,
	                                 &func_off, &func_va, &func_size) != 0) {
		return -1;
	}

	uint32_t end_off = func_off + func_size;
	for (uint32_t off = func_off; off + 4U <= end_off; off += 2U) {
		/* Loop continue anchor: CMP.W r10, #0xf (0xF1BA 0x0F0F) */
		if (rd_u16(img->buf + off) != 0xF1BAU || rd_u16(img->buf + off + 2U) != 0x0F0FU) {
			continue;
		}
		uint32_t cont_va = func_va + (off - func_off);

		/* Verify ADD.W r10, r10, #1 followed by CMP.W r10, #0x11 within 24 bytes. */
		uint32_t check_end = (off + 28U <= end_off) ? (off + 28U) : end_off;
		int seen_add = 0, seen_cmp11 = 0;
		for (uint32_t k = off + 4U; k + 4U <= check_end; k += 2U) {
			uint16_t k1 = rd_u16(img->buf + k);
			uint16_t k2 = rd_u16(img->buf + k + 2U);
			if (k1 == 0xF10AU && k2 == 0x0A01U) {
				seen_add = 1;
			} else if (seen_add && k1 == 0xF1BAU && k2 == 0x0F11U) {
				seen_cmp11 = 1;
				break;
			}
		}
		if (!seen_add || !seen_cmp11) {
			continue;
		}

		/* Scan [off + 16, off + 144) for CMP r1, #0 (0x2900) + BEQ.W <target>. */
		uint32_t scan_start = off + 16U;
		uint32_t scan_end = off + 144U;
		if (scan_end > end_off) {
			scan_end = end_off;
		}
		for (uint32_t b = scan_start; b + 6U <= scan_end; b += 2U) {
			if (rd_u16(img->buf + b) != 0x2900U) {
				continue;
			}
			uint32_t br_off = b + 2U;
			uint32_t br_va  = func_va + (br_off - func_off);
			int32_t delta = 0;
			if (decode_thumb2_beq_w(rd_u16(img->buf + br_off),
			                        rd_u16(img->buf + br_off + 2U),
			                        &delta) != 0) {
				continue;
			}
			int64_t target_i64 = (int64_t)br_va + 4 + (int64_t)delta;
			if (target_i64 < (int64_t)func_va ||
			    target_i64 >= (int64_t)(func_va + func_size)) {
				continue;
			}
			uint32_t target_va = (uint32_t)target_i64;

			/* Corroborate within 24 bytes after BEQ.W: CMP r0, #0 + BEQ <cont_va>. */
			uint32_t corr_end = br_off + 4U + 24U;
			if (corr_end > end_off) {
				corr_end = end_off;
			}
			int seen_json_branch = 0;
			for (uint32_t j = br_off + 4U; j + 4U <= corr_end; j += 2U) {
				if (rd_u16(img->buf + j) != 0x2800U) {
					continue;
				}
				int32_t jdelta = 0;
				if (decode_thumb1_beq(rd_u16(img->buf + j + 2U), &jdelta) == 0) {
					uint32_t jva = func_va + ((j + 2U) - func_off);
					int64_t jtarget = (int64_t)jva + 4 + (int64_t)jdelta;
					if (jtarget == (int64_t)cont_va) {
						seen_json_branch = 1;
						break;
					}
				}
			}
			if (!seen_json_branch) {
				continue;
			}

			int site_state = STATE_NONE;
			if ((target_va & 1U) != 0U) {
				continue;
			}
			if (target_va == cont_va) {
				site_state = STATE_PATCHED;
			} else if (target_va > br_va + 16U) {
				site_state = STATE_STOCK;
			} else {
				continue;
			}

			out->branch_off  = br_off;
			out->branch_va   = br_va;
			out->continue_va = cont_va;
			out->state       = site_state;
			matches++;
		}
	}

	if (matches != 1U) {
		err_msg(matches == 0U ? "VC-1 JsonValueToCodecsMap patch site not found"
		                      : "ambiguous multiple VC-1 patch sites");
		return -1;
	}
	return 0;
}

static int run_check_vc1(const char *path) {
	struct file_buf fb;
	struct elf32_img img;
	struct vc1_site site;

	if (read_entire_file(path, &fb) != 0) {
		return EXIT_ERR;
	}
	if (parse_elf32_arm_so(fb.data, fb.size, &img) != 0 ||
	    find_vc1_site(&img, &site) != 0) {
		free_file_buf(&fb);
		return EXIT_ERR;
	}
	free_file_buf(&fb);
	out_msg(site.state == STATE_PATCHED ? "patched" : "stock");
	return EXIT_OK;
}

static int run_patch_vc1(const char *in_path, const char *out_path) {
	struct file_buf fb;
	struct elf32_img img;
	struct vc1_site site;
	int64_t delta64;
	uint16_t hw1 = 0U, hw2 = 0U;

	if (cstr_eq(in_path, out_path)) {
		err_msg("input and output paths must differ");
		return EXIT_ERR;
	}
	if (read_entire_file(in_path, &fb) != 0) {
		return EXIT_ERR;
	}
	if (parse_elf32_arm_so(fb.data, fb.size, &img) != 0 ||
	    find_vc1_site(&img, &site) != 0) {
		free_file_buf(&fb);
		return EXIT_ERR;
	}
	if (site.state == STATE_PATCHED) {
		free_file_buf(&fb);
		return EXIT_ALREADY_PATCHED;
	}

	delta64 = (int64_t)site.continue_va - ((int64_t)site.branch_va + 4);
	if (delta64 < -1048576 || delta64 > 1048574 ||
	    encode_thumb2_beq_w((int32_t)delta64, &hw1, &hw2) != 0) {
		free_file_buf(&fb);
		err_msg("branch displacement out of Thumb-2 BEQ.W range");
		return EXIT_ERR;
	}

	wr_u16(fb.data + site.branch_off, hw1);
	wr_u16(fb.data + site.branch_off + 2U, hw2);

	if (parse_elf32_arm_so(fb.data, fb.size, &img) != 0 ||
	    find_vc1_site(&img, &site) != 0 ||
	    site.state != STATE_PATCHED) {
		free_file_buf(&fb);
		err_msg("internal error: post-patch VC-1 self-verification failed");
		return EXIT_ERR;
	}

	if (write_entire_file(out_path, fb.data, fb.size) != 0) {
		free_file_buf(&fb);
		return EXIT_WRITE_ERR;
	}
	free_file_buf(&fb);
	return EXIT_OK;
}

/* =========================================================================
 * CLI Entrypoint & Freestanding ARMv7 _start
 * ========================================================================= */

static int usage_err(void) {
	write_str_fd(2,
	    "usage:\n"
	    "  video_patcher check-dvp7 <libcodec2_aml_video_decoder.so>\n"
	    "  video_patcher patch-dvp7 <in.so> <out.so>\n"
	    "  video_patcher check-vc1  <libvendor_c2componentstore.so>\n"
	    "  video_patcher patch-vc1  <in.so> <out.so>\n");
	return EXIT_USAGE;
}

static int patcher_main(int argc, char **argv) {
	if (argc < 2) {
		return usage_err();
	}
	const char *cmd = argv[1];
	if (cstr_eq(cmd, "check-dvp7")) {
		return (argc == 3) ? run_check_dvp7(argv[2]) : usage_err();
	}
	if (cstr_eq(cmd, "patch-dvp7")) {
		return (argc == 4) ? run_patch_dvp7(argv[2], argv[3]) : usage_err();
	}
	if (cstr_eq(cmd, "check-vc1")) {
		return (argc == 3) ? run_check_vc1(argv[2]) : usage_err();
	}
	if (cstr_eq(cmd, "patch-vc1")) {
		return (argc == 4) ? run_patch_vc1(argv[2], argv[3]) : usage_err();
	}
	return usage_err();
}

#if defined(PATCHER_NOSTDLIB)

__attribute__((used))
void _start_c(uintptr_t *sp) {
	int argc = (int)sp[0];
	char **argv = (char **)&sp[1];
	sys_exit(patcher_main(argc, argv));
}

__attribute__((naked))
void _start(void) {
	__asm__ volatile(
	    "mov r0, sp\n"
	    "bic sp, r0, #7\n"
	    "bl _start_c\n");
}

#else

int main(int argc, char **argv) {
	return patcher_main(argc, argv);
}

#endif

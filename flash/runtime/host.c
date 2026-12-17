/*
 * Host side of the translated game: the WASI calls it imports, and the entry
 * points the AS3 host calls through CModule.
 */
#include <AS3/AS3.h>
#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include "flash_trace.h"
#include "isle.h"

#define W_OK_ 0
#define W_BADF 8
#define W_NOENT 44
#define W_INVAL 28
#define W_IO 29

#define PREOPEN 3
#define FILE_BASE 4
#define MAX_FILES 256

struct w2c_wasi__snapshot__preview1 {
	int unused;
};

typedef struct {
	int used;
	int fd;
	int writable;
	int isDir;
	char path[256];
} File;

static w2c_isle g_isle;
static struct w2c_wasi__snapshot__preview1 g_wasi;
static File g_files[MAX_FILES];
static char g_dirty[16][256];
static int g_dirtyCount;

typedef struct w2c_wasi__snapshot__preview1 Wasi;

#define MEM(p) (g_isle.w2c_memory.data + (p))

static void put32(u32 p_at, u32 p_value)
{
	memcpy(MEM(p_at), &p_value, 4);
}

static void put64(u32 p_at, u64 p_value)
{
	memcpy(MEM(p_at), &p_value, 8);
}

static u32 get32(u32 p_at)
{
	u32 value;
	memcpy(&value, MEM(p_at), 4);
	return value;
}

/* Game data is matched without regard to case, like on Windows. */
static void resolve(char* p_out, u32 p_path, u32 p_len)
{
	const char* in = (const char*) MEM(p_path);
	u32 i, n = 0;

	p_out[n++] = '/';
	for (i = 0; i < p_len && n < 254; i++) {
		char c = in[i] == '\\' ? '/' : (char) tolower((unsigned char) in[i]);
		if (c == '/' && p_out[n - 1] == '/') {
			continue;
		}
		p_out[n++] = c;
	}
	p_out[n] = 0;
}

static File* file_of(u32 p_fd)
{
	if (p_fd < FILE_BASE || p_fd >= FILE_BASE + MAX_FILES || !g_files[p_fd - FILE_BASE].used) {
		return NULL;
	}
	return &g_files[p_fd - FILE_BASE];
}

static void write_filestat(u32 p_buf, const struct stat* p_st)
{
	memset(MEM(p_buf), 0, 64);
	*MEM(p_buf + 16) = S_ISDIR(p_st->st_mode) ? 3 : 4;
	put64(p_buf + 24, 1);
	put64(p_buf + 32, p_st->st_size);
}

static void mark_dirty(const char* p_path)
{
	if (g_dirtyCount < 16) {
		strcpy(g_dirty[g_dirtyCount++], p_path);
	}
}

static void log_output(const char* p_data, u32 p_len)
{
	static char line[1024];
	static u32 used;
	u32 i;

	for (i = 0; i < p_len; i++) {
		if (p_data[i] == '\n' || used == sizeof(line)) {
			flash_trace(line, used);
			used = 0;
		}
		if (p_data[i] != '\n') {
			line[used++] = p_data[i];
		}
	}
}

/* memory.fill: seed a block, then double it with memcpy, which is much faster
 * than CrossBridge's memset.
 */
void flash_fill(void* p_dst, int p_value, unsigned p_size)
{
	unsigned done = p_size < 1024 ? p_size : 1024;
	memset(p_dst, p_value, done);
	while (done < p_size) {
		unsigned chunk = done < p_size - done ? done : p_size - done;
		memcpy((char*) p_dst + done, p_dst, chunk);
		done += chunk;
	}
}

/* CrossBridge's gettimeofday costs a fraction of a millisecond, far too much for
 * a game that reads the clock constantly, so it is only used once for the epoch.
 */
static u64 now_ms(void)
{
	static u64 epoch;
	int ms;

	/* Main.now() is getTimer(), which inline assembly cannot import itself. */
	inline_as3("%0 = CModule.rootSprite.now();\n" : "=r"(ms));
	if (!epoch) {
		struct timeval tv;
		gettimeofday(&tv, NULL);
		epoch = (u64) tv.tv_sec * 1000ULL + (u64) tv.tv_usec / 1000ULL - (u64) ms;
	}
	return epoch + (u64) ms;
}

u32 w2c_wasi__snapshot__preview1_clock_time_get(Wasi* w, u32 p_id, u64 p_precision, u32 p_out)
{
	put64(p_out, now_ms() * 1000000ULL);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_environ_get(Wasi* w, u32 p_environ, u32 p_buf)
{
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_environ_sizes_get(Wasi* w, u32 p_count, u32 p_size)
{
	put32(p_count, 0);
	put32(p_size, 0);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_close(Wasi* w, u32 p_fd)
{
	File* file = file_of(p_fd);
	if (!file) {
		return W_BADF;
	}
	if (!file->isDir) {
		close(file->fd);
		if (file->writable) {
			mark_dirty(file->path);
		}
	}
	file->used = 0;
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_datasync(Wasi* w, u32 p_fd)
{
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_fdstat_get(Wasi* w, u32 p_fd, u32 p_out)
{
	if (p_fd > PREOPEN && !file_of(p_fd)) {
		return W_BADF;
	}
	memset(MEM(p_out), 0, 24);
	*MEM(p_out) = p_fd == PREOPEN || (p_fd > PREOPEN && file_of(p_fd)->isDir) ? 3 : p_fd < PREOPEN ? 2 : 4;
	put64(p_out + 8, ~0ULL);
	put64(p_out + 16, ~0ULL);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_fdstat_set_flags(Wasi* w, u32 p_fd, u32 p_flags)
{
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_filestat_get(Wasi* w, u32 p_fd, u32 p_out)
{
	File* file = file_of(p_fd);
	struct stat st;
	if (!file || (file->isDir ? stat(file->path, &st) : fstat(file->fd, &st))) {
		return W_BADF;
	}
	write_filestat(p_out, &st);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_prestat_get(Wasi* w, u32 p_fd, u32 p_out)
{
	if (p_fd != PREOPEN) {
		return W_BADF;
	}
	put32(p_out, 0);
	put32(p_out + 4, 1);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_prestat_dir_name(Wasi* w, u32 p_fd, u32 p_path, u32 p_len)
{
	if (p_fd != PREOPEN || p_len < 1) {
		return W_BADF;
	}
	*MEM(p_path) = '/';
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_read(Wasi* w, u32 p_fd, u32 p_iovs, u32 p_count, u32 p_read)
{
	File* file = file_of(p_fd);
	u32 i, total = 0;

	if (!file) {
		return W_BADF;
	}
	for (i = 0; i < p_count; i++) {
		u32 len = get32(p_iovs + i * 8 + 4);
		int got = read(file->fd, MEM(get32(p_iovs + i * 8)), len);
		if (got < 0) {
			return W_IO;
		}
		total += got;
		if ((u32) got < len) {
			break;
		}
	}
	put32(p_read, total);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_write(Wasi* w, u32 p_fd, u32 p_iovs, u32 p_count, u32 p_written)
{
	File* file = file_of(p_fd);
	u32 i, total = 0;

	if (p_fd != 1 && p_fd != 2 && !file) {
		return W_BADF;
	}
	for (i = 0; i < p_count; i++) {
		u32 ptr = get32(p_iovs + i * 8);
		u32 len = get32(p_iovs + i * 8 + 4);
		if (!file) {
			log_output((const char*) MEM(ptr), len);
		}
		else if (write(file->fd, MEM(ptr), len) != (int) len) {
			return W_IO;
		}
		total += len;
	}
	put32(p_written, total);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_seek(Wasi* w, u32 p_fd, u64 p_offset, u32 p_whence, u32 p_out)
{
	File* file = file_of(p_fd);
	off_t pos;

	if (!file) {
		return W_BADF;
	}
	pos = lseek(file->fd, (off_t) p_offset, p_whence == 0 ? SEEK_SET : p_whence == 1 ? SEEK_CUR : SEEK_END);
	if (pos < 0) {
		return W_INVAL;
	}
	put64(p_out, pos);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_path_filestat_get(Wasi* w, u32 p_fd, u32 p_flags, u32 p_path, u32 p_len, u32 p_out)
{
	char path[256];
	struct stat st;

	resolve(path, p_path, p_len);
	if (stat(path, &st)) {
		return W_NOENT;
	}
	write_filestat(p_out, &st);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_path_open(
	Wasi* w,
	u32 p_dirfd,
	u32 p_dirflags,
	u32 p_path,
	u32 p_len,
	u32 p_oflags,
	u64 p_rights,
	u64 p_inheriting,
	u32 p_fdflags,
	u32 p_out
)
{
	char path[256];
	int writable = (p_rights & 64) != 0;
	int flags = writable ? O_RDWR : O_RDONLY;
	int i, fd;
	struct stat st;

	resolve(path, p_path, p_len);
	if (p_oflags & 1) {
		flags |= O_CREAT;
	}
	if (p_oflags & 8) {
		flags |= O_TRUNC;
	}
	if (p_fdflags & 1) {
		flags |= O_APPEND;
	}

	for (i = 0; i < MAX_FILES && g_files[i].used; i++) {
	}
	if (i == MAX_FILES) {
		return W_IO;
	}
	if (!stat(path, &st) && S_ISDIR(st.st_mode)) {
		fd = -1;
	}
	else if ((fd = open(path, flags, 0666)) < 0) {
		return W_NOENT;
	}
	g_files[i].used = 1;
	g_files[i].fd = fd;
	g_files[i].writable = writable;
	g_files[i].isDir = fd < 0;
	strcpy(g_files[i].path, path);
	put32(p_out, FILE_BASE + i);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_fd_readdir(Wasi* w, u32 p_fd, u32 p_buf, u32 p_len, u64 p_cookie, u32 p_used)
{
	File* file = file_of(p_fd);
	const char* path = p_fd == PREOPEN ? "/" : file ? file->path : NULL;
	struct dirent* entry;
	DIR* dir;
	u64 index = 0;
	u32 used = 0;

	if (!path || !(dir = opendir(path))) {
		return W_BADF;
	}
	while (used < p_len && (entry = readdir(dir))) {
		u32 name = strlen(entry->d_name);
		unsigned char head[24];
		u64 next = ++index;
		u32 n;

		if (index <= p_cookie) {
			continue;
		}
		memset(head, 0, sizeof(head));
		memcpy(head, &next, 8);
		memcpy(head + 16, &name, 4);
		head[20] = entry->d_type == DT_DIR ? 3 : 4;
		/* A truncated entry fills the buffer, so the caller asks again. */
		n = p_len - used < sizeof(head) ? p_len - used : sizeof(head);
		memcpy(MEM(p_buf + used), head, n);
		used += n;
		n = p_len - used < name ? p_len - used : name;
		memcpy(MEM(p_buf + used), entry->d_name, n);
		used += n;
	}
	closedir(dir);
	put32(p_used, used);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_path_unlink_file(Wasi* w, u32 p_fd, u32 p_path, u32 p_len)
{
	char path[256];
	resolve(path, p_path, p_len);
	return unlink(path) ? W_NOENT : W_OK_;
}

u32 w2c_wasi__snapshot__preview1_path_remove_directory(Wasi* w, u32 p_fd, u32 p_path, u32 p_len)
{
	char path[256];
	resolve(path, p_path, p_len);
	return rmdir(path) ? W_NOENT : W_OK_;
}

u32 w2c_wasi__snapshot__preview1_path_rename(
	Wasi* w,
	u32 p_fd,
	u32 p_old,
	u32 p_oldLen,
	u32 p_newFd,
	u32 p_new,
	u32 p_newLen
)
{
	char from[256], to[256];
	resolve(from, p_old, p_oldLen);
	resolve(to, p_new, p_newLen);
	if (rename(from, to)) {
		return W_NOENT;
	}
	mark_dirty(to);
	return W_OK_;
}

u32 w2c_wasi__snapshot__preview1_poll_oneoff(Wasi* w, u32 p_in, u32 p_out, u32 p_count, u32 p_events)
{
	/* Flash cannot sleep: the next frame provides the delay. */
	put32(p_events, 0);
	return W_OK_;
}

void w2c_wasi__snapshot__preview1_proc_exit(Wasi* w, u32 p_code)
{
	static const char msg[] = "__EXIT__ the game quit";
	flash_trace(msg, sizeof(msg) - 1);
	abort();
}

/* ---- Entry points for the AS3 host ---- */

#define AUDIO_FRAMES 4096

static u32 g_audioBuffer;
static u32 g_fbInfo;
static int g_gpu;

/* The host writes the 640x480 picture as A, R, G, B bytes. */
void w2c_env_flash_readback(struct w2c_env* p_env, u32 p_pixels)
{
	inline_as3("CModule.rootSprite.readback(%0);\n" : : "r"((int) MEM(p_pixels)));
}

int flash_boot(void)
{
	wasm_rt_init();
	wasm2c_isle_instantiate(&g_isle, 0, &g_wasi);
	w2c_isle_0x5Finitialize(&g_isle);
	g_audioBuffer = w2c_isle_isle_alloc(&g_isle, AUDIO_FRAMES * 2 * sizeof(float));
	g_fbInfo = w2c_isle_isle_alloc(&g_isle, 16);
	if (g_gpu) {
		w2c_isle_isle_gpu_enable(&g_isle);
	}
	return w2c_isle_isle_init(&g_isle);
}

int flash_frame(void)
{
	return w2c_isle_isle_frame(&g_isle);
}

/* Call before flash_boot, which creates the renderer. */
void flash_gpu_enable(void)
{
	g_gpu = 1;
}

/* out[0..1] = address and word count of this frame's GPU commands */
int flash_gpu_commands(int* p_out)
{
	int count = w2c_isle_isle_gpu_commands(&g_isle, g_fbInfo);
	p_out[0] = (int) MEM(get32(g_fbInfo));
	p_out[1] = count;
	return count;
}

int flash_warp(int area)
{
	return w2c_isle_isle_warp(&g_isle, area);
}

/* out[0..3] = pixel address, width, height, pitch */
int flash_framebuffer(int* p_out)
{
	int format = w2c_isle_isle_framebuffer(&g_isle, g_fbInfo);
	if (!format) {
		return 0;
	}
	p_out[0] = (int) MEM(get32(g_fbInfo));
	p_out[1] = get32(g_fbInfo + 4);
	p_out[2] = get32(g_fbInfo + 8);
	p_out[3] = get32(g_fbInfo + 12);
	return format;
}

void flash_mouse_motion(int x, int y, int xrel, int yrel, int buttons)
{
	w2c_isle_isle_mouse_motion(&g_isle, x, y, xrel, yrel, buttons);
}

void flash_mouse_button(int x, int y, int button, int down)
{
	w2c_isle_isle_mouse_button(&g_isle, x, y, button, down);
}

void flash_key(int key, int scancode, int down, int repeat)
{
	w2c_isle_isle_key(&g_isle, key, scancode, down, repeat);
}

/* Returns the address of the interleaved stereo floats. */
float* flash_audio(int p_frames, int* p_produced)
{
	if (p_frames > AUDIO_FRAMES) {
		p_frames = AUDIO_FRAMES;
	}
	*p_produced = w2c_isle_isle_audio(&g_isle, g_audioBuffer, p_frames);
	return (float*) MEM(g_audioBuffer);
}

/* Path of a file the game has written since the last call, or NULL. */
const char* flash_dirty_path(void)
{
	return g_dirtyCount ? g_dirty[--g_dirtyCount] : NULL;
}

int main(void)
{
	return 0;
}

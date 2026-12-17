/* Minimal wasm2c runtime for CrossBridge (no signals, threads or mmap). */
#include <stdlib.h>
#include <string.h>

#include "wasm-rt.h"
#include "flash_trace.h"

#define PAGE 65536

void flash_trace(const char* p_str, int p_len)
{
	AS3_DeclareVar(s, String);
	AS3_CopyCStringToVar(s, p_str, p_len);
	AS3_Trace(s);
}

void wasm_rt_init(void)
{
}
bool wasm_rt_is_initialized(void)
{
	return 1;
}
void wasm_rt_free(void)
{
}

const char* wasm_rt_strerror(wasm_rt_trap_t p_trap)
{
	switch (p_trap) {
	case WASM_RT_TRAP_OOB:
		return "out of bounds";
	case WASM_RT_TRAP_INT_OVERFLOW:
		return "integer overflow";
	case WASM_RT_TRAP_DIV_BY_ZERO:
		return "divide by zero";
	case WASM_RT_TRAP_INVALID_CONVERSION:
		return "invalid conversion";
	case WASM_RT_TRAP_UNREACHABLE:
		return "unreachable";
	case WASM_RT_TRAP_CALL_INDIRECT:
		return "bad indirect call";
	default:
		return "trap";
	}
}

void wasm_rt_trap(wasm_rt_trap_t p_trap)
{
	const char* msg = wasm_rt_strerror(p_trap);
	flash_trace("__TRAP__", 8);
	flash_trace(msg, strlen(msg));
	abort();
}

void wasm_rt_allocate_memory(
	wasm_rt_memory_t* p_mem,
	uint64_t p_initial,
	uint64_t p_max,
	bool p_is64,
	uint32_t p_pageSize
)
{
	p_mem->page_size = p_pageSize;
	p_mem->pages = p_initial;
	p_mem->max_pages = p_max;
	p_mem->size = p_initial * PAGE;
	p_mem->is64 = p_is64;
	p_mem->data = (uint8_t*) calloc(p_initial, PAGE);
	p_mem->data_end = p_mem->data + p_mem->size;
	if (!p_mem->data) {
		wasm_rt_trap(WASM_RT_TRAP_OOB);
	}
}

uint64_t wasm_rt_grow_memory(wasm_rt_memory_t* p_mem, uint64_t p_delta)
{
	uint64_t old = p_mem->pages;
	uint64_t pages = old + p_delta;
	uint8_t* data;

	if (!p_delta) {
		return old;
	}
	if (pages > p_mem->max_pages || pages > 8192) {
		return (uint32_t) -1;
	}
	data = (uint8_t*) realloc(p_mem->data, (size_t) pages * PAGE);
	if (!data) {
		return (uint32_t) -1;
	}
	memset(data + p_mem->size, 0, (size_t) p_delta * PAGE);
	p_mem->data = data;
	p_mem->pages = pages;
	p_mem->size = pages * PAGE;
	p_mem->data_end = data + p_mem->size;
	return old;
}

void wasm_rt_free_memory(wasm_rt_memory_t* p_mem)
{
	free(p_mem->data);
}

void wasm_rt_allocate_funcref_table(wasm_rt_funcref_table_t* p_table, uint32_t p_elements, uint32_t p_max)
{
	p_table->size = p_elements;
	p_table->max_size = p_max;
	p_table->data = (wasm_rt_funcref_t*) calloc(p_elements, sizeof(wasm_rt_funcref_t));
}

void wasm_rt_free_funcref_table(wasm_rt_funcref_table_t* p_table)
{
	free(p_table->data);
}

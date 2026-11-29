// malloc, calloc, realloc and free on the Windows process heap (HeapAlloc), in the Abla C library link of ablac.exe
// (ABLA_C_LIBRARY abla). It is the allocator the /MT build has, as the UCRT's malloc is the process heap. On the ARM64
// self-build the Abla heap in its place was 6.2% slower than /MT, and this was 0.2% faster and mapped about 300 MB less
// (docs/design/windows-crt-free-compiler.md, step 7).
//
// _aligned_malloc and _aligned_free are here too: LLVM's aligned operator new reaches them (crt-free-start.cpp) for every
// allocation aligned past 16 bytes, its bump allocators' slabs among them, and on the Abla heap they made the ARM64 self-build's
// heap about 90 MB larger than the /MT build's, which has them on the process heap as well.
//
// Written from the Win32 heap API's documentation (HeapAlloc, HeapReAlloc, HeapFree, HeapSize, GetProcessHeap). The Abla C
// library still allocates for itself on the Abla heap (strdup, _wcsdup, its own buffers), and a caller may free such a block
// with free: each block made here carries a tag just before the pointer it gives out (an aligned block its own tag and the
// address HeapAlloc gave), and free and realloc hand an untagged pointer to the Abla heap's own (abla_libc_free,
// abla_libc_realloc in src/static_libc/memory.ab).
#include <stddef.h>
#include <stdint.h>

extern "C" {
__declspec(dllimport) void* __stdcall GetProcessHeap(void);
__declspec(dllimport) void* __stdcall HeapAlloc(void* heap, unsigned long flags, size_t bytes);
__declspec(dllimport) void* __stdcall HeapReAlloc(void* heap, unsigned long flags, void* block, size_t bytes);
__declspec(dllimport) int __stdcall HeapFree(void* heap, unsigned long flags, void* block);
__declspec(dllimport) size_t __stdcall HeapSize(void* heap, unsigned long flags, const void* block);
int* _errno(void);
void abla_libc_free(void* block);
void* abla_libc_realloc(void* block, size_t size);
}

namespace {
const unsigned long heapZeroMemory = 0x00000008;
// The header: 16 bytes, so the pointer keeps HeapAlloc's 16-byte alignment; the tag is its second word.
const size_t header = 16;
const uint64_t tag = 0x48ea9a110c0ffee5ull;

void* tagged(void* base) {
    if (!base) return nullptr;
    char* block = static_cast<char*>(base) + header;
    reinterpret_cast<uint64_t*>(block)[-1] = tag;
    return block;
}

bool ours(void* block) { return reinterpret_cast<const uint64_t*>(block)[-1] == tag; }

// An aligned block: the address HeapAlloc gave in the word before the tag.
const uint64_t alignedTag = 0x48ea9a110c0ffee6ull;

bool aligned(void* block) { return reinterpret_cast<const uint64_t*>(block)[-1] == alignedTag; }

void* alignedBase(void* block) { return reinterpret_cast<void**>(block)[-2]; }

void alignedFree(void* block) {
    void* start = alignedBase(block);
    reinterpret_cast<uint64_t*>(block)[-1] = 0;
    HeapFree(GetProcessHeap(), 0, start);
}

void* base(void* block) { return static_cast<char*>(block) - header; }
}

extern "C" void* malloc(size_t size) {
    if (size > SIZE_MAX - header) return nullptr;
    return tagged(HeapAlloc(GetProcessHeap(), 0, size + header));
}

extern "C" void* calloc(size_t count, size_t size) {
    if (size != 0 && count > (SIZE_MAX - header) / size) return nullptr;
    return tagged(HeapAlloc(GetProcessHeap(), heapZeroMemory, count * size + header));
}

extern "C" void free(void* block) {
    if (!block) return;
    if (aligned(block)) {
        alignedFree(block);
        return;
    }
    if (!ours(block)) {
        abla_libc_free(block);
        return;
    }
    reinterpret_cast<uint64_t*>(block)[-1] = 0;
    HeapFree(GetProcessHeap(), 0, base(block));
}

extern "C" void* realloc(void* block, size_t size) {
    if (!block) return malloc(size);
    if (aligned(block)) {
        // A plain block in its place, with as much of the old one as fits.
        void* fresh = malloc(size);
        if (!fresh) return nullptr;
        size_t held = HeapSize(GetProcessHeap(), 0, alignedBase(block)) -
            static_cast<size_t>(static_cast<char*>(block) - static_cast<char*>(alignedBase(block)));
        size_t kept = held < size ? held : size;
        for (size_t at = 0; at < kept; ++at) static_cast<char*>(fresh)[at] = static_cast<char*>(block)[at];
        alignedFree(block);
        return fresh;
    }
    if (!ours(block)) return abla_libc_realloc(block, size);
    if (size > SIZE_MAX - header) return nullptr;
    return tagged(HeapReAlloc(GetProcessHeap(), 0, base(block), size + header));
}

// The alignment must be a power of two (EINVAL otherwise). HeapAlloc's 16-byte alignment leaves the two words before the
// pointer in [base + 16, base + alignment], so size + alignment bytes hold it.
extern "C" void* _aligned_malloc(size_t size, size_t alignment) {
    if (alignment == 0 || (alignment & (alignment - 1)) != 0) {
        *_errno() = 22;
        return nullptr;
    }
    if (alignment < header) alignment = header;
    if (size > SIZE_MAX - alignment) {
        *_errno() = 12;
        return nullptr;
    }
    char* start = static_cast<char*>(HeapAlloc(GetProcessHeap(), 0, size + alignment));
    if (!start) {
        *_errno() = 12;
        return nullptr;
    }
    uintptr_t at = (reinterpret_cast<uintptr_t>(start) + header + alignment - 1) & ~(static_cast<uintptr_t>(alignment) - 1);
    void* block = reinterpret_cast<void*>(at);
    reinterpret_cast<void**>(block)[-2] = start;
    reinterpret_cast<uint64_t*>(block)[-1] = alignedTag;
    return block;
}

extern "C" void _aligned_free(void* block) {
    if (!block) return;
    if (aligned(block)) alignedFree(block);
    else free(block);
}

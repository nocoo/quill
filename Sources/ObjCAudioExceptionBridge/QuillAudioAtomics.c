#include "QuillAudioAtomics.h"
#include <stdatomic.h>

uint64_t QuillAtomicLoadAcquireU64(const uint64_t *ptr) {
    return atomic_load_explicit((const _Atomic uint64_t *)ptr, memory_order_acquire);
}

void QuillAtomicStoreReleaseU64(uint64_t *ptr, uint64_t value) {
    atomic_store_explicit((_Atomic uint64_t *)ptr, value, memory_order_release);
}

uint64_t QuillAtomicFetchAddRelaxedU64(uint64_t *ptr, uint64_t delta) {
    return atomic_fetch_add_explicit((_Atomic uint64_t *)ptr, delta, memory_order_acq_rel);
}

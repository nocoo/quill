#ifndef QUILL_AUDIO_ATOMICS_H
#define QUILL_AUDIO_ATOMICS_H

#include <stdint.h>

uint64_t QuillAtomicLoadAcquireU64(const uint64_t *ptr);
void QuillAtomicStoreReleaseU64(uint64_t *ptr, uint64_t value);
uint64_t QuillAtomicFetchAddRelaxedU64(uint64_t *ptr, uint64_t delta);

#endif

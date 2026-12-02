/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QVOICE_ENGINE_PIPER_VOICE_H
#define QVOICE_ENGINE_PIPER_VOICE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct piper_voice;

/* The request thread owns the voice until it hands it to its audio worker.
 * One worker at a time may call into Piper and eSpeak. */
struct piper_voice *piper_voice_open(const char *name, const char *model_dir,
                                   const char *espeak_data, unsigned rate);
bool piper_voice_start(struct piper_voice *voice, const char *name,
                       const char *text, unsigned speed);
bool piper_voice_next(struct piper_voice *voice, const float **samples,
                      size_t *count, bool *last);

#ifdef __cplusplus
}
#endif
#endif

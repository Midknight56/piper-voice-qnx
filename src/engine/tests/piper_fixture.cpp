/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include "piper.h"
#include "fixture.h"

#include <cmath>
#include <cstring>
#include <stdexcept>

struct piper_synthesizer {
    unsigned remaining = 0;
    unsigned offset = 0;
    bool fail = false;
    bool wrong_rate = false;
    float samples[301];
};

piper_synthesizer *piper_create(const char *model, const char *, const char *)
{
    if (!std::strstr(model, "/fixture.onnx") && !std::strstr(model, "/backup.onnx"))
        throw std::runtime_error("unknown fixture voice");
    return new piper_synthesizer;
}

void piper_free(piper_synthesizer *synth)
{
    delete synth;
}

piper_synthesize_options piper_default_synthesize_options(piper_synthesizer *)
{
    piper_synthesize_options opts{};
    opts.length_scale = 1.25f;
    return opts;
}

int piper_synthesize_start(piper_synthesizer *synth, const char *text,
                           const piper_synthesize_options *opts)
{
    synth->offset = 0;
    synth->fail = std::strcmp(text, "error") == 0;
    synth->wrong_rate = std::strcmp(text, "wrong rate") == 0;
    if (!*text) {
        synth->remaining = 0;
        return PIPER_OK;
    }
    if (!opts || std::abs(opts->length_scale - 1.0f) > 0.0001f)
        return PIPER_ERR_GENERIC;
    if (std::strcmp(text, "long") == 0)
        synth->remaining = LONG_SAMPLES;
    else if (synth->fail)
        synth->remaining = QV_BLOCK_SAMPLES;
    else
        synth->remaining = SHORT_SAMPLES;
    return PIPER_OK;
}

int piper_synthesize_next(piper_synthesizer *synth, piper_audio_chunk *chunk)
{
    if (synth->fail && !synth->remaining)
        throw std::runtime_error("fixture synthesis error");
    unsigned limit = synth->offset ? 301u : 125u;
    unsigned size = synth->remaining < limit ? synth->remaining : limit;
    for (unsigned i = 0; i < size; ++i)
        synth->samples[i] = fixture_sample(synth->offset + i) / 32768.0f;
    synth->offset += size;
    synth->remaining -= size;
    chunk->sample_rate = synth->wrong_rate ? 16000 : QV_DEFAULT_RATE;
    chunk->samples = synth->samples;
    chunk->num_samples = size;
    chunk->is_last = !synth->remaining && !synth->fail;
    return chunk->is_last ? PIPER_DONE : PIPER_OK;
}

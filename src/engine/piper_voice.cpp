/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include "piper_voice.h"
#include "piper.h"

#include <memory>
#include <string>

struct piper_voice {
    std::string model_dir;
    std::string espeak_data;
    unsigned rate;
    std::string loaded;
    std::unique_ptr<piper_synthesizer, decltype(&piper_free)> synth{
        nullptr, piper_free
    };
};

static bool select_voice(piper_voice &voice, const char *name)
{
    if (voice.synth && voice.loaded == name)
        return true;

    std::string path = voice.model_dir + "/" + name + ".onnx";
    // eSpeak has process wide state. Close the old voice before creating one.
    voice.synth.reset();
    voice.loaded.clear();
    voice.synth.reset(piper_create(path.c_str(), nullptr, voice.espeak_data.c_str()));
    if (!voice.synth)
        return false;

    // The public API reports the model rate in a chunk, even for empty text.
    piper_audio_chunk chunk{};
    if (piper_synthesize_start(voice.synth.get(), "", nullptr) != PIPER_OK)
        return false;
    int status = piper_synthesize_next(voice.synth.get(), &chunk);
    if ((status != PIPER_OK && status != PIPER_DONE) ||
        chunk.sample_rate != static_cast<int>(voice.rate))
        return false;
    voice.loaded = name;
    return true;
}

struct piper_voice *piper_voice_open(const char *name, const char *model_dir,
                                   const char *espeak_data, unsigned rate)
{
    try {
        auto voice = std::make_unique<piper_voice>();
        voice->model_dir = model_dir;
        voice->espeak_data = espeak_data;
        voice->rate = rate;
        return select_voice(*voice, name) ? voice.release() : nullptr;
    } catch (...) {
        return nullptr;
    }
}

bool piper_voice_start(struct piper_voice *voice, const char *name,
                      const char *text, unsigned speed)
{
    try {
        if (!select_voice(*voice, name))
            return false;
        piper_synthesize_options opts = piper_default_synthesize_options(voice->synth.get());
        opts.length_scale *= 100.0f / speed;
        return piper_synthesize_start(voice->synth.get(), text, &opts) == PIPER_OK;
    } catch (...) {
        return false;
    }
}

bool piper_voice_next(struct piper_voice *voice, const float **samples,
                      size_t *count, bool *last)
{
    try {
        piper_audio_chunk chunk{};
        int status = piper_synthesize_next(voice->synth.get(), &chunk);
        if ((status != PIPER_OK && status != PIPER_DONE) ||
            chunk.sample_rate != static_cast<int>(voice->rate) ||
            (chunk.num_samples && !chunk.samples))
            return false;
        *samples = chunk.samples;
        *count = chunk.num_samples;
        // PIPER_DONE can carry the last chunk in this release.
        *last = status == PIPER_DONE || chunk.is_last;
        return true;
    } catch (...) {
        return false;
    }
}

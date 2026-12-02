/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <string.h>

#include "cache.h"
#include "queue.h"

static int valid_sentence(const char *text)
{
    const unsigned char *byte = (const unsigned char *)text;
    const unsigned char *end = memchr(text, '\0', QS_TEXT_MAX + 1);
    if (!end || end == byte) {
        return 0;
    }

    while (byte < end) {
        uint32_t code = *byte++;
        uint32_t minimum;
        unsigned tail;

        if (code < 0x80) {
            if (code == '\n' || code == '\r') {
                return 0;
            }
            continue;
        }
        if (code >= 0xc2 && code <= 0xdf) {
            code &= 0x1f;
            minimum = 0x80;
            tail = 1;
        } else if (code >= 0xe0 && code <= 0xef) {
            code &= 0x0f;
            minimum = 0x800;
            tail = 2;
        } else if (code >= 0xf0 && code <= 0xf4) {
            code &= 0x07;
            minimum = 0x10000;
            tail = 3;
        } else {
            return 0;
        }
        if ((size_t)(end - byte) < tail) {
            return 0;
        }
        for (unsigned i = 0; i < tail; ++i) {
            if ((*byte & 0xc0) != 0x80) {
                return 0;
            }
            code = (code << 6) | (*byte++ & 0x3f);
        }
        if (code < minimum || code > 0x10ffff ||
            (code >= 0xd800 && code <= 0xdfff)) {
            return 0;
        }
    }
    return 1;
}

static int valid_voice(const char *voice)
{
    static const char allowed[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-";
    const char *end = memchr(voice, '\0', QS_VOICE_MAX + 1);
    return end && end != voice && strspn(voice, allowed) == (size_t)(end - voice);
}

static int valid_lane(enum qv_lane lane)
{
    return lane == QV_SAY || lane == QV_ALERT;
}

static unsigned lane_capacity(enum qv_lane lane)
{
    return lane == QV_ALERT ? QV_ALERT_CAP : QV_SAY_CAP;
}

static struct qv_request *lane_slots(struct qv_queue *queue, enum qv_lane lane)
{
    return lane == QV_ALERT ? queue->alert : queue->say;
}

void qv_queue_init(struct qv_queue *queue)
{
    *queue = (struct qv_queue){ .next_id = 1 };
}

int qv_queue_push(struct qv_queue *queue, const struct qv_request *request, qs_id *id_out)
{
    if (!queue || !request || !id_out || !valid_lane(request->lane) ||
        request->rate < 50 || request->rate > 200 || request->volume > 100 ||
        !valid_sentence(request->text) || !valid_voice(request->voice)) {
        return QS_INVALID;
    }

    enum qv_lane lane = request->lane;
    unsigned capacity = lane_capacity(lane);
    if (queue->count[lane] == capacity || queue->next_id == 0) {
        return QS_FULL;
    }

    unsigned tail = (queue->head[lane] + queue->count[lane]) % capacity;
    struct qv_request *slot = &lane_slots(queue, lane)[tail];
    *slot = *request;
    slot->id = queue->next_id++;
    ++queue->count[lane];
    *id_out = slot->id;
    return QS_OK;
}

int qv_queue_pop(struct qv_queue *queue, enum qv_lane lane, struct qv_request *out)
{
    if (!queue || !out || !valid_lane(lane)) {
        return QS_INVALID;
    }
    if (!queue->count[lane]) {
        return QS_UNAVAILABLE;
    }

    unsigned head = queue->head[lane];
    *out = lane_slots(queue, lane)[head];
    queue->head[lane] = (head + 1) % lane_capacity(lane);
    --queue->count[lane];
    return QS_OK;
}

const struct qv_cache_entry *qv_cache_find(const struct qv_cache *bank, const char *text)
{
    if (!bank || !text) {
        return NULL;
    }
    for (unsigned i = 0; i < bank->count; ++i) {
        if (strcmp(bank->entry[i].text, text) == 0) {
            return &bank->entry[i];
        }
    }
    return NULL;
}

int qv_cache_add(struct qv_cache *bank, const struct qv_cache_entry *entry)
{
    if (!bank || !entry || !valid_sentence(entry->text) ||
        !entry->path[0] || !memchr(entry->path, '\0', sizeof entry->path) ||
        qv_cache_find(bank, entry->text)) {
        return QS_INVALID;
    }
    if (bank->count == QV_CACHE_CAP) {
        return QS_FULL;
    }

    bank->entry[bank->count++] = *entry;
    return QS_OK;
}

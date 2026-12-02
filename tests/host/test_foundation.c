/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <stdio.h>
#include <string.h>
#include "qspeech.h"
#include "qvoice_msgs.h"
#include "queue.h"
#include "lanes.h"
#include "cache.h"
#include "fade.h"

static int ring_layout(void)
{
    struct qv_ring ring;
    return sizeof ring.slot[0].samples == 2 * QV_BLOCK_SAMPLES &&
           sizeof ring.slot / sizeof ring.slot[0] == QV_RING_SLOTS &&
           QV_BLOCK_SAMPLES == 256 && QV_RING_SLOTS == 8 &&
           QV_DEFAULT_RATE == 22050 && QS_TEXT_MAX == 512;
}

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL T4 at line %d (%s)\n", __LINE__, #condition); \
        return 0; \
    } \
} while (0)

static int queue_boundaries(void)
{
    struct qv_queue queue;
    struct qv_request request = {
        .id = 999, .text = "Sentence", .voice = "en_US-test.small",
        .rate = 50, .volume = 0
    };
    struct qv_request out;
    qs_id id = 0;

    qv_queue_init(&queue);
    for (unsigned i = 0; i < QV_SAY_CAP; ++i) {
        CHECK(qv_queue_push(&queue, &request, &id) == QS_OK);
        CHECK(id == i + 1);
    }
    CHECK(qv_queue_push(&queue, &request, &id) == QS_FULL);
    CHECK(id == QV_SAY_CAP);
    request.lane = QV_ALERT;
    request.rate = 200;
    request.volume = 100;
    strcpy(request.text, "Alert");
    for (unsigned i = 0; i < QV_ALERT_CAP; ++i) {
        CHECK(qv_queue_push(&queue, &request, &id) == QS_OK);
        CHECK(id == QV_SAY_CAP + i + 1);
    }
    CHECK(qv_queue_push(&queue, &request, &id) == QS_FULL);
    CHECK(id == QV_SAY_CAP + QV_ALERT_CAP);

    CHECK(qv_queue_pop(&queue, QV_SAY, &out) == QS_OK);
    CHECK(out.id == 1 && out.lane == QV_SAY);
    CHECK(strcmp(out.text, "Sentence") == 0 && out.rate == 50 && out.volume == 0);
    CHECK(strcmp(out.voice, "en_US-test.small") == 0);
    CHECK(qv_queue_pop(&queue, QV_ALERT, &out) == QS_OK);
    CHECK(out.id == QV_SAY_CAP + 1 && out.lane == QV_ALERT);
    CHECK(strcmp(out.text, "Alert") == 0 && out.rate == 200 && out.volume == 100);
    CHECK(qv_queue_push(&queue, &request, &id) == QS_OK);
    CHECK(id == QV_SAY_CAP + QV_ALERT_CAP + 1);
    request.lane = QV_SAY;
    CHECK(qv_queue_push(&queue, &request, &id) == QS_OK);
    CHECK(id == QV_SAY_CAP + QV_ALERT_CAP + 2);
    for (qs_id expected = 2; expected <= QV_SAY_CAP; ++expected) {
        CHECK(qv_queue_pop(&queue, QV_SAY, &out) == QS_OK && out.id == expected);
    }
    CHECK(qv_queue_pop(&queue, QV_SAY, &out) == QS_OK && out.id == id);
    for (qs_id expected = QV_SAY_CAP + 2; expected < id; ++expected) {
        CHECK(qv_queue_pop(&queue, QV_ALERT, &out) == QS_OK && out.id == expected);
    }
    CHECK(qv_queue_pop(&queue, QV_SAY, &out) == QS_UNAVAILABLE && out.id == id - 1);
    CHECK(qv_queue_pop(&queue, QV_ALERT, &out) == QS_UNAVAILABLE && out.id == id - 1);
    CHECK(qv_queue_pop(&queue, (enum qv_lane)2, &out) == QS_INVALID);
    CHECK(out.id == id - 1);

    const qs_id last_id = id;
    const struct qv_request valid = request;
    const struct qv_request invalid[] = {
        { .lane = (enum qv_lane)2, .text = "A", .voice = "voice", .rate = 100 },
        { .text = "", .voice = "voice", .rate = 100 },
        { .text = "A\nB", .voice = "voice", .rate = 100 },
        { .text = "A\rB", .voice = "voice", .rate = 100 },
        { .text = "\xC0\x80", .voice = "voice", .rate = 100 },
        { .text = "\xED\xA0\x80", .voice = "voice", .rate = 100 },
        { .text = "\xF4\x90\x80\x80", .voice = "voice", .rate = 100 },
        { .text = "\xE2\x82", .voice = "voice", .rate = 100 },
        { .text = "A", .voice = "", .rate = 100 },
        { .text = "A", .voice = "bad/voice", .rate = 100 },
        { .text = "A", .voice = "voice", .rate = 49 },
        { .text = "A", .voice = "voice", .rate = 201 },
        { .text = "A", .voice = "voice", .rate = 100, .volume = 101 }
    };
    for (size_t i = 0; i < sizeof invalid / sizeof invalid[0]; ++i) {
        CHECK(qv_queue_push(&queue, &invalid[i], &id) == QS_INVALID);
        CHECK(id == last_id);
    }
    memset(request.text, 'x', sizeof request.text);
    CHECK(qv_queue_push(&queue, &request, &id) == QS_INVALID && id == last_id);
    request.text[QS_TEXT_MAX] = '\0';
    memset(request.voice, 'v', sizeof request.voice);
    CHECK(qv_queue_push(&queue, &request, &id) == QS_INVALID && id == last_id);
    request.voice[QS_VOICE_MAX] = '\0';
    CHECK(qv_queue_push(&queue, &request, &id) == QS_OK && id == last_id + 1);
    CHECK(qv_queue_pop(&queue, QV_SAY, &out) == QS_OK);
    CHECK(strcmp(out.text, request.text) == 0 && strcmp(out.voice, request.voice) == 0);

    request = valid;
    strcpy(request.text, "\xC3\xA9\xE2\x82\xAC\xF0\x9F\xA6\x8A");
    queue.next_id = UINT64_MAX;
    CHECK(qv_queue_push(&queue, &request, &id) == QS_OK && id == UINT64_MAX);
    request.lane = QV_ALERT;
    CHECK(qv_queue_push(&queue, &request, &id) == QS_FULL && id == UINT64_MAX);
    CHECK(qv_queue_pop(&queue, QV_SAY, &out) == QS_OK && out.id == UINT64_MAX);
    CHECK(qv_queue_pop(&queue, QV_ALERT, &out) == QS_UNAVAILABLE);
    return 1;
}

static int lane_boundaries(void)
{
    struct qv_queue queue;
    struct qv_request request = { .text = "Say", .voice = "voice", .rate = 100 };
    struct qv_request active;
    qs_id first_say, next_say, first_alert, next_alert;

    qv_queue_init(&queue);
    CHECK(qv_lane_next(&queue, NULL) == QV_IDLE);
    CHECK(qv_queue_push(&queue, &request, &first_say) == QS_OK);
    CHECK(qv_queue_push(&queue, &request, &next_say) == QS_OK);
    CHECK(qv_lane_next(&queue, NULL) == QV_START_SAY);
    CHECK(qv_queue_pop(&queue, QV_SAY, &active) == QS_OK);
    CHECK(active.id == first_say && qv_lane_next(&queue, &active) == QV_CONTINUE);

    request.lane = QV_ALERT;
    CHECK(qv_queue_push(&queue, &request, &first_alert) == QS_OK);
    CHECK(qv_queue_push(&queue, &request, &next_alert) == QS_OK);
    CHECK(qv_lane_next(&queue, NULL) == QV_START_ALERT);
    CHECK(qv_lane_next(&queue, &active) == QV_CUT_TO_ALERT);
    CHECK(qv_lane_next(&queue, &active) == QV_CUT_TO_ALERT);
    CHECK(active.id == first_say);

    /* A fake output driver closes the old ID and advances at the block edge. */
    const struct qs_event end = { .id = active.id, .kind = QS_ENDED, .reason = QS_CUT };
    const struct qv_block pending[] = {
        { .id = first_say, .count = 1, .samples = { 700 } },
        { .id = first_alert, .count = 1, .samples = { 1200 } }
    };
    CHECK(qv_queue_pop(&queue, QV_ALERT, &active) == QS_OK && active.id == first_alert);
    int played = 0;
    for (size_t i = 0; i < sizeof pending / sizeof pending[0]; ++i) {
        if (pending[i].id == active.id) {
            played += pending[i].samples[0];
        }
    }
    CHECK(end.id == first_say && end.kind == QS_ENDED && end.reason == QS_CUT);
    CHECK(played == 1200);
    CHECK(qv_lane_next(&queue, &active) == QV_CONTINUE);
    CHECK(qv_lane_next(&queue, NULL) == QV_START_ALERT);
    CHECK(qv_queue_pop(&queue, QV_ALERT, &active) == QS_OK && active.id == next_alert);
    CHECK(qv_lane_next(&queue, NULL) == QV_START_SAY);
    CHECK(qv_queue_pop(&queue, QV_SAY, &active) == QS_OK && active.id == next_say);
    CHECK(qv_lane_next(&queue, NULL) == QV_IDLE);
    return 1;
}

static int cache_lookup(void)
{
    struct qv_cache bank = {0};
    struct qv_cache_entry entry = {
        .text = "Evacuate", .path = "alerts/evacuate.wav", .sha256 = { 0, 9, 255, 42 }
    };
    uint8_t expected_hash[32];
    memcpy(expected_hash, entry.sha256, sizeof expected_hash);
    CHECK(qv_cache_find(&bank, entry.text) == NULL);
    CHECK(qv_cache_add(&bank, &entry) == QS_OK);
    entry.sha256[0] = 17;
    strcpy(entry.path, "other.wav");
    CHECK(qv_cache_add(&bank, &entry) == QS_INVALID);
    const struct qv_cache_entry *found = qv_cache_find(&bank, entry.text);
    CHECK(found && strcmp(found->path, "alerts/evacuate.wav") == 0);
    CHECK(memcmp(found->sha256, expected_hash, sizeof expected_hash) == 0);
    CHECK(qv_cache_find(&bank, "evacuate") == NULL);
    CHECK(qv_cache_find(&bank, "Evacuate now") == NULL);

    entry.text[0] = '\0';
    CHECK(qv_cache_add(&bank, &entry) == QS_INVALID);
    memset(entry.text, 'a', sizeof entry.text);
    CHECK(qv_cache_add(&bank, &entry) == QS_INVALID);
    strcpy(entry.text, "Another alert");
    entry.path[0] = '\0';
    CHECK(qv_cache_add(&bank, &entry) == QS_INVALID);
    memset(entry.path, 'p', sizeof entry.path);
    CHECK(qv_cache_add(&bank, &entry) == QS_INVALID);
    entry.path[QV_PATH_MAX] = '\0';
    for (unsigned i = 1; i < QV_CACHE_CAP; ++i) {
        snprintf(entry.text, sizeof entry.text, "Alert %u", i);
        CHECK(qv_cache_add(&bank, &entry) == QS_OK);
    }
    CHECK(qv_cache_find(&bank, entry.text) != NULL);
    CHECK(qv_cache_add(&bank, &entry) == QS_INVALID);
    strcpy(entry.text, "One more");
    CHECK(qv_cache_add(&bank, &entry) == QS_FULL);
    CHECK(qv_cache_find(&bank, entry.text) == NULL && bank.count == QV_CACHE_CAP);
    CHECK(qv_cache_find(&bank, "Evacuate") == found);
    return 1;
}

static int fade_endpoints(void)
{
    int16_t samples[] = { INT16_MAX, INT16_MIN, 7, 4, 123 };
    qv_fade_out(NULL, 0);
    qv_fade_out(samples, 0);
    CHECK(samples[0] == INT16_MAX);
    qv_fade_out(samples, 4);
    CHECK(samples[0] == INT16_MAX && samples[1] == -21845 && samples[2] == 2);
    CHECK(samples[3] == 0 && samples[4] == 123);
    qv_fade_out(samples, 1);
    CHECK(samples[0] == 0 && samples[1] == -21845);

    int16_t block[QV_BLOCK_SAMPLES];
    for (size_t i = 0; i < QV_BLOCK_SAMPLES; ++i) {
        block[i] = INT16_MIN;
    }
    qv_fade_out(block, QV_BLOCK_SAMPLES);
    CHECK(block[0] == INT16_MIN && block[1] == -32639);
    CHECK(block[QV_BLOCK_SAMPLES - 1] == 0);
    return 1;
}

int main(void)
{
    int ring_ok = ring_layout();
    puts(ring_ok ? "PASS ring layout" : "FAIL ring layout");
    int core_ok = queue_boundaries() && lane_boundaries() &&
                  cache_lookup() && fade_endpoints();
    puts(core_ok ? "PASS T4 queue, lanes, cache and fade" :
                   "FAIL T4 queue, lanes, cache and fade");
    return ring_ok && core_ok ? 0 : 1;
}

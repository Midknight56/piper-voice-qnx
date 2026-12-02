/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "alert.h"
#include "cache.h"

#define DIGEST_BYTES 32u
#define BANK_BYTES (8u * 1024u * 1024u)
#define MANIFEST_BYTES (QV_CACHE_CAP * (2 * DIGEST_BYTES + QV_PATH_MAX + QS_TEXT_MAX + 3))

typedef unsigned char *(*sha256_fn)(const unsigned char *, size_t, unsigned char *);

struct qv_alert_bank {
    struct qv_cache index;
    struct qv_alert_clip clip[QV_CACHE_CAP];
    unsigned refs;
};

static int read_file(int dir, const char *path, size_t limit, uint8_t **data, size_t *size)
{
    int fd = openat(dir, path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd == -1)
        return errno;
    struct stat info;
    int status = fstat(fd, &info) == -1 ? errno : 0;
    if (status == 0 && (!S_ISREG(info.st_mode) || info.st_size <= 0 ||
                        (uintmax_t)info.st_size > limit))
        status = EINVAL;
    if (status == 0) {
        *size = (size_t)info.st_size;
        *data = malloc(*size + 1);
        if (!*data)
            status = ENOMEM;
    }
    for (size_t offset = 0; status == 0;) {
        ssize_t count = read(fd, *data + offset, *size + 1 - offset);
        if (count < 0 && errno == EINTR)
            continue;
        if (count < 0)
            status = errno;
        else if (!count) {
            status = offset == *size ? 0 : EINVAL;
            break;
        } else if ((offset += (size_t)count) > *size)
            status = EINVAL;
    }
    close(fd);
    if (status) {
        free(*data);
        *data = NULL;
    }
    return status;
}

static uint32_t le16(const uint8_t *bytes)
{
    return bytes[0] | (uint32_t)bytes[1] << 8;
}

static uint32_t le32(const uint8_t *bytes)
{
    return le16(bytes) | le16(bytes + 2) << 16;
}

static int read_wav(uint8_t *bytes, size_t size, unsigned rate, size_t *samples)
{
    if (size < 12 || memcmp(bytes, "RIFF", 4) || le32(bytes + 4) != size - 8 ||
        memcmp(bytes + 8, "WAVE", 4))
        return EINVAL;
    const uint8_t *audio = NULL;
    size_t audio_bytes = 0;
    bool format = false;
    for (size_t pos = 12; pos < size;) {
        const uint8_t *chunk = bytes + pos;
        if (size - pos < 8)
            return EINVAL;
        size_t count = le32(chunk + 4);
        pos += 8;
        if (count > size - pos || (count & 1) > size - pos - count)
            return EINVAL;
        const uint8_t *body = bytes + pos;
        if (memcmp(chunk, "fmt ", 4) == 0) {
            if (format || audio || count < 16 || le16(body) != 1 || le16(body + 2) != 1 ||
                le32(body + 4) != rate || le32(body + 8) != rate * 2 ||
                le16(body + 12) != 2 || le16(body + 14) != 16)
                return EINVAL;
            format = true;
        } else if (memcmp(chunk, "data", 4) == 0) {
            if (audio || !format || !count || (count & 1))
                return EINVAL;
            audio = body;
            audio_bytes = count;
        }
        pos += count + (count & 1);
    }
    if (!audio)
        return EINVAL;
    memmove(bytes, audio, audio_bytes);
    *samples = audio_bytes / sizeof(int16_t);
    return 0;
}

static int hex_digit(char c)
{
    if (c >= '0' && c <= '9')
        return c - '0';
    if (c >= 'a' && c <= 'f')
        return c - 'a' + 10;
    if (c >= 'A' && c <= 'F')
        return c - 'A' + 10;
    return -1;
}

static int parse_entry(char *line, struct qv_cache_entry *entry)
{
    char *path = strchr(line, '\t');
    if (!path || (size_t)(path - line) != 2 * DIGEST_BYTES)
        return EINVAL;
    ++path;
    char *text = strchr(path, '\t');
    if (!text || text == path || (size_t)(text - path) > QV_PATH_MAX ||
        strlen(text + 1) > QS_TEXT_MAX)
        return EINVAL;
    for (unsigned i = 0; i < DIGEST_BYTES; ++i) {
        int high = hex_digit(line[2 * i]);
        int low = hex_digit(line[2 * i + 1]);
        if (high < 0 || low < 0)
            return EINVAL;
        entry->sha256[i] = (uint8_t)(high * 16 + low);
    }
    memcpy(entry->path, path, (size_t)(text - path));
    strcpy(entry->text, text + 1);
    return 0;
}

static int load_entry(struct qv_alert_bank *bank, char *line, int dir,
                      unsigned rate, size_t *remaining, sha256_fn sha256)
{
    struct qv_cache_entry entry = {0};
    unsigned slot = bank->index.count;
    int status = parse_entry(line, &entry);
    if (status || qv_cache_add(&bank->index, &entry) != QS_OK)
        return EINVAL;
    uint8_t *bytes = NULL;
    size_t size;
    status = read_file(dir, entry.path, *remaining, &bytes, &size);
    if (status)
        return status;
    uint8_t digest[DIGEST_BYTES];
    size_t count;
    if (!sha256(bytes, size, digest) || memcmp(digest, entry.sha256, sizeof digest))
        status = EINVAL;
    else
        status = read_wav(bytes, size, rate, &count);
    if (status) {
        free(bytes);
        return status;
    }
    *remaining -= size;
    bank->clip[slot] = (struct qv_alert_clip){bank, (int16_t *)bytes, count};
    return 0;
}

static int load_manifest(struct qv_alert_bank *bank, int dir, const char *name,
                         unsigned rate, sha256_fn sha256)
{
    uint8_t *data = NULL;
    size_t size;
    int status = read_file(dir, name, MANIFEST_BYTES, &data, &size);
    if (status)
        return status;
    if (data[size - 1] != '\n' || memchr(data, 0, size))
        status = EINVAL;
    data[size] = 0;
    size_t remaining = BANK_BYTES;
    char *line = (char *)data;
    while (status == 0 && *line) {
        char *end = strchr(line, '\n');
        *end = 0;
        status = load_entry(bank, line, dir, rate, &remaining, sha256);
        line = end + 1;
    }
    free(data);
    return status;
}

int qv_alert_load(const char *path, unsigned rate, struct qv_alert_bank **result)
{
    if (!path || !*path)
        return ENOENT;
    char *copy = strdup(path);
    if (!copy)
        return ENOMEM;
    char *slash = strrchr(copy, '/');
    const char *name = slash ? slash + 1 : copy;
    if (slash)
        *slash = 0;
    const char *folder = !slash ? "." : slash == copy ? "/" : copy;
    int dir = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    int status = dir == -1 ? errno : 0;
    void *crypto = NULL;
    struct qv_alert_bank *bank = NULL;
    if (!status) {
        crypto = dlopen("/usr/lib/libcrypto.so.3", RTLD_NOW | RTLD_LOCAL);
        sha256_fn sha256 = crypto ? (sha256_fn)dlsym(crypto, "SHA256") : NULL;
        if (!sha256)
            status = ENOSYS;
        else if (!(bank = calloc(1, sizeof *bank)))
            status = ENOMEM;
        else {
            bank->refs = 1;
            status = load_manifest(bank, dir, name, rate, sha256);
        }
        if (crypto)
            dlclose(crypto);
        close(dir);
    }
    free(copy);
    if (status)
        qv_alert_put(bank);
    else
        *result = bank;
    return status;
}

const struct qv_alert_clip *qv_alert_find(struct qv_alert_bank *bank, const char *text)
{
    const struct qv_cache_entry *entry = bank ? qv_cache_find(&bank->index, text) : NULL;
    return entry ? &bank->clip[entry - bank->index.entry] : NULL;
}

void qv_alert_keep(const struct qv_alert_clip *clip)
{
    if (clip)
        ++clip->bank->refs;
}

void qv_alert_put(struct qv_alert_bank *bank)
{
    if (!bank || --bank->refs)
        return;
    for (unsigned i = 0; i < bank->index.count; ++i)
        free((void *)bank->clip[i].samples);
    free(bank);
}

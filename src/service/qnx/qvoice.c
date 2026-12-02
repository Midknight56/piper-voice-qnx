/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/iofunc.h>
#include <sys/dispatch.h>
#include <sys/slog2.h>
#include "qspeech.h"

static slog2_buffer_t speech_log;

static int say_write(resmgr_context_t *ctp, io_write_t *msg, iofunc_ocb_t *ocb)
{
    char text[QS_TEXT_MAX + 2];
    int status = iofunc_write_verify(ctp, msg, ocb, NULL);
    if (status != EOK)
        return status;
    if (msg->i.xtype != _IO_XTYPE_NONE)
        return ENOSYS;
    size_t bytes = _IO_WRITE_GET_NBYTES(msg);
    if (bytes > QS_TEXT_MAX + 1)
        return EMSGSIZE;
    ssize_t got = resmgr_msgread(ctp, text, bytes, sizeof(msg->i));
    if (got < 0)
        return errno;
    if ((size_t)got != bytes)
        return EBADMSG;
    size_t len = bytes;
    if (len && text[len - 1] == '\n')
        --len;
    if (!len || len > QS_TEXT_MAX || memchr(text, 0, len) ||
        memchr(text, '\r', len) || memchr(text, '\n', len))
        return EINVAL;
    text[len] = 0;
    if (slog2c(speech_log, 0, SLOG2_INFO, text) == -1 ||
        puts(text) == EOF || fflush(stdout) == EOF)
        return EIO;
    _IO_SET_WRITE_NBYTES(ctp, bytes);
    return _RESMGR_NPARTS(0);
}

int main(void)
{
    slog2_buffer_set_config_t log_config = {
        .num_buffers = 1, .buffer_set_name = "qvoice",
        .verbosity_level = SLOG2_INFO, .buffer_config = {{ "speech", 2 }}
    };
    if (slog2_register(&log_config, &speech_log, 0) == -1) {
        perror("slog2_register");
        return EXIT_FAILURE;
    }
    dispatch_t *dispatch = dispatch_create();
    if (!dispatch) {
        perror("dispatch_create");
        return EXIT_FAILURE;
    }
    resmgr_connect_funcs_t connect;
    resmgr_io_funcs_t io;
    iofunc_attr_t attr;
    iofunc_func_init(_RESMGR_CONNECT_NFUNCS, &connect, _RESMGR_IO_NFUNCS, &io);
    io.write = say_write;
    iofunc_attr_init(&attr, S_IFCHR | 0666, NULL, NULL);
    if (resmgr_attach(dispatch, NULL, QS_SAY_PATH, _FTYPE_ANY, 0,
                      &connect, &io, &attr) == -1) {
        perror("resmgr_attach");
        return EXIT_FAILURE;
    }
    dispatch_context_t *ctx = dispatch_context_alloc(dispatch);
    if (!ctx) {
        perror("dispatch_context_alloc");
        return EXIT_FAILURE;
    }
    for (;;) {
        dispatch_context_t *next = dispatch_block(ctx);
        if (!next) {
            if (errno == EINTR)
                continue;
            perror("dispatch_block");
            return EXIT_FAILURE;
        }
        ctx = next;
        dispatch_handler(ctx);
    }
}

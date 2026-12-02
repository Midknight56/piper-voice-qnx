# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
CPPFLAGS += -Iinclude -Isrc/service/core -Isrc/ipc
CFLAGS += -std=c11 -Wall -Wextra -Werror
CORE := $(wildcard src/service/core/*.c)
HEADERS := $(wildcard include/*.h src/service/core/*.h src/ipc/*.h src/service/qnx/*.h)
HOST_SRC := $(wildcard tests/host/*.c) $(CORE)
SERVICE_SRC := src/service/qnx/qvoice.c src/service/qnx/service.c src/service/qnx/output.c src/service/qnx/alert.c $(CORE)
TOOL_SRC := src/tools/build.sh src/tools/qspeech.c src/tools/speechctl.c include/qspeech.h Makefile
TOOL_ARCHES := x86_64 aarch64
TOOLS := $(foreach arch,$(TOOL_ARCHES),build/qnx-$(arch)/libqspeech.a build/qnx-$(arch)/speechctl)
.PHONY: all host-test tools
all: build/host/test_foundation build/qnx-x86_64/qvoice build/qnx-aarch64/qvoice tools

tools: $(TOOLS)

build/qnx-x86_64/libqspeech.a build/qnx-x86_64/speechctl &: $(TOOL_SRC)
	bash src/tools/build.sh $(@D) x86_64

build/qnx-aarch64/libqspeech.a build/qnx-aarch64/speechctl &: $(TOOL_SRC)
	bash src/tools/build.sh $(@D) aarch64

build/host/test_foundation: $(HOST_SRC) $(HEADERS) Makefile
	mkdir -p $(@D)
	$(CC) $(CPPFLAGS) $(CFLAGS) $(HOST_SRC) -o $@

host-test: build/host/test_foundation
	./$<

build/qnx-x86_64/qvoice: VARIANT = gcc_ntox86_64
build/qnx-aarch64/qvoice: VARIANT = gcc_ntoaarch64le
build/qnx-x86_64/qvoice build/qnx-aarch64/qvoice: $(SERVICE_SRC) $(HEADERS) Makefile
	mkdir -p $(@D)
	qcc -V$(VARIANT) $(CPPFLAGS) $(CFLAGS) -D_QNX_SOURCE $(SERVICE_SRC) -lslog2 -lasound -o $@

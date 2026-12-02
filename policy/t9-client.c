/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/neutrino.h>
#include <sys/mman.h>
#include <unistd.h>
#include "qvoice_msgs.h"

static void require(int ok, const char *reason)
{
    if (!ok) {
        fprintf(stderr, "FAIL T9: %s (errno %d)\n", reason, errno);
        exit(1);
    }
}

static void engine(void)
{
    int fd = name_open(QV_SERVER, 0);
    int chid = ChannelCreate(0);
    require(fd >= 0 && chid >= 0, "connect test engine");
    struct qv_hello hello = {
        {QV_HELLO, QV_PROTOCOL, sizeof hello, 0, 0}, chid, QV_DEFAULT_RATE
    };
    struct qv_welcome welcome;
    require(MsgSend(fd, &hello, sizeof hello, &welcome, sizeof welcome) == 0,
            "register test engine");
    int shm = shm_open(welcome.shm_name, O_RDWR, 0);
    require(shm >= 0, "open test engine ring");
    struct qv_ring *ring = mmap(NULL, sizeof *ring, PROT_READ | PROT_WRITE,
                                MAP_SHARED, shm, 0);
    require(ring != MAP_FAILED, "map test engine ring");
    close(shm);
    struct qv_header beat = {
        QV_HEARTBEAT, QV_PROTOCOL, sizeof beat, welcome.session, 0
    };
    for (;;) {
        require(MsgSend(fd, &beat, sizeof beat, NULL, 0) == 0, "send heartbeat");
        uint64_t limit = 100000000;
        struct qv_synth job;
        require(TimerTimeout(CLOCK_MONOTONIC, _NTO_TIMEOUT_RECEIVE,
                             NULL, &limit, NULL) == 0, "set receive limit");
        int rid = MsgReceive(chid, &job, sizeof job, NULL);
        if (rid == -1 && errno == ETIMEDOUT)
            continue;
        require(rid > 0 && job.h.type == QV_SYNTH, "receive speech request");
        require(MsgReply(rid, 0, NULL, 0) == 0, "accept speech request");
        if (__atomic_load_n(&ring->write_idx, __ATOMIC_RELAXED) == 0) {
            ring->slot[0] = (struct qv_block){.id = job.id, .count = QV_BLOCK_SAMPLES};
            __atomic_store_n(&ring->write_idx, 1, __ATOMIC_RELEASE);
        }
    }
}

static void normal(void)
{
    int events = open(QS_EVENTS_PATH, O_RDONLY);
    struct qs_event event = {0};
    qs_id id = 0;
    require(events >= 0, "open event stream");
    require(qs_read_event(events, &event, 0) == QS_TIMEOUT, "poll empty events");
    require(qs_read_event(events, &event, 15) == QS_TIMEOUT, "wait on empty events");
    require(qs_set_voice("en_US-joe-medium") == QS_OK, "set voice");
    require(qs_set_rate(125) == QS_OK && qs_set_volume(80) == QS_OK, "set rate and volume");
    require(qs_set_rate(201) == QS_INVALID && qs_set_volume(101) == QS_INVALID &&
            qs_set_voice("bad/name") == QS_INVALID, "reject invalid settings");
    int status = QS_UNAVAILABLE;
    for (int i = 0; i < 50 && status == QS_UNAVAILABLE; ++i) {
        status = qs_say("Test sentence\n", &id);
        if (status == QS_UNAVAILABLE)
            usleep(100000);
    }
    require(status == QS_OK && id != 0, "accept normal speech and return receipt");
    require(qs_read_event(events, &event, 2000) == QS_OK &&
            event.id == id && event.kind == QS_STARTED && event.reason == QS_NONE,
            "read start event");
    require(qs_wait_idle(0) == QS_TIMEOUT && qs_wait_idle(15) == QS_TIMEOUT,
            "busy service does not report idle");
    require(qs_stop() == QS_OK && qs_wait_idle(2000) == QS_OK, "stop and wait for idle");
    require(qs_read_event(events, &event, 2000) == QS_OK &&
            event.id == id && event.kind == QS_ENDED && event.reason == QS_STOPPED,
            "read stopped event");
    require(qs_read_event(events, &event, 2000) == QS_OK &&
            event.kind == QS_EMPTY && event.id == 0 && event.reason == QS_NONE,
            "read empty event");
    close(events);
    puts("PASS C client receipt, settings, events and wait");
}

static void fill(void)
{
    unsigned count = 0;
    qs_id id = 0;
    while (count < 34) {
        id = 0;
        int status = qs_say("Queued sentence", &id);
        if (status == QS_FULL) {
            require(id == 0 && count >= 31, "full queue preserves the receipt slot");
            puts("PASS C client with full queue");
            return;
        }
        require(status == QS_OK && id > 0, "fill speech queue");
        ++count;
    }
    require(0, "queue never reported full");
}

static void access_check(int allowed)
{
    require(setgroups(0, NULL) == 0, "clear inherited groups");
    if (!allowed) {
        struct passwd *ordinary = getpwnam("qnxuser");
        require(ordinary && ordinary->pw_uid != geteuid(), "find ordinary identity");
        require(setgid(ordinary->pw_gid) == 0 && setuid(ordinary->pw_uid) == 0,
                "use ordinary identity");
        int say = open(QS_SAY_PATH, O_RDWR);
        require(say >= 0, "ordinary identity can open normal speech");
        close(say);
    }
    int fd = open(QS_ALERT_PATH, O_RDWR);
    if (allowed) {
        require(fd >= 0, "alert identity opens the endpoint");
        close(fd);
        qs_id id = 0;
        require(qs_alert("Alert access test", &id) == QS_OK && id != 0,
                "alert identity submits with a receipt");
        puts("PASS alert identity opens and submits");
    } else {
        require(fd == -1 && (errno == EACCES || errno == EPERM),
                "ordinary identity refused at open");
        require(qs_alert("Alert access test", NULL) == QS_DENIED,
                "ordinary client receives denied");
        puts("PASS ordinary identity refused at open");
    }
}

int main(int argc, char **argv)
{
    if (argc == 5) {
        require(!strcmp(argv[1], "en_US-joe-medium") &&
                argv[2][0] == '/' && argv[3][0] == '/' &&
                !strcmp(argv[4], "22050"), "start engine with configured values");
        engine();
    }
    require(argc == 2, "specify test mode");
    if (!strcmp(argv[1], "engine"))
        engine();
    else if (!strcmp(argv[1], "normal"))
        normal();
    else if (!strcmp(argv[1], "full"))
        fill();
    else if (!strcmp(argv[1], "deny"))
        access_check(0);
    else if (!strcmp(argv[1], "alert"))
        access_check(1);
    else if (!strcmp(argv[1], "absent")) {
        qs_id id = 7;
        require(qs_say("Absent", &id) == QS_UNAVAILABLE && id == 7,
                "absent service preserves the receipt slot");
        require(qs_wait_idle(0) == QS_UNAVAILABLE, "absent service cannot be idle");
        require(qs_say("Invalid\ntext", NULL) == QS_INVALID, "reject interior line break");
        puts("PASS C client with service absent");
    } else {
        require(0, "unknown test mode");
    }
    return 0;
}

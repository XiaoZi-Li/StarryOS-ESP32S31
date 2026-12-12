// Build with tools/build_smp_stress.sh. Usage: smp_stress [rounds]
// Compare identical integer work on CPU 0 and on a pinned CPU 0/1 pair.
#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

enum { ITERATIONS = 3000000, INCREMENTS = 4096, LOCKS = 128 };
enum phase { NEW, READY, START, FINISHED, STRESS };

struct trial {
    atomic_uint phase;
    uint32_t seed;
    uint32_t result;
    atomic_uint increments;
    unsigned locked;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void check(int err, const char *operation)
{
    if (err) {
        fprintf(stderr, "[smp] FAIL %s: %s (%d)\n", operation, strerror(err), err);
        _Exit(1);
    }
}

static void pin(unsigned cpu)
{
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(cpu, &set);
    if (sched_setaffinity(0, sizeof(set), &set) < 0)
        check(errno, "sched_setaffinity");
    cpu_set_t actual;
    CPU_ZERO(&actual);
    if (sched_getaffinity(0, sizeof(actual), &actual) < 0)
        check(errno, "sched_getaffinity");
    if (!CPU_EQUAL(&set, &actual))
        check(EINVAL, "affinity readback");
}

// Unsigned subtraction handles a microsecond counter wrap within a trial.
static uint32_t now_us(void)
{
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t) < 0)
        check(errno, "clock_gettime");
    return (uint32_t)t.tv_sec * 1000000u + (uint32_t)t.tv_nsec / 1000u;
}

static void wait_phase(struct trial *trial, enum phase phase)
{
    uint32_t begin = now_us();
    while (atomic_load_explicit(&trial->phase, memory_order_acquire) != phase) {
        if (now_us() - begin > 5000000u)
            check(ETIMEDOUT, "worker handshake");
        sched_yield();
    }
}

// Two independent chains are computed twice. Prevent loop elimination and
// common subexpression reuse between the serial and concurrent measurements.
__attribute__((noinline, noipa))
static uint32_t compute(uint32_t seed)
{
    uint32_t value = seed;
    for (unsigned i = 0; i < ITERATIONS; i++) {
        value ^= value >> 16;
        value *= 0x7feb352dU;
        value ^= value >> 15;
        value *= 0x846ca68bU;
        value += i;
    }
    return value;
}

static void synchronize(struct trial *trial)
{
    for (unsigned i = 0; i < INCREMENTS; i++)
        atomic_fetch_add_explicit(&trial->increments, 1, memory_order_relaxed);

    for (unsigned i = 0; i < LOCKS; i++) {
        check(pthread_mutex_lock(&lock), "mutex lock");
        trial->locked++;
        check(pthread_mutex_unlock(&lock), "mutex unlock");
        if (i % 16 == 0)
            sched_yield();
    }
}

static void *worker(void *arg)
{
    struct trial *trial = arg;
    pin(1);
    atomic_store_explicit(&trial->phase, READY, memory_order_release);
    wait_phase(trial, START);
    trial->result = compute(trial->seed);
    atomic_store_explicit(&trial->phase, FINISHED, memory_order_release);
    wait_phase(trial, STRESS);
    synchronize(trial);
    return NULL;
}

int main(int argc, char **argv)
{
    char *end;
    long rounds = argc == 1 ? 3 : strtol(argv[1], &end, 10);
    if (argc > 2 || rounds < 1 || rounds > 1000 || (argc == 2 && *end)) {
        fprintf(stderr, "usage: smp_stress [1..1000]\n");
        return 2;
    }

    setvbuf(stdout, NULL, _IONBF, 0);
    printf("[smp] rounds=%ld iterations=%u per job\n", rounds, ITERATIONS);
    pin(0);
    unsigned serial_ms = 0;
    unsigned parallel_ms = 0;
    uint32_t checksum = 0;
    for (long round = 1; round <= rounds; round++) {
        uint32_t seed = 0x53310000u + (unsigned)round;
        struct trial trial = { .phase = NEW, .seed = ~seed };
        uint32_t start = now_us();
        uint32_t first = compute(seed);
        uint32_t second = compute(trial.seed);
        uint32_t serial = now_us() - start;

        // Time computation and the rendezvous only. Thread creation, teardown
        // and the two shared-counter tests are outside both timing windows.
        pthread_t thread;
        check(pthread_create(&thread, NULL, worker, &trial), "pthread_create");
        wait_phase(&trial, READY);
        start = now_us();
        atomic_store_explicit(&trial.phase, START, memory_order_release);
        uint32_t local = compute(seed);
        wait_phase(&trial, FINISHED);
        uint32_t parallel = now_us() - start;
        atomic_store_explicit(&trial.phase, STRESS, memory_order_release);
        synchronize(&trial);
        check(pthread_join(thread, NULL), "pthread_join");
        if (local != first || trial.result != second ||
            atomic_load(&trial.increments) != 2 * INCREMENTS ||
            trial.locked != 2 * LOCKS || !serial || !parallel) {
            fprintf(stderr, "[smp] FAIL round=%ld atomic=%u locked=%u\n",
                    round, atomic_load(&trial.increments), trial.locked);
            return 1;
        }
        checksum ^= local ^ trial.result;
        serial_ms += (serial + 500) / 1000;
        parallel_ms += (parallel + 500) / 1000;
        if (round == 1 || round % 10 == 0 || round == rounds)
            printf("[smp] %ld/%ld cpu0_us=%u cpu01_us=%u atomic=%u locked=%u\n",
                   round, rounds, serial, parallel, atomic_load(&trial.increments),
                   trial.locked);
    }
    if (!parallel_ms)
        check(ERANGE, "elapsed time");
    unsigned ratio = serial_ms * 100 / parallel_ms;
    printf("[smp] PASS rounds=%ld serial_ms=%u parallel_ms=%u speedup=%u.%02ux checksum=%08x\n",
           rounds, serial_ms, parallel_ms, ratio / 100, ratio % 100, checksum);
    return 0;
}
